//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, multi-account rows 10 and 23): one account's own
// presence PUTs, in order. A flow's `PresenceService` lives as long as the
// flow, but the account outlives it on a switch: the away the leaving flow
// sends and the online of the account's next flow go through this one lane,
// held by the session, so a late away can't land after the new online. An
// away that hasn't gone out yet when the account comes back is dropped, and
// the account's sign-out drops it too: its token is about to go, or gone.
//
// No retry of its own: the SDK already retries a transient failure, a 429
// included (`ClientFactory`'s `retryLimit`). A refused send just ends, and
// the next state wanted goes out as soon as it is asked for.
//

import Foundation

final class PresenceLane {
    private let clientProxy: ClientProxyProtocol

    /// The last send queued; the next one waits for it.
    private var tail: Task<Void, Never>?
    /// Counts the sends queued, so each has a number.
    private var queuedCount = 0
    /// What the account is left in once everything queued is sent; `nil` before the first send, or after the send
    /// it came from was refused, when what the server holds isn't known.
    private var queuedPresence: ClientProxyPresence?
    /// The number of the send `queuedPresence` came from.
    private var queuedPresenceNumber = 0
    private var pendingAway: PendingAway?
    private var isClosed = false
    /// Awaited as each send's turn comes, with its 1-based number, before it starts; a test holds one there.
    private let beforeSending: (Int) async -> Void

    init(clientProxy: ClientProxyProtocol, beforeSending: @escaping (Int) async -> Void = { _ in }) {
        self.clientProxy = clientProxy
        self.beforeSending = beforeSending
    }

    /// Whether an away waits to go out.
    var isAwayPending: Bool {
        pendingAway != nil
    }

    /// Sends `presence` after everything queued before it, and returns once it went out, or wasn't needed (the
    /// account is already left in it). The account is shown, so an away still waiting is dropped first. A closed lane
    /// refuses it at once. A send that matched one on its way waits for that one and, if it was refused, goes out
    /// again, once; a waiter returns when the PUTs queued before it end, also when the lane was closed meanwhile, and a
    /// second waiter on the same state doesn't wait for the first one's resend.
    func send(_ presence: ClientProxyPresence) async {
        dropPendingAway()
        guard !isClosed else { return }
        if let task = enqueue(presence, away: nil) {
            await task.value
            return
        }
        // Already what the account is left in, or about to be: once that is sent, a refusal means it goes out again.
        // Once only: a second refusal waits for the next state asked for.
        await waitForQueuedSends()
        // Not if the account was hidden meanwhile, or its flow stopped.
        guard pendingAway == nil, !Task.isCancelled else { return }
        await enqueue(presence, away: nil)?.value
    }

    /// The account is no longer shown: `presence` (away, or offline when not sharing) after what is queued, unless
    /// the account is shown again or signs out before it goes out.
    func sendAway(_ presence: ClientProxyPresence) {
        dropPendingAway()
        let away = PendingAway(presenceBefore: queuedPresence, numberBefore: queuedPresenceNumber)
        if enqueue(presence, away: away) != nil {
            pendingAway = away
        }
    }

    /// The account's sync says what the account is left in (`presence` when that isn't known), with no PUT, after what
    /// is queued: a background refresh makes every account's sync say offline.
    func restoreSyncPresence(orElse presence: ClientProxyPresence) {
        let previous = tail
        tail = Task { [weak self] in
            await previous?.value
            guard let self, !isClosed else { return }
            _ = await clientProxy.configurePresence(queuedPresence ?? presence, sendImmediately: false)
        }
    }

    /// The account signs out: a waiting away is dropped, and nothing is queued again.
    func close() {
        isClosed = true
        dropPendingAway()
    }

    /// Returns once everything queued so far has gone out, or was dropped.
    func waitForQueuedSends() async {
        while let task = tail {
            await task.value
            if tail == task { return }
        }
    }

    // MARK: - Private

    private final class PendingAway {
        /// What the account was left in before the away was queued, and the send it came from, for when the away is
        /// dropped before it started.
        var presenceBefore: ClientProxyPresence?
        let numberBefore: Int
        var hasStarted = false
        var isDropped = false

        init(presenceBefore: ClientProxyPresence?, numberBefore: Int) {
            self.presenceBefore = presenceBefore
            self.numberBefore = numberBefore
        }
    }

    private func dropPendingAway() {
        guard let away = pendingAway else { return }
        pendingAway = nil
        away.isDropped = true
        // One on its way is left to finish, and the account is then left in the away.
        if !away.hasStarted {
            queuedPresence = away.presenceBefore
            queuedPresenceNumber = away.numberBefore
        }
    }

    private func enqueue(_ presence: ClientProxyPresence, away: PendingAway?) -> Task<Void, Never>? {
        guard !isClosed, presence != queuedPresence else { return nil }
        queuedCount += 1
        let number = queuedCount
        queuedPresence = presence
        queuedPresenceNumber = number
        let previous = tail
        let task = Task { [weak self] in
            await previous?.value
            await self?.perform(presence, number: number, away: away)
        }
        tail = task
        return task
    }

    private func perform(_ presence: ClientProxyPresence, number: Int, away: PendingAway?) async {
        await beforeSending(number)
        guard !isClosed, away?.isDropped != true else { return }
        away?.hasStarted = true
        guard case .failure = await clientProxy.configurePresence(presence, sendImmediately: true) else { return }
        // Refused: if the account is still taken to be left in it (nothing queued since, or only an away dropped
        // since), what the server holds isn't known, and the same state asked for again goes out.
        if queuedPresenceNumber == number {
            queuedPresence = nil
        }
        // Nor may an away queued behind it, not started yet, hand that state back if it's dropped.
        if let pendingAway, !pendingAway.hasStarted, pendingAway.numberBefore == number {
            pendingAway.presenceBefore = nil
        }
    }
}
