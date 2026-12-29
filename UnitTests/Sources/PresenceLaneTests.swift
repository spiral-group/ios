//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, multi-account): an account's own presence PUTs go
// out in order across the flows that show it; an away that hasn't gone out
// is dropped when the account is shown again or signs out; a refused send
// isn't tried again by the lane (the SDK retries a 429 already).
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct PresenceLaneTests {
    private let clientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
    private let puts = PresencePUTs()

    init() {
        puts.attach(to: clientProxy)
    }

    @Test("Sends go out one after another, in the order they were asked for")
    func sendsInOrder() async throws {
        let lane = PresenceLane(clientProxy: clientProxy)
        puts.hold(call: 0)

        let first = Task { await lane.send(.online) }
        try await puts.waitForCalls(1)
        lane.sendAway(.unavailable)
        puts.release()
        await first.value
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online, .unavailable])
    }

    @Test("An away still waiting behind a slow send is dropped when the account is shown again, so online goes out once")
    func showingAgainDropsAWaitingAway() async throws {
        let lane = PresenceLane(clientProxy: clientProxy)
        puts.hold(call: 0)

        let first = Task { await lane.send(.online) }
        try await puts.waitForCalls(1)
        lane.sendAway(.unavailable)
        let back = Task { await lane.send(.online) } // The next flow, before the first PUT has landed.
        for _ in 0..<100 where lane.isAwayPending {
            await Task.yield()
        }
        puts.release()
        await first.value
        await back.value
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online])
    }

    @Test("An away already on its way is followed by the online of the account shown again")
    func anAwayOnItsWayIsFollowedByOnline() async throws {
        let lane = PresenceLane(clientProxy: clientProxy)
        await lane.send(.online)
        puts.hold(call: 1)

        lane.sendAway(.unavailable)
        try await puts.waitForCalls(2)
        let back = Task { await lane.send(.online) }
        puts.release()
        await back.value

        #expect(puts.presences == [.online, .unavailable, .online])
    }

    @Test("The account's sign-out drops a waiting away and queues nothing again")
    func closingDropsTheWaitingAway() async throws {
        let lane = PresenceLane(clientProxy: clientProxy)
        puts.hold(call: 0)

        let first = Task { await lane.send(.online) }
        try await puts.waitForCalls(1)
        lane.sendAway(.unavailable)
        lane.close()
        await lane.send(.online)
        lane.sendAway(.offline)
        puts.release()
        await first.value
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online])
    }

    @Test("A send the account is already left in isn't sent again")
    func noSecondIdenticalSend() async {
        let lane = PresenceLane(clientProxy: clientProxy)
        await lane.send(.online)
        await lane.send(.online)
        lane.sendAway(.unavailable)
        await lane.waitForQueuedSends()
        lane.sendAway(.unavailable)
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online, .unavailable])
    }

    // AGENT-PLATFORM (1.0.4, review round 2): the SDK already retries a 429 three times (`ClientFactory`'s
    // `retryLimit`); a retry of the lane's own would only hold the next state behind a stale one.
    @Test("A refused send isn't tried again, and the next state goes out at once")
    func aRefusedSendIsNotRetried() async {
        puts.rateLimit(call: 0, retryAfterMs: 3000)
        let lane = PresenceLane(clientProxy: clientProxy)
        
        await lane.send(.online)
        lane.sendAway(.unavailable)
        await lane.waitForQueuedSends()
        
        #expect(puts.presences == [.online, .unavailable])
    }
    
    @Test("A refused state asked for again goes out, rather than being skipped as already sent")
    func aRefusedStateAskedAgainGoesOut() async {
        puts.rateLimit(call: 0, retryAfterMs: nil)
        let lane = PresenceLane(clientProxy: clientProxy)
        
        await lane.send(.online)
        await lane.send(.online) // The next flow of the account.
        
        #expect(puts.presences == [.online, .online])
    }

    // AGENT-PLATFORM (1.0.4, review round 3): the dropped away mustn't hand back an online the server then refused.
    @Test("An online refused after the away behind it was dropped still goes out again for the account shown")
    func aRefusedOnlineBehindADroppedAwayGoesOutAgain() async throws {
        let lane = PresenceLane(clientProxy: clientProxy)
        puts.hold(call: 0)
        puts.rateLimit(call: 0, retryAfterMs: 3000)

        let first = Task { await lane.send(.online) }
        try await puts.waitForCalls(1)
        lane.sendAway(.unavailable)
        let back = Task { await lane.send(.online) } // The account is shown again before the refusal comes.
        for _ in 0..<100 where lane.isAwayPending {
            await Task.yield()
        }
        puts.release()
        await first.value
        await back.value
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online, .online])
    }

    // MARK: - A refused send and the sends that matched it (review round 4)

    @Test("An online refused while the away behind it hasn't started goes out again when the account is shown")
    func aRefusalUnderAWaitingAwayIsntHandedBack() async throws {
        // The away (send 2) is held before it starts until the account is shown again: in the app it starts the moment
        // the online is refused, and the account may be shown again first, or after it.
        let awayMayStart = PresenceGate()
        let lane = PresenceLane(clientProxy: clientProxy) { number in
            if number == 2 {
                await awayMayStart.wait()
            }
        }
        puts.hold(call: 0)
        puts.rateLimit(call: 0, retryAfterMs: 3000)

        let first = Task { await lane.send(.online) }
        try await puts.waitForCalls(1)
        lane.sendAway(.unavailable) // Queued behind the online on its way.
        puts.release()
        await first.value // The online was refused; the away hasn't started.
        let shownAgain = Task { await lane.send(.online) }
        for _ in 0..<100 where lane.isAwayPending {
            await Task.yield()
        }
        awayMayStart.open()
        await shownAgain.value
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online, .online], "the away behind the refused online handed it back as sent")
    }

    @Test("A send waiting on the one it matched doesn't send again if the account was hidden meanwhile")
    func noResendAfterTheAccountWasHiddenAgain() async throws {
        let lane = PresenceLane(clientProxy: clientProxy)
        puts.hold(call: 0)
        puts.rateLimit(call: 0, retryAfterMs: 3000)
        let first = Task { await lane.send(.online) }
        try await puts.waitForCalls(1)
        let skipped = Task { await lane.send(.online) } // Matches the one on its way, so waits for it.
        await settle()

        lane.sendAway(.unavailable)
        puts.release()
        await first.value
        await skipped.value
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online, .unavailable])
    }

    @Test("A send waiting on the one it matched doesn't send again once its flow stopped")
    func noResendForACancelledWaiter() async throws {
        let lane = PresenceLane(clientProxy: clientProxy)
        puts.hold(call: 0)
        puts.rateLimit(call: 0, retryAfterMs: 3000)
        let first = Task { await lane.send(.online) }
        try await puts.waitForCalls(1)
        let skipped = Task { await lane.send(.online) }
        await settle()

        skipped.cancel()
        puts.release()
        await first.value
        await skipped.value
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online])
    }

    @Test("Closing the lane while a send waits on the one it matched lets it return, and sends nothing more")
    func closingReleasesAWaiter() async throws {
        let lane = PresenceLane(clientProxy: clientProxy)
        puts.hold(call: 0)
        puts.rateLimit(call: 0, retryAfterMs: 3000)
        let first = Task { await lane.send(.online) }
        try await puts.waitForCalls(1)
        let skipped = Task { await lane.send(.online) }
        await settle()

        lane.close()
        puts.release()
        await first.value
        await skipped.value
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online])
    }

    @Test("A matched send and its resend both refused: two PUTs, no more")
    func aRefusedResendIsNotSentAgain() async throws {
        let lane = PresenceLane(clientProxy: clientProxy)
        puts.hold(call: 0)
        puts.rateLimit(call: 0, retryAfterMs: 3000)
        puts.rateLimit(call: 1, retryAfterMs: 3000)
        let first = Task { await lane.send(.online) }
        try await puts.waitForCalls(1)
        let skipped = Task { await lane.send(.online) }
        await settle()

        puts.release()
        await first.value
        await skipped.value
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.online, .online])
    }

    // MARK: - The sync after a background refresh

    @Test("The sync says again what the account is left in, after the sends queued before it")
    func restoresTheSyncPresence() async {
        let lane = PresenceLane(clientProxy: clientProxy)
        lane.sendAway(.offline) // Doesn't share its presence.
        lane.restoreSyncPresence(orElse: .unavailable)
        await lane.waitForQueuedSends()

        #expect(puts.presences == [.offline, .offline])
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.sendImmediately) == [true, false])
    }

    @Test("The sync of an account whose away was refused still says away; a signed-out account's says nothing")
    func restoresTheSyncPresenceAfterARefusal() async {
        puts.rateLimit(call: 0, retryAfterMs: 3000)
        let lane = PresenceLane(clientProxy: clientProxy)
        lane.sendAway(.unavailable)
        lane.restoreSyncPresence(orElse: .unavailable)
        await lane.waitForQueuedSends()
        #expect(puts.presences == [.unavailable, .unavailable])

        lane.restoreSyncPresence(orElse: .unavailable)
        lane.close()
        await lane.waitForQueuedSends()
        #expect(puts.presences.count == 2)
    }

    // MARK: - Helpers

    /// Lets a send just started reach its wait.
    private func settle() async {
        for _ in 0..<20 {
            await Task.yield()
        }
    }
}
