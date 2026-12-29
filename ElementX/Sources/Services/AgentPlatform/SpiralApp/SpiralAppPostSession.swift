//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 4.7): one Interactive Post, live.
// AGENT-PLATFORM (W9 § 6.8, decided 2026-12-03): no write on a post that was cut.
// AGENT-PLATFORM (plan item for 1.0.4, 2026-12-03): a full post is refused as
// `full`; a re-read's `catchUp` mark goes on to the app.
// AGENT-PLATFORM (1.0.4, I2 on iOS, W9 § 7): what may be written, its `seq`, the
// echo and the action itself are the shared Rust crate's (`prepareWrite`,
// `echoState`, `spiralBuildAction`).
// AGENT-PLATFORM (1.0.4, SDK spiral.13): the writes on their way go to the crate
// with the `seq` each was sent with, and it numbers the next one and leaves out
// those whose `seq` was spent first (D18); a write leaves `pending` once its own
// event, by id, came back or was redacted, never by its `seq`.
// AGENT-PLATFORM (1.0.4, SDK spiral.28; docs DESIGNS/posts-moves-simplified.md): a
// write encryption refuses for a security change in the room is answered
// `rejected` at once and never sent again; nobody is asked about the move, and the
// room shows its line (`onMovesPaused`).
// AGENT-PLATFORM (1.0.4, SDK spiral.25; agreed with Android 2026-12-09): the writes on the way are the post's in
// its room, not this session's (`SpiralAppPostWrites`): every live session of the post echoes, settles and redacts
// them, and a new one inherits them. A write that may have been sent (`MaybeSent`) is answered as sent and sent again
// under its transaction id until it lands.
// AGENT-PLATFORM (1.0.4, lane CD, SDK spiral.14): what becomes of a write whose
// own event is back is the crate's (`settleOwnWrite`; operator 2026-12-06,
// «Повтор, інакше підказка»): sent again once as it says, or the person told
// their move didn't count; the lost event is redacted. The write bucket and
// when the post is read are the crate's too.
//
// Binds the two halves that produce a post's state. The relations read is the
// AUTHORITY — it reaches actions no matter how far back the post sits — and
// the event-cache subscription is the FAST PATH, delivering an action the
// moment it lands without a refetch. Both feed the same reader, which
// deduplicates by event id, so it does not matter which arrives first.
//
// Writes go out through `sendRaw` rather than the timeline's send path: the
// timeline is deliberately not allowed to show an action, and routing one
// through it would create a local echo for a row that can never exist.
//

import Combine
import Foundation
import MatrixRustSDK

@MainActor
final class SpiralAppPostSession: SpiralAppSessionProtocol {
    private let postEventID: String
    private let roomProxy: JoinedRoomProxyProtocol
    fileprivate let reader: SpiralAppStateReader

    /// Dropping this unsubscribes, so it is held for the session's lifetime.
    private let feed: SpiralAppActionFeed
    /// Where the people's avatars come from (§ 5.64); nil in a harness.
    private let mediaProvider: MediaProviderProtocol?
    /// The room's people as they change (§ 5.67): the roster the room proxy
    /// publishes, reduced to what `members.basic.read` answers, only when the
    /// PEOPLE in it change — a name or avatar changing is not a new roster,
    /// and the publisher fires for every member update.
    ///
    /// The roster itself is refreshed when the room's joined count changes:
    /// the proxy loads members once on open and again only when a screen
    /// asks, so a join or leave while a post is mounted reached nobody until
    /// this asked for it.
    var membersPublisher: AnyPublisher<[String: Any], Never> {
        Self.peopleChanges(in: roomProxy, mediaProvider: mediaProvider)
    }

    /// `membersPublisher` of any room: a preview's follows the room it is for (`SpiralAppPreviewPeople`).
    static func peopleChanges(in roomProxy: JoinedRoomProxyProtocol, mediaProvider: MediaProviderProtocol?) -> AnyPublisher<[String: Any], Never> {
        let ownUserID = roomProxy.ownUserID
        let refreshOnCountChange = roomProxy.infoPublisher
            .map(\.joinedMembersCount)
            .removeDuplicates()
            .dropFirst()
            .handleEvents(receiveOutput: { _ in Task { await roomProxy.updateMembers() } })
            .compactMap { _ -> [String]? in nil }
        let people = roomProxy.membersPublisher
            .map { members in Self.people(in: members, ownUserID: ownUserID).map(\.userID).sorted() }
            .removeDuplicates()
            .dropFirst()
        return people.merge(with: refreshOnCountChange)
            .flatMap { _ in
                Future<[String: Any], Never> { promise in
                    Task {
                        let payload = await Self.membersPayload(roomProxy.membersPublisher.value, ownUserID: ownUserID, mediaProvider: mediaProvider)
                        promise(.success(payload))
                    }
                }
            }
            .eraseToAnyPublisher()
    }

    private var listening: SpiralAppActionFeed.Token?

    /// How long a read stands for a session that heard everything since: the
    /// feed's to say (the crate's `nextRead`), so it asks for a refresh only
    /// past this.
    ///
    /// The relations read has no cursor, so it can only ever be all of it: the
    /// subscription is what keeps a kept session up to date, and this is how
    /// often the authority is asked anyway.
    private static let readStaysFresh: TimeInterval = 60
    /// How long anything waits for the first verdict on this post's state.
    /// A mount gets 8 s, and this is no reason to wait longer.
    private static let verdictDeadline = Duration.seconds(8)

    /// This phone's corner of the post, for this account (§ 5.78): the move
    /// behind a seal waits here to be opened.
    var privateCorner: SpiralAppPrivateCorner? {
        SpiralAppStoredCorner(userID: roomProxy.ownUserID, postID: postEventID, store: .shared)
    }

    /// Operations written but not yet seen coming back: the post's, in its room (`SpiralAppPostWrites`), shared with
    /// every other live session of it.
    ///
    /// Without them, two taps inside one round trip both compute from the last
    /// CONFIRMED state, both claim the same `seq`, and the fold keeps only the
    /// first — so the second tap does nothing. Observed on two devices,
    /// 2026-09-14; design notebook OPEN #15. Each keeps the `seq` it was sent
    /// with; which of them the fold still applies is the crate's to say. Each
    /// leaves once its own event (`eventID`, known when the send returns) came
    /// back or was redacted, on any read: the fold has it then, or never will.
    fileprivate let writes: SpiralAppPostWrites

    private var snapshotCancellable: AnyCancellable?

    /// What this post may still write (H2): a tap's burst and a drag's
    /// stream pass; a flood in the reader's name does not. The crate's
    /// bucket: ten at once, then one per 300 ms.
    private let bucket: SpiralTokenBucket
    private let now: () -> TimeInterval

    /// Set by the row that owns this post; nil while nobody can expand.
    var onExpandRequested: (() -> Void)?

    /// The person's own move lost its place to someone else's and wasn't
    /// sent again: they are told it didn't count, and may move again.
    var onMoveNotCounted: (() -> Void)?
    /// Encryption refused a move of the person's for a security change in the room: the room's line, naming whom the
    /// refusal names. Set by the row that owns this post.
    var onMovesPaused: ((SpiralMovesPaused) -> Void)?
    /// Whether the registry last said nobody sees this post (`sleep`), until it says somebody does (`wake`).
    private var isAsleep = false

    /// What the app is shown: the room's fold with our un-echoed operations
    /// replayed over it — the LOCAL ECHO (6.11 A2).
    ///
    /// There was none, "on purpose", and it flickered: the SDK applied a tap
    /// optimistically, `apply` resolved when the server took the event, the
    /// SDK then dropped its guess — but the room's fold had not yet seen the
    /// action, so the tap VANISHED for the round trip and came back with
    /// the relation. Pressing rock showed rock, then nothing, then rock.
    /// Publishing the working state on `pending` changes means the fold the
    /// app adopts on resolve already contains the tap.
    private let echoSubject = CurrentValueSubject<SpiralAppStateReader.Snapshot, Never>(.loading)

    var snapshotPublisher: AnyPublisher<SpiralAppStateReader.Snapshot, Never> {
        echoSubject.eraseToAnyPublisher()
    }

    var snapshot: SpiralAppStateReader.Snapshot {
        echoSubject.value
    }

    /// The room's fold with `pending` replayed, at the highest seq of both.
    /// - Parameter catchUp: whether the fold just came from a re-read of the
    ///   post's history (`Snapshot.catchUp`). This phone's own write is live.
    fileprivate func echo(catchUp: Bool = false) {
        let pending = writes.pending
        // Its own events are noted only while a write is on the way, so it knows them when they come back.
        reader.watchesOwnEvents = !pending.isEmpty
        var confirmed = reader.snapshot
        confirmed.catchUp = catchUp
        guard !pending.isEmpty else {
            echoSubject.send(confirmed)
            return
        }
        echoSubject.send(.init(stateJSON: workingStateJSON,
                               // A resend sits in its lost write's place with the highest seq of all.
                               seq: max(confirmed.seq, pending.map { Int($0.seq) }.max() ?? 0),
                               readiness: confirmed.readiness,
                               summary: confirmed.summary,
                               awaitingReply: confirmed.awaitingReply,
                               catchUp: catchUp))
    }

    /// Who is looking at this post, and where.
    ///
    /// Fixed for a mounted session: the room and the post cannot change, and
    /// the viewer cannot become someone else without a remount.
    var context: [String: Any] {
        ["userId": roomProxy.ownUserID, "roomId": roomProxy.id, "postId": postEventID]
    }

    /// Display names and avatars, and deliberately nothing else.
    ///
    /// Not presence, not power levels, not who has read what. An app draws a
    /// name next to a vote; everything past that would be telling it about
    /// the conversation, which it has no business knowing (§ 4.8).
    ///
    /// A room shows its posts before its roster has loaded, so a list with
    /// nobody but us in it is waited for once: `useRoomMembers` asks a single
    /// time, and answered early an app showed an empty room for good.
    func members() async -> [String: Any] {
        var loaded = roomProxy.membersPublisher.value
        if Self.people(in: loaded, ownUserID: roomProxy.ownUserID).count <= 1 {
            loaded = await roomProxy.members() ?? loaded
        }
        return await Self.membersPayload(loaded, ownUserID: roomProxy.ownUserID, mediaProvider: mediaProvider)
    }

    /// The people joined to the room now, whom a write may mention, waited
    /// for once when the roster has not loaded yet, as `members()` does.
    private func joinedPeople() async -> [String] {
        var loaded = Self.people(in: roomProxy.membersPublisher.value, ownUserID: roomProxy.ownUserID)
        if loaded.count <= 1 {
            loaded = await Self.people(in: roomProxy.members() ?? [], ownUserID: roomProxy.ownUserID)
        }
        return loaded.map(\.userID)
    }

    /// Whether a summary as the bridge read it names anyone to push at its
    /// top level, so the roster is worth waiting for. Only a wait, never a
    /// rule: Rust decides who is pushed (`writeSummary`).
    ///
    /// AGENT-PLATFORM (1.0.4, the write path's costs): most writes name
    /// nobody, a drag's stream one every few hundred ms, and their summary is
    /// not parsed for this. A key can be `notify_users` only if its letters
    /// are in the text as written, or one of them is escaped (`\u…`); any
    /// summary with either is parsed as before.
    nonisolated static func namesPeople(_ summaryJSON: String?) -> Bool {
        guard let summaryJSON,
              summaryJSON.utf8.contains("notify_users".utf8) || summaryJSON.utf8.contains(#"\u"#.utf8),
              let summary = (try? JSONSerialization.jsonObject(with: Data(summaryJSON.utf8))) as? [String: Any] else {
            return false
        }
        return summary["notify_users"] != nil
    }

    /// Whether a Matrix user's ID is one of the platform's agents, on any
    /// server (`SpiralAgentID`): what an agent's face, presence and replies
    /// go by. Who counts as a person in a post — plays, is handed to it, is
    /// pinged — is `people(in:ownUserID:)`.
    nonisolated static func isAgent(_ userID: String) -> Bool {
        SpiralAgentID.isAgent(userID)
    }
    
    typealias AgentIDKind = SpiralAgentID.Kind
    
    /// Which of the two an agent's ID says it is; `nil` for anyone else.
    nonisolated static func agentIDKind(_ userID: String) -> AgentIDKind? {
        SpiralAgentID.kind(of: userID)
    }

    /// The pixel size of the avatar a post gets: the row's avatar is 28 pt,
    /// at 3× that is 84; 64 px is the messenger's own small thumbnail and a
    /// few kilobytes.
    static let avatarSize = CGSize(width: 64, height: 64)

    /// What `members.basic.read` answers for a list of members.
    ///
    /// Only PEOPLE actually IN the room: an app counting "3 of 5" must not
    /// count someone who left or was only invited, nor the agent (§ 5.64).
    /// Shared with the draft preview and the catalogue, so a draft shows its
    /// target room's people in the same shape.
    ///
    /// The avatar travels as a `data:` URL, not `mxc:`: the frame has no
    /// network (`connect-src 'none'`, § 4) and cannot fetch one, and it must
    /// not — so the host hands over the messenger's own 64 px thumbnail,
    /// from the same cache the room list draws from. None, and the kit draws
    /// the messenger's placeholder.
    static func membersPayload(_ members: [RoomMemberProxyProtocol],
                               ownUserID: String,
                               mediaProvider: MediaProviderProtocol? = nil) async -> [String: Any] {
        let people = people(in: members, ownUserID: ownUserID)
        let avatars = await avatarDataURLs(for: people, mediaProvider: mediaProvider)
        let entries = people.map { member -> [String: Any] in
            var entry: [String: Any] = ["userId": member.userID]
            // Disambiguated, so two people called "Sasha" are told apart
            // in a card that has no room to explain itself.
            if let name = member.disambiguatedDisplayName ?? member.displayName {
                entry["displayName"] = name
            }
            if let avatar = avatars[member.userID] {
                entry["avatarUrl"] = avatar
            }
            return entry
        }

        return ["members": entries]
    }

    /// The people actually in a room: joined, and no agent. AGENT-PLATFORM
    /// (1.0.4, lane AZ): «People»'s rule (`SpiralRoomPeople`), and never one
    /// of this server's agents by its ID either: where its member hint
    /// couldn't be written (an old room, a group of fewer than two people
    /// besides it), «People» counts it, but it doesn't take a seat or a turn.
    static func people(in members: [RoomMemberProxyProtocol], ownUserID: String) -> [RoomMemberProxyProtocol] {
        members.filter {
            $0.membership == .join && SpiralRoomPeople.isPerson($0, ownUserID: ownUserID)
                && !SpiralAgentID.isLocalAgent($0.userID, ownUserID: ownUserID)
        }
    }

    /// The thumbnails, fetched together; one that does not arrive is left out.
    private static func avatarDataURLs(for members: [RoomMemberProxyProtocol],
                                       mediaProvider: MediaProviderProtocol?) async -> [String: String] {
        guard let mediaProvider else { return [:] }
        return await withTaskGroup(of: (String, String?).self) { group in
            for member in members {
                guard let url = member.avatarURL, let source = try? MediaSourceProxy(url: url, mimeType: nil) else { continue }
                group.addTask {
                    guard case .success(let data) = await mediaProvider.loadThumbnailForSource(source: source, size: avatarSize) else {
                        return (member.userID, nil)
                    }
                    return (member.userID, "data:image/jpeg;base64," + data.base64EncodedString())
                }
            }
            var found: [String: String] = [:]
            for await (userID, dataURL) in group {
                if let dataURL {
                    found[userID] = dataURL
                }
            }
            return found
        }
    }

    var timeFloor: UInt64 {
        reader.newestOriginServerTimestamp
    }

    /// Confirmed state with our un-echoed operations replayed over it, as the
    /// fold will apply them (the crate's `echoState`).
    var workingStateJSON: String {
        (try? reader.post.echoState(pending: writes.pending)) ?? reader.snapshot.stateJSON
    }

    /// - Parameter now: seconds on `SpiralAppClock`, for the write bucket, the read schedule and
    ///   a write's start (`SpiralWriteStart`).
    /// - Parameter wait: waits that many seconds, or until cancelled: the read schedule's timer.
    /// - Parameter pending: the post's writes on the way in this room (`SpiralAppPostWriteOwners`); nil makes this
    ///   session's own.
    init(postEventID: String,
         roomProxy: JoinedRoomProxyProtocol,
         feed: SpiralAppActionFeed,
         mediaProvider: MediaProviderProtocol? = nil,
         pending: SpiralAppPostWrites? = nil,
         bucket: SpiralTokenBucket = spiralPostWriteBucket(),
         now: @escaping () -> TimeInterval = { SpiralAppClock.now() },
         wait: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds(max(0, $0))) }) {
        self.postEventID = postEventID
        self.roomProxy = roomProxy
        self.feed = feed
        self.mediaProvider = mediaProvider
        self.writes = pending ?? SpiralAppPostWrites(postEventID: postEventID, roomProxy: roomProxy, now: now)
        self.bucket = bucket
        self.now = now

        reader = SpiralAppStateReader(postEventID: postEventID, ownUserID: roomProxy.ownUserID,
                                      load: { [roomProxy] eventID in try await roomProxy.loadSpiralAppRelations(for: eventID).get() },
                                      now: now,
                                      wait: wait)

        snapshotCancellable = reader.snapshotPublisher.sink { [weak self] snapshot in
            // A write whose own action came back is on its way no more: the
            // crate says what becomes of it. One whose `seq` someone else
            // spent first stays until it comes back too: the crate's echo
            // already leaves it out (D18).
            guard let self else { return }
            writes.settleWritesBack(from: self)
            // AGENT-PLATFORM (plan item for 1.0.4): a re-read's mark goes on.
            echo(catchUp: snapshot.catchUp)
        }
        // Its share of the post's writes on the way: echoed from now, and settled when they're back.
        writes.attach(self, roomProxy: roomProxy)
    }

    deinit {
        // `stopListening` is main-actor work and deinit is not, so the token is
        // surrendered in `stop()`. A session dropped without it leaves a
        // listener that its `[weak self]` renders harmless, and which the last
        // real listener's departure still clears.
    }

    /// Listen, then show. In that order, so an action landing during the
    /// first read is queued rather than missed. Returns once that read is over.
    ///
    /// The room's subscription is shared (`SpiralAppActionFeed`): it is opened
    /// once however many posts are mounted, and this session hears only the
    /// actions naming this post.
    func start() async {
        listening = await feed.listen(toPost: postEventID) { [weak self] events in
            self?.ingest(events)
        }

        // Only a post somebody sees is read: the row may have left before this ran.
        if !isAsleep {
            reader.wake()
        }
        await reader.reading?.value
    }

    /// Ask for a refresh, unless what is known can be trusted as it stands: a
    /// recent read, and a subscription that has been delivering since. A post
    /// not read yet is the schedule's already.
    func readIfStale() {
        guard reader.post.readVerdict() == .read else { return }
        if let lastRead = reader.lastReadAt, now() - lastRead < Self.readStaysFresh, feed.isLive { return }
        reader.tell(.refreshRequested)
    }

    /// The subscription may have missed something, as after time in the
    /// background: the next `readIfStale` asks the authority.
    func markStale() {
        reader.lastReadAt = nil
    }

    /// The person asked: the post opened full screen, or Retry. Read at once.
    func personAsked() {
        reader.tell(.personAsked)
    }

    /// Nobody can see this post. It goes on listening, and folds nothing.
    func sleep() {
        isAsleep = true
        reader.sleep()
    }

    /// Somebody can see this post again.
    func wake() {
        isAsleep = false
        reader.wake()
    }

    #if DEBUG
    /// What the room's subscription would deliver.
    func ingestForTesting(_ rawEventJSONs: [String]) async {
        await reader.ingest(rawEventJSONs: rawEventJSONs)
    }

    /// This phone's writes still on their way.
    var pendingWriteCountForTesting: Int {
        writes.writes.count
    }
    #endif

    func hasReadableState() async -> Bool {
        await reader.verdict(within: Self.verdictDeadline)
    }

    /// Give up the room subscription's share of this post.
    func stop() {
        // Stopped is asleep for good: a write from an app still running, or a start still on its way, wakes nothing.
        isAsleep = true
        reader.stop()
        // The writes on the way stay the post's: with its other sessions, or the next one.
        writes.detach(self)
        guard let listening else { return }
        feed.stopListening(listening)
        self.listening = nil
    }

    /// Apply an operation and publish it as an action.
    ///
    /// The caller supplies only the operation, as the app wrote it (JSON).
    /// The `seq` and the echo are computed HERE, by the fold every reader
    /// runs (the crate's `prepareWrite`), because an app computing them from
    /// a stale base would claim a number someone else already has.
    /// - Parameter summaryJSON: what the post should say where its own code is
    ///   not running — the timeline card, a push, a search snapshot — as the
    ///   bridge read it; the shell has already refused the one shape that
    ///   reaches people uninvited (a `ping` naming nobody).
    /// - Parameter touched: whether the reader touched the post recently
    ///   (`SpiralPostTouches.isRecent`). Without one a ping may name only
    ///   the senders of the moves this write answers (decision 235; Rust's
    ///   `writeSummary`).
    func apply(operationJSON: String,
               summaryJSON: String? = nil,
               touched: Bool) async -> Result<Void, SpiralAppPostError> {
        // When the host started on the write, on `SpiralAppClock`: Rust bounds its send from here (`SpiralWriteStart`).
        let startedAt = now()
        // A paused app can still get a write out on its way to being stopped,
        // and the next `seq` comes from everything heard, folded or not. The
        // person writing to a post they see is the crate's `Shown`; a post
        // nobody sees is not read for it.
        if !isAsleep {
            reader.wake()
        }
        // Before anything is numbered: nothing may suspend between the `seq`
        // below and the send, or two quick writes would share one.
        let joined = Self.namesPeople(summaryJSON) ? await joinedPeople() : []

        guard reader.currentReadiness.isVouched else {
            // Writing from a state we could not vouch for would publish a
            // snapshot built on a hole, and every other client would adopt it.
            // The person asked for the post, so it is read at once, if they see it.
            if !isAsleep {
                reader.tell(.personAsked)
            }
            return .failure(.stateNotReady)
        }

        // «Your move» (§ 7 #1, § 5.73): whom it pushes, and the summary as it
        // goes out (P6, D16, decision 235), decided by Rust once for both
        // apps. The app suggests (`summary.notify_users`); Rust mentions the
        // room's joined people it names (corpus F5), never this user, nor
        // anyone pinged who hasn't acted since or whom a write on the way
        // pings (§ 5.74), within what a reader counts. Untouched, only the
        // movers it answers, and a `ping` left naming nobody goes as a `badge`.
        //
        // The mention rides on the ACTION, not on a message beside it. The
        // push rule `.m.rule.is_user_mention` reads `m.mentions` and nothing
        // else, so the named person is told; and no other rule matches
        // `com.spiral.app.action`, so nobody else is. An `m.notice` is
        // suppressed by `.m.rule.suppress_notices` before the mention rule is
        // read, and an `m.text` reaches everyone on «all messages». The NSE
        // shows the action (`SpiralActionNotification`).
        //
        // Taken before the write is prepared, as the crate's plan orders it
        // and Android does: neither call commits anything, so a write whose
        // operation and summary are both wrong is refused with the summary's
        // words on both apps.
        let written: SpiralWriteSummary
        do {
            written = try reader.post.writeSummary(summaryJson: summaryJSON, touched: touched, joined: joined,
                                                   pending: writes.pending)
        } catch {
            return .failure(SpiralAppPostError(refusal: error))
        }

        // Decided by the fold every reader runs, over everything known, our
        // writes still on the way and this one as the newest in the room
        // (W9 § 6.8, «writing follows reading»): an operation every reader
        // reads (the number rule included), in no one else's `by.<userId>`,
        // on a post that isn't full or cut, that every reader applies whole
        // within the budget (§ 5.2), with a `seq` left to number it. The
        // budget is decided member by member, not by the final state alone,
        // which once let a write through that froze the post for everyone.
        let prepared: SpiralPreparedWrite
        do {
            prepared = try reader.post.prepareWrite(opJson: operationJSON, pending: writes.pending)
        } catch {
            return .failure(SpiralAppPostError(refusal: error))
        }

        // THE OPERATION, NOT THE STATE (§ 5.41): an action used to carry the
        // whole state beside its operation, 85–90 % of the event, and it was
        // never read. The fold replays operations; a state with no operation
        // is a checkpoint, which nothing writes. The crate builds the content:
        // the relation, the operation, the `seq`, the summary with its line
        // cut as every reader cuts it, and the mentions; it refuses a summary
        // against the number rule or nested past what a reader keeps of a
        // value, and an action past the bound every reader holds it to.
        var content: String
        do {
            content = try spiralBuildAction(postId: postEventID, opJson: operationJSON, seq: prepared.seq,
                                            summaryJson: written.summaryJson, mentions: written.mentions)
        } catch {
            return .failure(SpiralAppPostError(refusal: error))
        }

        #if DEBUG
        // Step 6.14 — the action carries the moment it left, so the peer can
        // price the whole road by itself (`Tools/Scripts/spiral-latency.sh`).
        // Two simulators on one Mac share a clock, which is the only reason
        // this is honest. A WHOLE number of milliseconds: the server refuses
        // a float (`M_BAD_JSON`), and so would every reader (the number rule).
        // Left out where it would carry the action past the bound every
        // reader holds it to, which the crate checked without it.
        let sentAtMS = Int(Date().timeIntervalSince1970 * 1000)
        if content.hasSuffix("}") {
            let stamped = content.dropLast() + ",\"dbg\":{\"t\":\(sentAtMS)}}"
            if stamped.utf8.count <= Self.maxActionBytes {
                content = String(stamped)
            }
        }
        #endif

        // Last, so only a write that would really go out spends a token.
        guard bucket.take(atS: now()) else {
            return .failure(.rateLimited)
        }

        // What it mentions and answers goes with it while it is on the way:
        // a burst of writes answers each move once, and pings each person
        // once. A write that never leaves takes both with it.
        let token = SpiralPendingWrite(opJson: operationJSON, seq: prepared.seq, isResend: false, transactionId: prepared.transactionId,
                                       mentions: written.mentions, answers: written.answers)
        // Shown NOW, before the round trip, by every session of the post — see `echoSubject`.
        guard writes.add(.init(write: token, contentJSON: content)) else {
            return .failure(.stateNotReady) // signed out: nothing more goes
        }

        // The id the send returns is how this write knows its own event when it comes back. Every try goes under the
        // crate's transaction ID, a resend of one that may have been sent too: a try whose answer was lost is one
        // event. The post's, not this session's: a session stopping meanwhile leaves its outcome to the post's other
        // sessions, or the next.
        let outcome = await writes.send(token, startedAt: startedAt)

        #if DEBUG
        // What the send itself cost: encrypt for the room, then the HTTP
        // round trip to the homeserver. The gap BETWEEN two of these lines
        // during a continuous drag is the coalescing window doing its job,
        // which is why the window needs no instrument of its own.
        MXLog.info("[spiral-lat] send seq=\(prepared.seq) ms=\(Int(Date().timeIntervalSince1970 * 1000) - sentAtMS)")
        #endif

        return outcome
    }

    /// The type of an action: never a timeline row (W9 § 1).
    nonisolated static let actionEventType = "com.spiral.app.action"

    #if DEBUG
    /// The most an action's content may hold: the crate's `MAX_CONTENT_BYTES`,
    /// which `spiralBuildAction` checks before the debug stamp is added.
    static let maxActionBytes = 32 * 1024
    #endif

    // MARK: - Private

    private func ingest(_ events: [SpiralObservedEvent]) {
        // A UTD carries no readable content; the SDK delivers it again once
        // its key arrives, so it is skipped rather than counted as missing.
        // A redacted one has no content to wait for: it is counted (W9 § 6.8).
        let readable = events.filter { !$0.isUtd || spiralRedaction(rawEvent: $0.eventJson) != nil }.map(\.eventJson)
        guard !readable.isEmpty else { return }

        Task {
            await reader.ingest(rawEventJSONs: readable)
            // Settled as soon as it is back, also while nobody is looking.
            if writes.settleWritesBack(from: self) { echo() }
        }
    }
}

// MARK: - Its share of the post's writes on the way

extension SpiralAppPostSession: SpiralAppPostWritesHolder {
    var stateReader: SpiralAppStateReader {
        reader
    }

    func writesChanged() {
        echo()
    }

    func moveNotCounted() {
        onMoveNotCounted?()
    }

    func movesPaused(_ paused: SpiralMovesPaused) {
        onMovesPaused?(paused)
    }
}

/// What the app does with a write of this user's whose own event is back: the
/// crate's answer (`settleOwnWrite`), which decides it whole.
enum SpiralAppLostWrite: Equatable {
    /// It counts, or it is gone (redacted, or not taken in): it leaves.
    case landed
    case gone
    /// It lost its `seq` and means the same on the new state: `write` takes its
    /// place on the way, `redact` is redacted, then `contentJSON` goes out as
    /// it is under `transactionID`. Nothing is shown.
    case resend(write: SpiralPendingWrite, contentJSON: String, transactionID: String, redact: String)
    /// Later writes of this user override all of it: it leaves, `redact` is
    /// redacted, nothing is shown.
    case superseded(redact: String)
    /// AGENT-PLATFORM (1.0.4, SDK spiral.26): a copy of an earlier event of the same write, under its transaction id
    /// and `seq` (a try sent again after the server forgot the id): no move. It leaves, `redact` (the copy) is
    /// redacted, nothing is shown.
    case duplicate(redact: String)
    /// It lost, and isn't sent again: it leaves, `redact` is redacted, and the
    /// person is told their move didn't count.
    case notCounted(reason: SpiralResendRefusal, redact: String)

    init(_ outcome: SpiralWriteOutcome) {
        switch outcome {
        case .landed: self = .landed
        case .gone: self = .gone
        case .resend(let write, _, let contentJSON, let transactionID, let redact):
            self = .resend(write: write, contentJSON: contentJSON, transactionID: transactionID, redact: redact)
        case .superseded(let redact): self = .superseded(redact: redact)
        case .duplicate(let redact): self = .duplicate(redact: redact)
        case .refused(let reason, let redact): self = .notCounted(reason: reason, redact: redact)
        }
    }

    /// The lost event of this user's to redact.
    var redactEventID: String? {
        switch self {
        case .landed, .gone: nil
        case .resend(_, _, _, let redact), .superseded(let redact), .duplicate(let redact), .notCounted(_, let redact): redact
        }
    }

    /// Whether the person is told their move didn't count.
    var tellsThePerson: Bool {
        if case .notCounted = self { true } else { false }
    }
}

enum SpiralAppPostError: Error {
    /// The post's actions have not been read completely enough to build on.
    case stateNotReady
    /// The state this would produce is past the budget an event can carry.
    case stateTooLarge
    /// The operation writes into another user's `by.<userId>` namespace.
    case notOwner
    /// The post has used every `seq` an action may carry.
    case sequenceExhausted
    /// The post holds as many actions as a reader keeps
    /// (`SpiralAppStateReader.maxKnownActions`).
    case tooManyActions
    /// More writes than a reader's taps account for (the crate's `spiralPostWriteBucket`).
    case rateLimited
    /// The action is past the bound every reader holds it to (32,768 bytes).
    case actionTooLarge
    /// Readers would not read it as an action: an operation the fold can't
    /// read, a number in it that isn't an integer within ±(2^53−1) (the
    /// number rule), or a summary that is no summary (`spiralBuildAction`).
    case notApplicable
    case sendFailed(RoomProxyError)
    /// It may have reached the server (`RawSendError::MaybeSent`): the post is answered as for a write sent, and the
    /// write is sent again under its transaction id (`SpiralAppPostWrites`). Never reaches the bridge.
    case maybeSent
    /// Encryption refused it for a security change (a verified user's unsigned device, a changed identity, or this
    /// session unverified): not sent, and never sent again. The room shows its line for `paused`.
    case refusedForSecurity(SpiralMovesPaused)
}

/// AGENT-PLATFORM (1.0.4, SDK spiral.28): why encryption refused a post's move, as the room's line resolves it.
enum SpiralMovesPaused: Equatable {
    /// A verified user's unsigned device or changed identity: «Review» opens Element's resolve screen for whom it
    /// names.
    case verifiedUser(TimelineItemSendFailure.VerifiedUser)
    /// This session isn't verified (`CrossVerificationRequired`): «Review» opens the session verification, with no
    /// send anyway.
    case sessionNotVerified
}

extension SpiralAppPostError {
    /// A send's own failure: `MaybeSent` is not «not sent», and a refusal for a security change is no failure to
    /// try again.
    init(sendFailure error: RoomProxyError) {
        switch error {
        case .spiralMaybeSent: self = .maybeSent
        case .verifiedUser(let failure): self = .refusedForSecurity(.verifiedUser(failure))
        case .spiralCrossVerificationRequired: self = .refusedForSecurity(.sessionNotVerified)
        default: self = .sendFailed(error)
        }
    }
}

extension SpiralAppPostError {
    /// Why the shared crate refused a write (`prepareWrite`,
    /// `spiralBuildAction`); the crate throws nothing else.
    init(refusal: Error) {
        switch refusal as? SpiralWriteRefusal {
        case .NotOwner: self = .notOwner
        case .StateTooLarge: self = .stateTooLarge
        case .TooManyActions: self = .tooManyActions
        case .SequenceExhausted: self = .sequenceExhausted
        case .ActionTooLarge: self = .actionTooLarge
        case .NotAnOperation, .NotASummary, .none: self = .notApplicable
        }
    }
}

extension SpiralAppPostError {
    /// Map onto the bridge's closed set, so an app sees a code it can act on.
    ///
    /// Beside the error rather than beside a caller: every place that answers
    /// the bridge owes an app the same code for the same failure.
    var bridgeCode: SpiralBridgeCode {
        switch self {
        case .stateNotReady: .unavailable
        case .stateTooLarge: .rejected
        case .notOwner: .rejected
        case .sequenceExhausted: .rejected
        // Its own code: the one refusal a post must tell its reader about
        // (shell README § Pushes, plan item for 1.0.4).
        case .tooManyActions: .full
        case .rateLimited: .rejected
        case .actionTooLarge: .rejected
        case .notApplicable: .rejected
        case .sendFailed: .unavailable
        // Answered as sent before it gets here (`SpiralAppPostWrites.send`).
        case .maybeSent: .unavailable
        // Not sent until the room's security change is reviewed: not a failure to try again.
        case .refusedForSecurity: .rejected
        }
    }

    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): what the post is told, in fixed words. A post's code is untrusted: an
    /// error's own text can carry ids (a refusal's users and devices, an SDK error's events and rooms), and none
    /// leave the phone through the bridge.
    var bridgeMessage: String {
        switch self {
        case .stateNotReady: "the post's state isn't read yet"
        case .stateTooLarge: "the post's state would be too large"
        case .notOwner: "the write touches another person's part of the post"
        case .sequenceExhausted: "the post has no more actions to give"
        case .tooManyActions: "the post holds as many actions as it can"
        case .rateLimited: "too many writes"
        case .actionTooLarge: "the action is too large"
        case .notApplicable: "the write isn't an action the post can read"
        case .sendFailed: "the write could not be sent"
        case .maybeSent: "the write may not have been sent"
        case .refusedForSecurity: "refused for a security change in the room"
        }
    }
}
