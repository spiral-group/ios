//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, SDK spiral.25; agreed with Android 2026-12-09): a post's
// writes on the way belong to the post in its room, for the person's session, not
// to one post session. A room, a thread and the pinned list each keep their own
// registry and so their own `SpiralAppPostSession` for a post, and a session stops
// when its row is trimmed or the person leaves the screen: a write it owned used to
// go with it, so the post came back without the move and a second tap went out
// under a new transaction id, the same `seq`, and landed twice.
//
// One owner per (person, room, post), shared by every live session of the post:
// each echoes, settles and redacts what the owner holds, and a new session for the
// same post inherits it. The owner publishes every change to all its holders and is
// forgotten only when it has neither holders nor writes.
//
// `RawSendError::MaybeSent` (the SDK's `spiral_apps.rs` documents the contract): a
// write that may have reached the server is answered to the post as sent and kept,
// and sent again under the SAME transaction id, which the server turns into the one
// event, until it lands. The resend stops only when the write lands, fails for good,
// is refused, the room is left, the post is gone or the person signs out.
//
// AGENT-PLATFORM (1.0.4, SDK spiral.26): a write whose event id the app doesn't
// know (its send under way, or one that may have been sent) is settled when its
// event comes back, found by the transaction id it went under
// (`SpiralAppPostState.settleReturnedWrite`), from the live feed or a read: the
// crate decides, the app has no matching rule of its own. Found, the write is
// known by that event and is sent no more; a send of it still under way changes
// nothing when it answers, and a copy (`Duplicate`) is redacted quietly. Every
// resend of a write that may have been sent says so (`mayHaveSent`), so the SDK
// never answers it «not sent».
//
// AGENT-PLATFORM (1.0.4, SDK spiral.28; docs DESIGNS/posts-moves-simplified.md,
// operator 2026-12-09): a write encryption refuses for a security change in the
// room (`InsecureDevices`, `IdentityViolations`, `CrossVerificationRequired`) is let go at once, answered
// `rejected` and never sent again: nobody is asked about the move, and the room
// shows its line (`movesPaused`), whose «Review» opens Element's resolve screen.
// A write that may have been sent and is then refused is let go with no «didn't
// count» line: if its event landed it counts when it arrives, as the room holds
// it; if not, the move is gone when the post reads the room. A lost write's resend
// that is refused does say the line: its event was redacted, so it can't count.
//
// The first send runs in a task the owner holds, not the bridge's: a caller
// cancelled mid-send (a WebView or a session torn down) can't turn a send under
// way into a failure.
//

import Foundation
import MatrixRustSDK

/// A live session of a post, holding a share of its writes on the way.
@MainActor
protocol SpiralAppPostWritesHolder: AnyObject {
    /// The holder's read of the post: what it settles a returned write with.
    var stateReader: SpiralAppStateReader { get }
    /// The writes on the way changed: echo them.
    func writesChanged()
    /// A move of the person's lost its place and wasn't sent again: tell them.
    func moveNotCounted()
    /// Encryption refused a move for a security change: the room's line, for `paused`.
    func movesPaused(_ paused: SpiralMovesPaused)
}

/// The writes on the way of one post in one room, for one person's session.
@MainActor
final class SpiralAppPostWrites {
    struct Write {
        /// The write as Rust keeps it (`prepareWrite`, `writeSummary`).
        let write: SpiralPendingWrite
        /// The action as it goes out, sent again as it is under `write.transactionId`.
        let contentJSON: String
        /// The id the send returned; nil while it is under way, or may have been sent.
        var eventID: String?
        /// `MaybeSent`: being sent again under its transaction id until it lands.
        var mayHaveBeenSent = false
    }

    let postEventID: String
    /// The newest holder's room: what a resend goes through.
    private(set) var roomProxy: JoinedRoomProxyProtocol
    private(set) var writes: [Write] = []
    private var holders: [WeakHolder] = []
    /// Resends of writes that may have been sent, by transaction id.
    private var resending: [String: Task<Void, Never>] = [:]
    /// Signed out, or the owner table let go of it: nothing more is sent.
    private(set) var isEnded = false
    private let now: () -> TimeInterval
    private let wait: (TimeInterval) async -> Void
    private let isPostGone: (JoinedRoomProxyProtocol, String) async -> Bool

    /// Told once nothing holds it and nothing is on the way: its table forgets it.
    var onIdle: (() -> Void)?

    /// The first wait before a write that may have been sent goes again, doubling up to `longestResendDelay`.
    static let firstResendDelay: TimeInterval = 2
    static let longestResendDelay: TimeInterval = 60

    /// - Parameter now: seconds on `SpiralAppClock`, which the touches and `SpiralWriteStart` use.
    /// - Parameter wait: waits that many seconds, or until cancelled: the resend's backoff.
    /// - Parameter isPostGone: whether the post's own event is gone (redacted); a failure to read it is not.
    init(postEventID: String,
         roomProxy: JoinedRoomProxyProtocol,
         now: @escaping () -> TimeInterval = { SpiralAppClock.now() },
         wait: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds(max(0, $0))) },
         isPostGone: @escaping (JoinedRoomProxyProtocol, String) async -> Bool = SpiralAppPostWrites.postEventIsRedacted) {
        self.postEventID = postEventID
        self.roomProxy = roomProxy
        self.now = now
        self.wait = wait
        self.isPostGone = isPostGone
    }

    /// What Rust is given as the writes on the way.
    var pending: [SpiralPendingWrite] {
        writes.map(\.write)
    }

    var holderCount: Int {
        liveHolders.count
    }

    var isIdle: Bool {
        liveHolders.isEmpty && writes.isEmpty
    }

    // MARK: - Holders

    /// A session of the post takes its share; the room it was opened in is the one resends go through from now.
    func attach(_ holder: SpiralAppPostWritesHolder, roomProxy: JoinedRoomProxyProtocol) {
        holders.removeAll { $0.value == nil || $0.value === holder }
        holders.append(WeakHolder(holder))
        self.roomProxy = roomProxy
        holder.writesChanged()
    }

    /// A session stopped: the writes stay with the others, or with nobody until a new session takes them.
    func detach(_ holder: SpiralAppPostWritesHolder) {
        holders.removeAll { $0.value == nil || $0.value === holder }
        noteIfIdle()
    }

    /// Signed out: nothing more is sent, and nothing is kept.
    func end() {
        isEnded = true
        resending.values.forEach { $0.cancel() }
        resending = [:]
        writes = []
        holders = []
    }

    // MARK: - Writes

    /// A write about to go out: every holder echoes it now, before the round trip. Refused once signed out.
    func add(_ write: Write) -> Bool {
        guard !isEnded else { return false }
        writes.append(write)
        publish()
        return true
    }

    /// The first send of `write`, already `add`ed, for a post's shell waiting on it since `startedAt` (its `apply`).
    /// `MaybeSent` answers the post as sent: the write stays and goes again under its transaction id. A refusal for a
    /// security change lets it go, and the room shows its line.
    func send(_ write: SpiralPendingWrite, startedAt: TimeInterval) async -> Result<Void, SpiralAppPostError> {
        guard let entry = writes.first(where: { $0.write == write && $0.eventID == nil }) else {
            return .failure(.stateNotReady) // signed out between the two: nothing is sent
        }
        // The owner's own task: cancelling the caller (the bridge's task, a torn-down WebView) mid-send must not
        // cancel the SDK's call, which would answer a send under way as failed rather than «may have been sent».
        let sending = Task { await self.sendOnce(entry, sentAt: startedAt) }
        let answer = await sending.value
        if !isEnded, index(of: write) == nil {
            // Its event came back while the send was under way and settled it: the answer changes nothing.
            return .success(())
        }
        switch answer {
        case .success(let eventID):
            sent(write, eventID: eventID)
            return .success(())
        case .failure(.maybeSent):
            mayHaveBeenSent(write)
            return .success(())
        case .failure(.refusedForSecurity(let failure)):
            letGo(write)
            tellMovesPaused(failure)
            return .failure(.refusedForSecurity(failure))
        case .failure(let error):
            // A first send that failed was not sent: offline before any try, or refused before any request.
            letGo(write)
            return .failure(error)
        }
    }

    /// Settles the writes whose own event a holder's reader has taken in, back or redacted: each is asked about
    /// once, as it leaves or is replaced by its resend. Holders other than `caller` are told; whether any was settled.
    /// A write whose event id isn't known (on the way) is asked about by its transaction id.
    @discardableResult
    func settleWritesBack(from caller: SpiralAppPostWritesHolder? = nil) -> Bool {
        var settled = false
        for holder in liveHolders {
            let reader = holder.stateReader
            let back = writes.compactMap(\.eventID).filter(reader.ownEventIDsTakenIn.contains)
            for eventID in back {
                settle(eventID, with: reader)
                settled = true
            }
            for transactionID in writes.filter({ $0.eventID == nil }).map(\.write.transactionId) where settleReturned(transactionID, with: reader) {
                settled = true
            }
        }
        if settled {
            publish(except: caller)
            noteIfIdle()
        }
        return settled
    }

    // MARK: - Private

    private var liveHolders: [SpiralAppPostWritesHolder] {
        holders.compactMap(\.value)
    }

    /// The session opened last: the one the person is most likely looking at.
    private var newestHolder: SpiralAppPostWritesHolder? {
        liveHolders.last
    }

    /// The person is told their move didn't count, by the session they're likely looking at; with none, nobody is.
    private func sayTheLine() {
        newestHolder?.moveNotCounted()
    }

    /// The room's line for a refused move, by the session the person is likely looking at; with none, nobody is told
    /// and nothing is kept.
    private func tellMovesPaused(_ paused: SpiralMovesPaused) {
        newestHolder?.movesPaused(paused)
    }

    private func publish(except caller: SpiralAppPostWritesHolder? = nil) {
        for holder in liveHolders where holder !== caller {
            holder.writesChanged()
        }
    }

    private func noteIfIdle() {
        if isIdle { onIdle?() }
    }

    private func index(of write: SpiralPendingWrite) -> Int? {
        writes.firstIndex { $0.write == write && $0.eventID == nil }
    }

    /// The send of `write` answered with its event's id. The event may be back already.
    private func sent(_ write: SpiralPendingWrite, eventID: String?) {
        guard let index = index(of: write) else { return }
        writes[index].eventID = eventID
        writes[index].mayHaveBeenSent = false
        if !settleWritesBack() {
            publish()
        }
    }

    /// It is on the way no more, and isn't sent again: should an event of it land, it counts as the room holds it.
    private func letGo(_ write: SpiralPendingWrite, sayingTheLine: Bool = false) {
        if let index = index(of: write) {
            writes.remove(at: index)
        }
        resending[write.transactionId] = nil
        publish()
        if sayingTheLine {
            sayTheLine()
        }
        noteIfIdle()
    }

    private func mayHaveBeenSent(_ write: SpiralPendingWrite) {
        guard !isEnded, let index = index(of: write) else { return }
        writes[index].mayHaveBeenSent = true
        MXLog.info("[SpiralApp] a write of \(postEventID) may have been sent; it is sent again under its transaction id")
        guard resending[write.transactionId] == nil else { return }
        resending[write.transactionId] = Task { [weak self] in
            await self?.keepSending(write)
        }
    }

    /// Sends a write that may have been sent again, under its transaction id, with a growing wait, until it lands,
    /// fails for good, is refused, the room is left, the post is gone or the person signs out.
    private func keepSending(_ write: SpiralPendingWrite) async {
        defer { resending[write.transactionId] = nil }
        var delay = Self.firstResendDelay
        while !isEnded, !Task.isCancelled {
            await wait(delay)
            delay = min(delay * 2, Self.longestResendDelay)
            guard !isEnded, !Task.isCancelled, writes.contains(where: { $0.write == write && $0.mayHaveBeenSent }) else { return }
            guard roomProxy.infoPublisher.value.membership == .joined else {
                MXLog.info("[SpiralApp] a write of \(postEventID) isn't sent again: the room was left")
                letGo(write)
                return
            }
            if await isPostGone(roomProxy, postEventID) {
                MXLog.info("[SpiralApp] a write of \(postEventID) isn't sent again: the post is gone")
                letGo(write)
                return
            }
            guard !isEnded, let entry = writes.first(where: { $0.write == write && $0.mayHaveBeenSent }) else { return }
            // No shell waits on it: it carries no start.
            let answer = await sendOnce(entry, sentAt: nil)
            // Its event came back while it was being sent and settled it: the answer changes nothing.
            guard index(of: write) != nil else { return }
            switch answer {
            case .success(let eventID):
                sent(write, eventID: eventID)
                return
            case .failure(.maybeSent):
                continue
            case .failure(.refusedForSecurity(let failure)):
                // Its post was answered as sent, and it may have landed: the room decides, and no «didn't count» line
                // is said (the one known silent case). The room's line is, as for every refused move.
                MXLog.info("[SpiralApp] a write of \(postEventID) that may have been sent was refused; it isn't sent again")
                letGo(write)
                tellMovesPaused(failure)
                return
            case .failure(let error):
                MXLog.warning("[SpiralApp] a write of \(postEventID) that may have been sent failed when sent again: \(error)")
                letGo(write, sayingTheLine: true)
                return
            }
        }
    }

    /// What becomes of the write whose own event `eventID` is back, as the crate says, done as it says.
    private func settle(_ eventID: String, with reader: SpiralAppStateReader) {
        guard let index = writes.firstIndex(where: { $0.eventID == eventID }) else { return }
        let write = writes[index]
        var others = writes
        others.remove(at: index)
        let settlement: SpiralAppLostWrite
        do {
            settlement = try SpiralAppLostWrite(reader.post.settleOwnWrite(eventId: eventID, write: write.write, pending: others.map(\.write)))
        } catch {
            // Back all the same: it leaves, as it did before the crate answered this.
            MXLog.warning("[SpiralApp] a returned write of \(postEventID) couldn't be settled: \(error)")
            settlement = .landed
        }
        apply(settlement, toWriteAt: index)
    }

    /// A write on the way whose event id isn't known, if its event is back by `transactionID`: known by that event
    /// from now, sent no more, and settled as the crate says. Whether it was back.
    private func settleReturned(_ transactionID: String, with reader: SpiralAppStateReader) -> Bool {
        guard let index = writes.firstIndex(where: { $0.write.transactionId == transactionID && $0.eventID == nil }) else { return false }
        var others = writes
        others.remove(at: index)
        let returned: SpiralReturnedWrite
        do {
            guard let back = try reader.post.settleReturnedWrite(write: writes[index].write, pending: others.map(\.write)) else {
                return false
            }
            returned = back
        } catch {
            MXLog.warning("[SpiralApp] a write of \(postEventID) on the way couldn't be asked about: \(error)")
            return false
        }
        resending.removeValue(forKey: transactionID)?.cancel()
        writes[index].eventID = returned.eventId
        writes[index].mayHaveBeenSent = false
        apply(SpiralAppLostWrite(returned.outcome), toWriteAt: index)
        return true
    }

    /// Does what the crate said of the write at `index`, whose event is back.
    private func apply(_ settlement: SpiralAppLostWrite, toWriteAt index: Int) {
        if case .resend(let again, let contentJSON, _, _) = settlement {
            // Whom the lost write mentioned had their push: the resend, which mentions nobody, keeps them waited on
            // (Rust carries the lost write's mentions and answers on `again`).
            writes[index] = Write(write: again, contentJSON: contentJSON)
        } else {
            writes.remove(at: index)
        }
        if settlement.tellsThePerson {
            MXLog.info("[SpiralApp] a lost write of \(postEventID) wasn't sent again")
            sayTheLine()
        }
        guard let lost = settlement.redactEventID else { return }
        // Outlives every session on purpose: a resend under way is the person's move. Rust's order
        // (`settleOwnWrite`): the lost event goes first — first-wins already dropped it — then the resend, so a try
        // whose answer was lost is one event at the server.
        Task {
            await redact(lost)
            if case .resend(let again, _, _, _) = settlement, let entry = writes.first(where: { $0.write == again && $0.eventID == nil }) {
                await resendLost(entry)
            }
        }
    }

    /// Sends a lost write again with the content the crate built, as it is, under the crate's transaction id. No
    /// shell waits on it, so it carries no start. Failing for good is a move that didn't count; it is not sent a third time.
    private func resendLost(_ entry: Write) async {
        let answer = await sendOnce(entry, sentAt: nil)
        // Its event came back while it was being sent and settled it: the answer changes nothing.
        guard index(of: entry.write) != nil else { return }
        switch answer {
        case .success(let eventID):
            sent(entry.write, eventID: eventID)
        case .failure(.maybeSent):
            mayHaveBeenSent(entry.write)
        case .failure(.refusedForSecurity(let failure)):
            // Its lost event was redacted and the resend never went out: the move is known not to count, and the room's
            // banner says why. «Didn't count» is said last, so it is the notice left showing.
            MXLog.info("[SpiralApp] a lost write of \(postEventID) was refused when sent again")
            tellMovesPaused(failure)
            letGo(entry.write, sayingTheLine: true)
        case .failure(let error):
            MXLog.warning("[SpiralApp] a lost write of \(postEventID) couldn't be sent again: \(error)")
            letGo(entry.write, sayingTheLine: true)
        }
    }

    /// One send of `entry`. `sentAt` is when the post's shell started waiting for it (its `apply`), nil for a resend no
    /// shell waits on.
    private func sendOnce(_ entry: Write, sentAt: TimeInterval?) async -> Result<String, SpiralAppPostError> {
        let start = sentAt.map { [now] in SpiralWriteStart(startedAt: $0, nowS: now()) }
        // A write an earlier send said may have been sent says so on every send of it: then the SDK never answers it
        // «not sent» (a lost answer followed by an offline resend stays «may have been sent»).
        return await roomProxy.sendSpiralPostAction(content: entry.contentJSON, transactionID: entry.write.transactionId,
                                                    start: start, mayHaveSent: entry.mayHaveBeenSent)
            .mapError(SpiralAppPostError.init(sendFailure:))
    }

    /// Redacts a lost event of this user's; once more if that fails, then gives up.
    private func redact(_ eventID: String) async {
        for attempt in 1...Self.redactAttempts {
            guard case .failure(let error) = await roomProxy.redactLostSpiralWrite(eventID, reason: spiralLostWriteRedactionReason()) else { return }
            MXLog.warning("[SpiralApp] a lost event \(eventID) couldn't be redacted (attempt \(attempt)): \(error)")
        }
    }

    private static let redactAttempts = 2

    /// Whether the post's own event is redacted: its content can't be read. A failure to read the event isn't «gone».
    nonisolated static func postEventIsRedacted(_ roomProxy: JoinedRoomProxyProtocol, _ eventID: String) async -> Bool {
        guard case .success(let event) = await roomProxy.loadOrFetchEventDetails(for: eventID) else { return false }
        return (try? event.content()) == nil
    }

    private final class WeakHolder {
        weak var value: SpiralAppPostWritesHolder?

        init(_ value: SpiralAppPostWritesHolder) {
            self.value = value
        }
    }
}

/// Every post's writes on the way, for every person signed in on this phone: one owner per (person, room, post).
@MainActor
final class SpiralAppPostWriteOwners {
    /// The app's one table. Tests make their own.
    static let shared = SpiralAppPostWriteOwners()

    private struct Key: Hashable {
        let userID: String
        let roomID: String
        let postEventID: String
    }

    private var owners: [Key: SpiralAppPostWrites] = [:]
    private let makeOwner: (String, JoinedRoomProxyProtocol) -> SpiralAppPostWrites

    init(makeOwner: @escaping (String, JoinedRoomProxyProtocol) -> SpiralAppPostWrites = { SpiralAppPostWrites(postEventID: $0, roomProxy: $1) }) {
        self.makeOwner = makeOwner
    }

    /// The owner of the writes of `postEventID` in `roomProxy`'s room, for its person: the one already there, or a new one.
    func owner(of postEventID: String, in roomProxy: JoinedRoomProxyProtocol) -> SpiralAppPostWrites {
        let key = Key(userID: roomProxy.ownUserID, roomID: roomProxy.id, postEventID: postEventID)
        if let owner = owners[key], !owner.isEnded {
            return owner
        }
        let owner = makeOwner(postEventID, roomProxy)
        owner.onIdle = { [weak self, weak owner] in
            guard let self, let owner, owners[key] === owner else { return }
            owners[key] = nil
        }
        owners[key] = owner
        return owner
    }

    /// The person signed out: their writes on the way stop, and nothing of theirs is kept.
    func signedOut(userID: String) {
        for (key, owner) in owners where key.userID == userID {
            owner.end()
            owners[key] = nil
        }
    }

    var countForTesting: Int {
        owners.count
    }
}
