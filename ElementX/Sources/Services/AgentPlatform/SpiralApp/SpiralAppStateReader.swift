//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 4.7): deciding whether a post's
// action set is complete enough to fold.
// AGENT-PLATFORM (plan item for 1.0.4, 2026-12-03): a snapshot from a re-read
// of history is marked `catchUp`, so the post takes it as its base.
// AGENT-PLATFORM (1.0.4, I2 on iOS, W9 § 7): what is known of a post, how it
// folds and what may be written on it are the shared Rust crate's
// (`spiral-app-state`, through `SpiralAppPostState`); this file keeps the I/O.
// AGENT-PLATFORM (1.0.4, lane CD, SDK spiral.14): WHEN the relations are read is
// the crate's too (`nextRead`, `readVerdict`; operator 2026-12-07, «Як Android +
// запит людини»): this file tells it what happened, keeps its one timer and
// does the read it asks for.
//
// The relations read path can return a short set and raise nothing (design
// § 3.15): the event cache short-circuits the server as soon as it holds the
// post and one relation, a mid-pagination failure returns what it collected
// so far, and `try_decrypt_event` is a *try*, so an action whose key never
// arrived stays encrypted and is dropped by parsing.
//
// All three end in the same place: two clients fold different sets and one
// post shows two different numbers. That is a named kill criterion, so the
// correction belongs here rather than upstream — "best effort" is the right
// reading for pinned events and the wrong one for shared state.
//
// The schema already carries the detector. Every action has `seq`, so a hole
// is visible even though a short set is not; the crate names the holes
// (`missingSeqs`). Design § 5.11 turns that into policy, which stays here:
// loader while the set is still filling in, best-known state with a visible
// marker once it stops. The verdict's deadline and sleeping are the app's (W9
// § 7: the I/O stays in the app); the retries and their waits are the crate's.
//

import Combine
import Foundation
import MatrixRustSDK

/// The part of an action the timeline can render on its own: the newest
/// action's summary, as the shared crate reads it.
struct SpiralAppSummary: Equatable {
    /// In the reader's language, cleaned and cut (W9 § 6.7).
    let line: String?
    /// Rendered as a live countdown natively, so a snapshot does not freeze.
    let countdownTo: Date?
    /// Who wrote it: the action's sender, so a card can say when the line
    /// is not the post author's words (L1).
    let writer: String

    init(line: String?, countdownTo: Date?, writer: String) {
        self.line = line
        self.countdownTo = countdownTo
        self.writer = writer
    }

    init(_ summary: SpiralAppPostSummary) {
        line = summary.line
        countdownTo = summary.countdownToMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        writer = summary.writer
    }
}

/// One Interactive Post's state: read from the post's relations, folded, and
/// republished with a verdict on how much of it could be read.
final class SpiralAppStateReader {
    /// Loads the raw, decrypted JSON of the events related to a post.
    ///
    /// Injected rather than taken from a room proxy so the one piece that
    /// must not be wrong is testable with no Matrix machinery at all.
    typealias LoadRelations = @Sendable (String) async throws -> [String]

    enum Readiness: Equatable {
        case loading
        case ready
        /// Folded from a set known to be short. `missing` is what the post
        /// should admit it could not read; empty when everything was read but
        /// not everything could be kept or applied.
        case partial(missing: [Int])
        /// The read failed and nothing is known. Not an empty post: "no actions
        /// yet" and "could not read" must never look the same.
        case failed

        /// Whether this state may be shown to an app, or written on top of.
        var isVouched: Bool {
            switch self {
            case .ready, .partial: true
            case .loading, .failed: false
            }
        }
    }

    struct Snapshot: Equatable {
        /// The state, compact JSON as the fold encodes it.
        let stateJSON: String
        /// Highest `seq` seen, 0 when no action carried one.
        let seq: Int
        let readiness: Readiness
        let summary: SpiralAppSummary?
        /// Pinged and not answered — not pinged again (§ 5.74).
        var awaitingReply: Set<String> = []
        /// Folded by a re-read catching up on the post's history — a retry
        /// after a partial read, a refresh, the actions that came while
        /// nobody was looking — not by an action just heard. The post takes
        /// such a state as its base and does not play it as happening now
        /// (`catchUp` on `state.changed`, shell README § Pushes).
        var catchUp = false

        static let loading = Snapshot(stateJSON: "{}", seq: 0, readiness: .loading, summary: nil)

        /// The state as the bridge hands it to the app.
        var state: Any {
            (try? JSONSerialization.jsonObject(with: Data(stateJSON.utf8))) ?? [String: Any]()
        }
    }

    /// The most actions one post keeps (M4): the crate's `MAX_KNOWN_ACTIONS`.
    static let maxKnownActions = 2000

    private let postEventID: String
    private let ownUserID: String
    private let load: LoadRelations
    /// Seconds on a monotonic clock: what the read schedule is told the time in.
    private let now: () -> TimeInterval
    /// Waits that many seconds, or until cancelled. Injected so tests do not wait.
    private let wait: (TimeInterval) async -> Void

    /// Every action this reader has seen, every redaction, and what they
    /// fold into: the shared crate's reader (W9 § 6.9 without the I/O). What
    /// this user may write on the post, and when its relations are read, are
    /// asked of it too.
    ///
    /// Accumulated rather than replaced on each read. Two sources feed it —
    /// the relations read and the live subscription — and either can hand
    /// over a subset, so forgetting what was already known would let a later,
    /// shorter read undo a complete picture.
    let post: SpiralAppPostState

    /// The crate's fold of what is known, until something is absorbed.
    private var folded: SpiralAppPostSnapshot?

    /// Folds made, for the tests: a post nobody is looking at makes none.
    private(set) var foldCount = 0

    /// Whether a write of this user's is on its way (the session's `pending`): only then are this user's own events
    /// noted as they come in, on every path (the live feed and every relations read). Turned off, what was noted goes.
    var watchesOwnEvents = false {
        didSet {
            if !watchesOwnEvents { ownEventIDsTakenIn.removeAll() }
        }
    }

    /// The ids of this user's own actions taken in while `watchesOwnEvents`, readable or redacted, whether the fold
    /// then keeps them or not: an event that came back is on its way no more.
    private(set) var ownEventIDsTakenIn: Set<String> = []

    /// The read the schedule asked for, while it runs.
    private(set) var reading: Task<Void, Never>?
    /// The schedule's one timer: it tells `due` at `wakeAt`.
    private var timer: Task<Void, Never>?
    /// When the schedule asked to be told `due`; nil without a timer.
    private(set) var wakeAt: TimeInterval?
    /// The latest time the schedule was told: it reads an earlier one as this.
    private var latestTold: TimeInterval = 0
    /// When a read last succeeded, on `now`'s clock. Nil once the feed calls what is held stale.
    var lastReadAt: TimeInterval?

    /// Who is waiting for the first verdict on this post.
    private var verdictWaiters: [CheckedContinuation<Void, Never>] = []

    /// Nobody is looking: actions are kept but not folded. A fold replays
    /// every action on the main actor, which a post off screen has no use for.
    private var isDormant = false
    /// Whether the post is shown, as the schedule was last told.
    private(set) var isShown = false
    /// Whether what is known has moved on from the last snapshot: while
    /// nobody was looking, or until the read a live event asked for ends.
    private var hasUnpublishedActions = false
    /// What is unpublished arrived while nobody was looking: history, whoever
    /// publishes it.
    private var unpublishedIsHistory = false

    #if DEBUG
    /// Step 6.14. Stamps from actions absorbed but not yet folded into a
    /// published snapshot, so the road can be priced in two halves: arrival,
    /// and the fold that follows it.
    private var freshStamps: [(sender: String, seq: Int, sentAtMS: Int)] = []
    #endif

    private let snapshotSubject = CurrentValueSubject<Snapshot, Never>(.loading)
    var snapshotPublisher: AnyPublisher<Snapshot, Never> {
        snapshotSubject.eraseToAnyPublisher()
    }

    var snapshot: Snapshot {
        snapshotSubject.value
    }

    /// The newest `origin_server_ts` among the actions seen, or 0. What the
    /// host's clock is clamped to when an app asks the time.
    var newestOriginServerTimestamp: UInt64 {
        fold().newestTs
    }

    /// How many actions this reader holds: at most `maxKnownActions`.
    var knownActionCount: Int {
        Int(fold().knownCount)
    }

    /// Whether the post had more actions than a reader keeps. For good: a post
    /// once cut stays partial, and is written on no more.
    var isTruncated: Bool {
        fold().isTruncated
    }

    init(postEventID: String,
         ownUserID: String,
         load: @escaping LoadRelations,
         now: @escaping () -> TimeInterval = { SpiralAppClock.now() },
         wait: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds(max(0, $0))) }) {
        self.postEventID = postEventID
        self.ownUserID = ownUserID
        self.load = load
        self.now = now
        self.wait = wait
        post = SpiralAppPostState(postEventId: postEventID, ownUserId: ownUserID)
    }

    // MARK: - The read schedule

    /// Tell the crate's read schedule what happened, and do what it says: read
    /// now, set its one timer, or let the timer go.
    /// - Returns: the read this started, if it started one.
    @discardableResult
    func tell(_ event: SpiralReadEvent) -> Task<Void, Never>? {
        tell(event, at: now())
    }

    /// Wait for a verdict on the state, and say whether it may be shown.
    /// Bounded: a read that never answers is a read that failed. A post whose
    /// every read failed waits for the read under way, the person's Retry.
    /// What the reads say now, published or not: a read that ended while
    /// nobody looked counts.
    func verdict(within deadline: Duration) async -> Bool {
        let readiness = currentReadiness
        if readiness == .loading || (readiness == .failed && reading != nil) {
            await withCheckedContinuation { continuation in
                verdictWaiters.append(continuation)
                Task { [weak self] in
                    try? await Task.sleep(for: deadline)
                    self?.releaseVerdictWaiters()
                }
            }
        }
        return currentReadiness.isVouched
    }

    private func releaseVerdictWaiters() {
        let waiting = verdictWaiters
        verdictWaiters.removeAll()
        for continuation in waiting {
            continuation.resume()
        }
    }

    /// Nobody can see the post: keep what arrives without folding it, and read
    /// nothing for the feed, until `wake`.
    func sleep() {
        isDormant = true
        isShown = false
        tell(.hidden)
    }

    /// Somebody sees the post again, or writes to it: publish whatever arrived
    /// while nobody was looking, as catching up, since it happened before the
    /// reader looked again. Any read this asks for runs on its own.
    func wake() {
        isDormant = false
        isShown = true
        if hasUnpublishedActions {
            unpublishedIsHistory = true
        }
        // A read the schedule starts publishes what came with what it finds. Without one, what came while
        // nobody was looking is published now, and so is what a read that ended meanwhile said of the post: the
        // schedule asks for no read of a post already read.
        guard tell(.shown) == nil else { return }
        if (hasUnpublishedActions && post.readVerdict() == .read) || readiness(of: fold()) != snapshot.readiness {
            publish(catchUp: unpublishedIsHistory)
        }
    }

    /// The session is over: no more reads for it, and no timer left behind.
    func stop() {
        isDormant = true
        isShown = false
        // The schedule is told, and asks for nothing more: what it might say to a person's request still waiting
        // goes unanswered, since nobody is left to read for.
        _ = post.nextRead(nowS: max(latestTold, now()), event: .hidden)
        cancelTimer()
    }

    isolated deinit {
        timer?.cancel()
    }

    /// What the reads say of the post now, published or not.
    var currentReadiness: Readiness {
        readiness(of: fold())
    }

    /// Take actions delivered by the live subscription.
    ///
    /// The fast path: an action that arrives this way needs no refetch. The
    /// exception is an action whose `seq` opens a gap — that means history is
    /// missing, not that this event is wrong, so the schedule asks for the
    /// authoritative read to fill it in, and this returns once that read did.
    ///
    /// Deliveries repeat. The same event id arrives again after a lag reset,
    /// and again when a late room key lets it decrypt at last; the crate's
    /// reader upserts.
    func ingest(rawEventJSONs: [String]) async {
        let ownEventsBefore = ownEventIDsTakenIn.count
        let changed = absorb(rawEventJSONs)
        // An own event back is news for the session's writes on their way even when the fold doesn't change (a
        // repeat, a same-`seq` loser, one past the bound): it is published so the session sees it.
        let tookOwnEvent = ownEventIDsTakenIn.count > ownEventsBefore
        hasUnpublishedActions = hasUnpublishedActions || changed || tookOwnEvent

        let read = changed ? tell(.liveAbsorbed) : nil
        // Kept, not folded, while nobody is looking: waking folds what came,
        // once. The read this asked for publishes what it finds with it.
        if !isDormant, read == nil, hasUnpublishedActions, post.readVerdict() == .read {
            publish(catchUp: false)
        }
        await read?.value
    }

    #if DEBUG
    /// Runs, at once, every wait the schedule asks for that is at most
    /// `seconds` long: each timer is told `due` at its own time. A second is a
    /// refresh's reads (the crate's `GAP_READ_DELAY_S`), and no other wait.
    func runScheduleForTesting(waitingAtMost seconds: TimeInterval = 1) async {
        await reading?.value
        while let wakeAt, wakeAt <= latestTold + seconds {
            await tell(.due, at: wakeAt)?.value
        }
    }
    #endif

    // MARK: - Private

    private func tell(_ event: SpiralReadEvent, at time: TimeInterval) -> Task<Void, Never>? {
        latestTold = max(latestTold, time)
        // Each answer replaces the one before: at most one timer.
        cancelTimer()
        switch post.nextRead(nowS: time, event: event) {
        case .readNow:
            let read = Task { await readRelations() }
            reading = read
            return read
        case .wakeAt(let time):
            wakeAt = time
            timer = Task { [weak self, now, wait] in
                await wait(time - now())
                guard !Task.isCancelled, let self else { return }
                tell(.due, at: max(now(), time))
            }
            return nil
        case .idle:
            return nil
        }
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        wakeAt = nil
    }

    /// The read the schedule asked for: what it brought is absorbed and
    /// published, and the schedule told how it went. Returns once any read
    /// that answer started is over too.
    private func readRelations() async {
        let changed: Bool?
        do {
            changed = try await absorb(load(postEventID))
        } catch {
            MXLog.error("[SpiralApp] could not read relations for \(postEventID): \(error)")
            changed = nil
        }
        reading = nil
        if changed != nil {
            lastReadAt = now()
        }
        let next = tell(changed == nil ? .readFailed : .readSucceeded)

        // Marked only when the read RECOVERED history, or published what came
        // while nobody was looking. On a post with a hole that never closes,
        // every live action comes back through here and the read finds
        // nothing older; that push is live, or the post would never animate a
        // move again (review round 1).
        // Kept, not folded, while nobody is looking: waking publishes it, and what the read said of the post.
        if isDormant {
            if changed ?? false {
                hasUnpublishedActions = true
                unpublishedIsHistory = true
            }
        } else if (changed ?? false) || hasUnpublishedActions || readiness(of: fold()) != snapshot.readiness {
            publish(catchUp: (changed ?? false) || unpublishedIsHistory)
        }
        releaseVerdictWaiters()
        await next?.value
    }

    /// Take a batch of raw events into what this reader knows: actions of this
    /// post, redactions, and anything else, which the crate ignores. Folds
    /// nothing, so a post nobody is looking at can keep what arrives. Whether
    /// anything changed, the post becoming cut included.
    private func absorb(_ rawEventJSONs: [String]) -> Bool {
        let changed = post.absorb(rawEvents: rawEventJSONs)
        if changed {
            folded = nil
        }
        if watchesOwnEvents {
            noteOwnEvents(in: rawEventJSONs)
        }

        #if DEBUG
        if changed {
            for json in rawEventJSONs {
                stampArrival(json: json)
            }
        }
        #endif
        return changed
    }

    /// Notes the ids of this user's own actions in a batch, readable or redacted. Only events that name this user
    /// are read a second time, and only while a write is on its way.
    private func noteOwnEvents(in rawEventJSONs: [String]) {
        for json in rawEventJSONs where json.contains(ownUserID) {
            if let action = spiralParseAction(rawEvent: json, postId: postEventID) {
                if action.sender == ownUserID { ownEventIDsTakenIn.insert(action.eventId) }
            } else if let redaction = spiralRedaction(rawEvent: json) {
                ownEventIDsTakenIn.insert(redaction.eventId)
            }
        }
    }

    /// The crate's fold of what is known, for the app's language.
    private func fold() -> SpiralAppPostSnapshot {
        if let folded { return folded }
        let snapshot = post.snapshot(language: SpiralAppMount.appLanguage)
        folded = snapshot
        foldCount += 1
        return snapshot
    }

    /// What the reads say of the post (the crate's `readVerdict`): loading
    /// before one ended, failed while every one failed, then what the fold
    /// says — ready, or partial with what it misses (none when it was cut or
    /// stopped at the budget). A later failed read changes nothing.
    private func readiness(of folded: SpiralAppPostSnapshot) -> Readiness {
        switch post.readVerdict() {
        case .notRead: .loading
        case .failed: .failed
        case .read: folded.isReady ? .ready : .partial(missing: folded.missingSeqs.map(Int.init))
        }
    }

    private func publish(catchUp: Bool) {
        let folded = fold()
        let readiness = readiness(of: folded)
        hasUnpublishedActions = false
        unpublishedIsHistory = false
        snapshotSubject.send(Snapshot(stateJSON: folded.stateJson,
                                      seq: Int(folded.highestSeq),
                                      readiness: readiness,
                                      summary: folded.summary.map(SpiralAppSummary.init),
                                      awaitingReply: Set(folded.awaitingReply),
                                      catchUp: catchUp))
        if readiness != .loading {
            releaseVerdictWaiters()
        }

        #if DEBUG
        // The snapshot is out. Everything past this line — the push into the
        // frame and React's render — is measured by the app, not here.
        let now = Int(Date().timeIntervalSince1970 * 1000)
        for stamp in freshStamps {
            MXLog.info("[spiral-lat] fold sender=\(stamp.sender) seq=\(stamp.seq) ms=\(now - stamp.sentAtMS)")
        }
        freshStamps.removeAll()
        #endif
    }

    #if DEBUG
    /// Only what just happened. The authoritative read pulls the whole history
    /// back, and an hour-old action priced as if it were in flight would
    /// poison every percentile.
    private func stampArrival(json: String) {
        // Read by the crate first, which bounds how deep it nests.
        guard let action = spiralParseAction(rawEvent: json, postId: postEventID),
              let sentAtMS = Self.debugStamp(of: json) else { return }
        let ms = Int(Date().timeIntervalSince1970 * 1000) - sentAtMS
        guard ms > 0, ms < 60000 else { return }
        MXLog.info("[spiral-lat] arrive sender=\(action.sender) seq=\(action.seq) ms=\(ms)")
        freshStamps.append((action.sender, Int(action.seq), sentAtMS))
    }

    /// The moment an action left its author, when it was built by a debug
    /// build that stamps one. Read straight off the raw event so the
    /// production type stays exactly as it is.
    private static func debugStamp(of rawEventJSON: String) -> Int? {
        guard let data = rawEventJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = root["content"] as? [String: Any],
              let dbg = content["dbg"] as? [String: Any] else {
            return nil
        }
        return dbg["t"] as? Int
    }
    #endif
}
