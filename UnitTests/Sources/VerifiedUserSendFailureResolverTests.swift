//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066 § 5.87): the resolve screen for a send that did
// not go through the send queue, and that its queue behaviour did not move.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct VerifiedUserSendFailureResolverTests {
    private let alice = "@alice:matrix.org"
    private let bob = "@bob:matrix.org"

    // MARK: - The send queue: upstream's behaviour

    /// Every answer ignores the WHOLE failure and resends, exactly as before
    /// the resolver existed.
    @Test
    func theQueueResolvesTheWholeFailureOnEveryAnswer() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let devices = [alice: ["A1"], bob: ["B1"]]
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: .hasUnsignedDevice(devices: devices),
                                                                      resolver: .sendQueue(sendHandle: .mock, roomProxy: roomProxy),
                                                                      userIndicatorController: UserIndicatorControllerMock())

        try await answerEveryone(viewModel, count: 2)

        let calls = roomProxy.ignoreDeviceTrustAndResendDevicesSendHandleReceivedInvocations
        #expect(calls.count == 2)
        #expect(calls.allSatisfy { $0.devices == devices })
        #expect(!roomProxy.ignoreDeviceTrustDevicesCalled)
    }

    // MARK: - A raw send

    /// One user at a time, and nothing sent from the sheet: the send goes again once, after the last answer and once
    /// the sheet has gone, in the caller's own task (1.0.4, agreed with Android). A raw send has no queue item, and
    /// sending after each answer would repeat the event once it went through.
    @Test
    func aRawSendAsksEachUserThenSendsOnceTheSheetHasGone() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let attempts = Attempts([.failure(.verifiedUser(.hasUnsignedDevice(devices: [alice: ["A1"], bob: ["B1"]]))), .success("$sent")])
        let presented = Presented()
        let send = Task { await RawSendResolution.send(roomProxy: roomProxy, present: presented.record, attempt: attempts.next) }
        try await waitUntil { presented.resolver != nil }
        let viewModel = try ResolveVerifiedUserSendFailureScreenViewModel(failure: #require(presented.failure),
                                                                          resolver: #require(presented.resolver),
                                                                          userIndicatorController: UserIndicatorControllerMock())

        let deferredFailure = deferFailure(viewModel.actionsPublisher, timeout: .seconds(1)) { $0 == .dismiss }
        viewModel.context.send(viewAction: .resolveAndResend)
        try await deferredFailure.fulfill()
        #expect(roomProxy.ignoreDeviceTrustDevicesReceivedInvocations.count == 1)
        #expect(roomProxy.ignoreDeviceTrustDevicesReceivedInvocations.first?.count == 1, "only the user on screen")

        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss }
        viewModel.context.send(viewAction: .resolveAndResend)
        try await deferred.fulfill()
        let answered = roomProxy.ignoreDeviceTrustDevicesReceivedInvocations.flatMap(\.keys)
        #expect(Set(answered) == [alice, bob])
        #expect(attempts.count == 1, "nothing is sent while the sheet is up")
        #expect(!roomProxy.ignoreDeviceTrustAndResendDevicesSendHandleCalled)

        try #require(presented.resolver).finished()
        guard case .sent("$sent") = await send.value else {
            Issue.record("expected the resend's event")
            return
        }
        #expect(attempts.count == 2)
    }

    /// A raw send's refusal is logged by its kind and count: logs are mailed to support, and the users and devices it
    /// names are not theirs to read (the review of `786b739bc3`).
    @Test
    func aRawSendsRefusalIsLoggedWithoutItsUsers() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let attempts = Attempts([.failure(.verifiedUser(.hasUnsignedDevice(devices: [alice: ["ALICEDEVICE"], bob: ["BOBDEVICE"]])))])

        let log = try await LogCapture.text {
            _ = await RawSendResolution.send(roomProxy: roomProxy, present: { _, _ in }, appearanceDeadline: .zero, attempt: attempts.next)
        }

        #expect(log.contains("unsigned devices of 2 verified user(s)"))
        #expect(!log.contains(alice) && !log.contains(bob))
        #expect(!log.contains("ALICEDEVICE") && !log.contains("BOBDEVICE"))
    }

    @Test
    func aChangedIdentityIsWithdrawnThenSent() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let resolution = RawSendResolution(roomProxy: roomProxy)
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: .changedIdentity(users: [alice]),
                                                                      resolver: resolution.resolver,
                                                                      userIndicatorController: UserIndicatorControllerMock())

        try await answerEveryone(viewModel, count: 1)
        resolution.resolver.finished()

        #expect(roomProxy.withdrawVerificationUserIDsReceivedInvocations == [[alice]])
        #expect(await resolution.decision() == .sendAgain)
    }

    /// «Retry» changes nothing and sends again once the sheet has gone.
    @Test
    func retryIsADecisionToSendAgain() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let resolution = RawSendResolution(roomProxy: roomProxy)
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: .changedIdentity(users: [alice]),
                                                                      resolver: resolution.resolver,
                                                                      userIndicatorController: UserIndicatorControllerMock())

        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss }
        viewModel.context.send(viewAction: .resend)
        try await deferred.fulfill()
        resolution.resolver.finished()

        #expect(!roomProxy.withdrawVerificationUserIDsCalled)
        #expect(await resolution.decision() == .sendAgain)
    }

    /// «Cancel for now», or the sheet swiped away before any decision: «Not now», and nothing is sent again.
    @Test
    func aDismissalBeforeSendAnywayIsNotNow() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let attempts = Attempts([.failure(.verifiedUser(.changedIdentity(users: [alice]))), .success("$sent")])
        let presented = Presented()
        let send = Task { await RawSendResolution.send(roomProxy: roomProxy, present: presented.record, attempt: attempts.next) }
        try await waitUntil { presented.resolver != nil }

        let resolver = try #require(presented.resolver)
        resolver.finished()
        resolver.finished() // the sheet's two ways out, both taken

        guard case .notNow = await send.value else {
            Issue.record("expected «not now»")
            return
        }
        #expect(attempts.count == 1)
        #expect(!roomProxy.withdrawVerificationUserIDsCalled)
    }

    /// «Send anyway», the sheet gone, and the dismissal coming again while the resend runs: the caller gets that
    /// resend's own result, success or failure. A swipe mid-resend used to answer «not sent» for a post that went out.
    @Test(arguments: [true, false])
    func aDismissalDuringTheResendKeepsTheResendsResult(resendSucceeds: Bool) async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: [alice])
        let attempts = Attempts([.failure(.verifiedUser(refusal)), resendSucceeds ? .success("$second") : .failure(.eventNotFound)])
        let hold = Hold()
        attempts.holdFrom = 2
        attempts.hold = hold
        let presented = Presented()
        let send = Task { await RawSendResolution.send(roomProxy: roomProxy, present: presented.record, attempt: attempts.next) }
        try await waitUntil { presented.resolver != nil }
        let viewModel = try ResolveVerifiedUserSendFailureScreenViewModel(failure: refusal,
                                                                          resolver: #require(presented.resolver),
                                                                          userIndicatorController: UserIndicatorControllerMock())

        try await answerEveryone(viewModel, count: 1) // «Send anyway»: the sheet closes
        try #require(presented.resolver).finished()
        try await waitUntil { hold.isWaiting }
        try #require(presented.resolver).finished() // a swipe, while the resend runs
        hold.release()

        switch await send.value {
        case .sent(let eventID):
            #expect(resendSucceeds)
            #expect(eventID == "$second")
        case .failed(.eventNotFound):
            #expect(!resendSucceeds)
        default:
            Issue.record("expected the resend's own result")
        }
        #expect(attempts.count == 2)
    }

    /// Only a refusal for a verified user asks; any other failure is returned
    /// as it was, and a send that works asks nothing.
    @Test
    func onlyAVerifiedUserRefusalAsks() async {
        let roomProxy = JoinedRoomProxyMock(.init())
        var asked = 0

        let sent: RawSendOutcome<String> = await RawSendResolution.send(roomProxy: roomProxy,
                                                                        present: { _, _ in asked += 1 },
                                                                        attempt: { .success("$sent") })
        guard case .sent("$sent") = sent else {
            Issue.record("expected the event, got \(sent)")
            return
        }

        let failed: RawSendOutcome<String> = await RawSendResolution.send(roomProxy: roomProxy,
                                                                          present: { _, _ in asked += 1 },
                                                                          attempt: { .failure(.eventNotFound) })
        guard case .failed(.eventNotFound) = failed else {
            Issue.record("expected the failure as it was, got \(failed)")
            return
        }
        #expect(asked == 0)
    }

    /// A refusal that names no one asks no one (Element's resolve screen stops the app for it): it is the send's
    /// failure, said as one, as on Android.
    @Test(arguments: [TimelineItemSendFailure.VerifiedUser.hasUnsignedDevice(devices: [:]), .changedIdentity(users: [])])
    func aRefusalNamingNoOneFailsWithoutAsking(failure: TimelineItemSendFailure.VerifiedUser) async {
        let roomProxy = JoinedRoomProxyMock(.init())
        var attempts = 0
        var asked = 0
        let result: RawSendOutcome<String> = await RawSendResolution.send(roomProxy: roomProxy,
                                                                          present: { _, _ in asked += 1 },
                                                                          attempt: {
                                                                              attempts += 1
                                                                              return .failure(.verifiedUser(failure))
                                                                          })

        guard case .failed(.verifiedUser) = result else {
            Issue.record("expected the refusal as the failure, got \(result)")
            return
        }
        #expect(asked == 0)
        #expect(attempts == 1)
    }

    /// Refused again after each «Send anyway» (a new device each time): asked at most three times, then the refusal
    /// is the send's failure, said as one, as on Android.
    @Test
    func aSendRefusedAgainIsAskedAtMostThreeTimes() async {
        let roomProxy = JoinedRoomProxyMock(.init())
        var attempts = 0
        var asked = 0
        let result: RawSendOutcome<String> = await RawSendResolution.send(roomProxy: roomProxy,
                                                                          present: { failure, resolver in
                                                                              asked += 1
                                                                              Task {
                                                                                  _ = await resolver.resolve(failure, failure, true)
                                                                                  resolver.finished()
                                                                              }
                                                                          },
                                                                          attempt: {
                                                                              attempts += 1
                                                                              return .failure(.verifiedUser(.hasUnsignedDevice(devices: [alice: ["A\(attempts)"]])))
                                                                          })

        guard case .failed(.verifiedUser) = result else {
            Issue.record("expected the last refusal as the failure, got \(result)")
            return
        }
        #expect(asked == 3, "as on Android")
        #expect(attempts == 4)
    }

    /// A send refused again with another failure asks about that one: the second sheet carries the new failure.
    @Test
    func aReAskCarriesTheNewFailure() async {
        let roomProxy = JoinedRoomProxyMock(.init())
        let first = TimelineItemSendFailure.VerifiedUser.hasUnsignedDevice(devices: [alice: ["A1"]])
        let second = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: [bob])
        let attempts = Attempts([.failure(.verifiedUser(first)), .failure(.verifiedUser(second)), .success("$third")])
        var asked: [TimelineItemSendFailure.VerifiedUser] = []

        let result = await RawSendResolution.send(roomProxy: roomProxy,
                                                  present: { failure, resolver in
                                                      asked.append(failure)
                                                      Task {
                                                          _ = await resolver.resolve(failure, failure, true)
                                                          resolver.finished()
                                                      }
                                                  },
                                                  attempt: attempts.next)

        guard case .sent("$third") = result else {
            Issue.record("expected the third attempt's event, got \(result)")
            return
        }
        #expect(asked == [first, second])
        #expect(roomProxy.ignoreDeviceTrustDevicesReceivedInvocations == [[alice: ["A1"]]])
        #expect(roomProxy.withdrawVerificationUserIDsReceivedInvocations == [[bob]])
    }

    // MARK: - The sheet's presentation (1.0.4)

    /// A sheet that never appears (a presentation SwiftUI dropped) is given up at its deadline: taken down, and the
    /// refusal is the send's failure, since the person decided nothing. The send never waits for ever.
    @Test
    func aSheetThatNeverAppearsIsTakenDownAndTheSendFailed() async {
        let roomProxy = JoinedRoomProxyMock(.init())
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: [alice])
        let attempts = Attempts([.failure(.verifiedUser(refusal)), .success("$sent")])
        var takeDowns = 0

        let result = await RawSendResolution.send(roomProxy: roomProxy,
                                                  present: { _, resolver in resolver.setTakeDown { takeDowns += 1 } },
                                                  appearanceDeadline: .milliseconds(50),
                                                  attempt: attempts.next)

        guard case .failed(.verifiedUser(refusal)) = result else {
            Issue.record("expected the refusal as the failure, got \(result)")
            return
        }
        #expect(attempts.count == 1)
        #expect(takeDowns == 1)
    }

    /// A sheet that couldn't be shown at all (no host, or the room's state refused it) is a failure too, at once.
    @Test
    func aSheetThatCouldntBeShownIsTheSendsFailure() async {
        let roomProxy = JoinedRoomProxyMock(.init())
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: [alice])
        let attempts = Attempts([.failure(.verifiedUser(refusal)), .success("$sent")])

        let result = await RawSendResolution.send(roomProxy: roomProxy,
                                                  present: { _, resolver in resolver.notShown() },
                                                  attempt: attempts.next)

        guard case .failed(.verifiedUser(refusal)) = result else {
            Issue.record("expected the refusal as the failure, got \(result)")
            return
        }
        #expect(attempts.count == 1)
    }

    /// A sheet that appeared is the person's to answer: the deadline neither takes it down nor ends the question.
    @Test
    func aSheetThatAppearedIsNotTakenDownAtTheDeadline() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: [alice])
        let attempts = Attempts([.failure(.verifiedUser(refusal)), .success("$sent")])
        let presented = Presented()
        var takeDowns = 0
        let send = Task {
            await RawSendResolution.send(roomProxy: roomProxy,
                                         present: { failure, resolver in
                                             presented.record(failure, resolver)
                                             resolver.setTakeDown { takeDowns += 1 }
                                             resolver.appeared()
                                         },
                                         appearanceDeadline: .milliseconds(50),
                                         attempt: attempts.next)
        }
        try await waitUntil { presented.resolver != nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(takeDowns == 0)
        #expect(attempts.count == 1)

        let resolver = try #require(presented.resolver)
        _ = await resolver.resolve(refusal, refusal, true)
        resolver.finished()
        resolver.disappeared()
        guard case .sent("$sent") = await send.value else {
            Issue.record("expected the resend's event")
            return
        }
    }

    /// The sheet appearing after the question gave up on it changes nothing: still the failure, one take-down.
    @Test
    func appearingAfterTheGiveUpChangesNothing() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: [alice])
        let attempts = Attempts([.failure(.verifiedUser(refusal)), .success("$sent")])
        let presented = Presented()
        var takeDowns = 0

        let result = await RawSendResolution.send(roomProxy: roomProxy,
                                                  present: { failure, resolver in
                                                      presented.record(failure, resolver)
                                                      resolver.setTakeDown { takeDowns += 1 }
                                                  },
                                                  appearanceDeadline: .milliseconds(50),
                                                  attempt: attempts.next)
        let resolver = try #require(presented.resolver)
        resolver.appeared()
        _ = await resolver.resolve(refusal, refusal, true)
        resolver.finished()
        try await Task.sleep(for: .milliseconds(100))

        guard case .failed(.verifiedUser(refusal)) = result else {
            Issue.record("expected the refusal as the failure, got \(result)")
            return
        }
        #expect(attempts.count == 1)
        #expect(takeDowns == 1)
    }

    /// A sheet on screen waits for the person however long they take, and the resend goes only once its view has
    /// left the screen: the next sheet, if the resend is refused again, can't be shown while this one animates out.
    @Test
    func theResendWaitsForASheetOnScreenToLeaveIt() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: [alice])
        let attempts = Attempts([.failure(.verifiedUser(refusal)), .success("$sent")])
        let presented = Presented()
        let send = Task {
            await RawSendResolution.send(roomProxy: roomProxy,
                                         present: presented.record,
                                         appearanceDeadline: .milliseconds(50),
                                         disappearanceDeadline: .seconds(30),
                                         attempt: attempts.next)
        }
        try await waitUntil { presented.resolver != nil }
        let resolver = try #require(presented.resolver)
        resolver.appeared()

        try await Task.sleep(for: .milliseconds(200))
        #expect(attempts.count == 1, "a sheet on screen has no deadline")
        _ = await resolver.resolve(refusal, refusal, true)
        resolver.finished() // the dismissal starts
        try await Task.sleep(for: .milliseconds(200))
        #expect(attempts.count == 1, "nothing is sent while the sheet animates out")

        resolver.disappeared()
        guard case .sent("$sent") = await send.value else {
            Issue.record("expected the resend's event")
            return
        }
        #expect(attempts.count == 2)
    }

    /// A sheet whose view never reports leaving the screen holds the resend only until its own deadline.
    @Test
    func aSheetThatNeverLeavesHoldsTheResendOnlyUntilItsDeadline() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: [alice])
        let attempts = Attempts([.failure(.verifiedUser(refusal)), .success("$sent")])
        let presented = Presented()
        let send = Task {
            await RawSendResolution.send(roomProxy: roomProxy,
                                         present: presented.record,
                                         disappearanceDeadline: .milliseconds(100),
                                         attempt: attempts.next)
        }
        try await waitUntil { presented.resolver != nil }
        let resolver = try #require(presented.resolver)
        resolver.appeared()
        _ = await resolver.resolve(refusal, refusal, true)
        let finishedAt = ContinuousClock.now
        resolver.finished()

        guard case .sent("$sent") = await send.value else {
            Issue.record("expected the resend's event")
            return
        }
        #expect(attempts.count == 2)
        #expect(ContinuousClock.now - finishedAt < .seconds(2), "held for its deadline, not longer")
    }

    // MARK: - Helpers

    // MARK: - A sent message's refused edit, removal or reaction (1.0.5)
    
    @Test
    func aPendingSendIsNotRetriedWhenTheTrustChangeFails() async {
        let roomProxy = JoinedRoomProxyMock(.init())
        roomProxy.withdrawVerificationUserIDsReturnValue = .failure(.eventNotFound)
        let retries = Retries()
        let resolver = VerifiedUserSendFailureResolver.pendingSend(roomProxy: roomProxy, discardTitle: L10n.actionDiscard,
                                                                   retry: retries.retry, discard: { .success(()) })
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: [alice])

        let result = await resolver.resolve(failure, failure, true)

        #expect(throws: (any Error).self) { try result.get() }
        #expect(retries.count == 0)
    }

    @Test
    func aPendingSendIsNotRetriedWhenTheSheetIsCancelledMidway() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let retries = Retries()
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: .changedIdentity(users: [alice, bob]),
                                                                      resolver: .pendingSend(roomProxy: roomProxy, discardTitle: L10n.actionDiscard,
                                                                                             retry: retries.retry, discard: { .success(()) }),
                                                                      userIndicatorController: UserIndicatorControllerMock())

        // The first person is answered, then the sheet is sent away.
        try await answerEveryone(viewModel, count: 2, answeringLast: false)
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss }
        viewModel.context.send(viewAction: .cancel)
        try await deferred.fulfill()

        #expect(roomProxy.withdrawVerificationUserIDsCallsCount == 1)
        #expect(retries.count == 0)
    }

    @Test
    func aPendingSendIsRetriedOnceOnADoubleTap() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let retries = Retries()
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: .changedIdentity(users: [alice]),
                                                                      resolver: .pendingSend(roomProxy: roomProxy, discardTitle: L10n.actionDiscard,
                                                                                             retry: retries.retry, discard: { .success(()) }),
                                                                      userIndicatorController: UserIndicatorControllerMock())

        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss }
        viewModel.context.send(viewAction: .resolveAndResend)
        viewModel.context.send(viewAction: .resolveAndResend)
        try await deferred.fulfill()

        #expect(retries.count == 1)
    }

    @Test
    func aFailedRetryOfAPendingSendSaysSoAndKeepsTheSheet() async throws {
        let userIndicatorController = UserIndicatorControllerMock()
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: .changedIdentity(users: [alice]),
                                                                      resolver: .pendingSend(roomProxy: JoinedRoomProxyMock(.init()),
                                                                                             discardTitle: L10n.actionDiscard,
                                                                                             retry: { .failure(TimelineControllerError.generic) },
                                                                                             discard: { .success(()) }),
                                                                      userIndicatorController: userIndicatorController)

        let deferredFailure = deferFailure(viewModel.actionsPublisher, timeout: .milliseconds(500)) { $0 == .dismiss }
        viewModel.context.send(viewAction: .resend)
        try await deferredFailure.fulfill()

        #expect(userIndicatorController.submitIndicatorDelayCalled)
    }

    @Test
    func aFailedPendingSendWinsOverOneOnItsWay() {
        // A refused reaction blocks the queue; an edit made after it waits behind it.
        let refused = EventSendState.sendingFailed(error: .identityViolations(users: [bob]), isRecoverable: false)
        var item = EventTimelineItem(configuration: .init(isOwn: true,
                                                          reactions: [.init(key: "👍", senders: [.init(senderId: alice, timestamp: 0, sendState: refused)])]))
        item.editSendState = .notSentYet(progress: nil)
        let proxy = EventTimelineItemProxy(item: item, uniqueID: .init("1"))

        #expect(proxy.pendingSend?.target == .reaction(key: "👍"))
        #expect(proxy.deliveryStatus == .sendingFailed(.verifiedUser(.changedIdentity(users: [bob]))))
    }

    /// Answers each of `count` users; the last only when `answeringLast`.
    private func answerEveryone(_ viewModel: ResolveVerifiedUserSendFailureScreenViewModel, count: Int, answeringLast: Bool = true) async throws {
        for _ in 1..<count {
            let deferredFailure = deferFailure(viewModel.actionsPublisher, timeout: .seconds(1)) { $0 == .dismiss }
            viewModel.context.send(viewAction: .resolveAndResend)
            try await deferredFailure.fulfill()
        }
        guard answeringLast else { return }
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss }
        viewModel.context.send(viewAction: .resolveAndResend)
        try await deferred.fulfill()
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}

/// The sheet a raw send asked for.
@MainActor
private final class Presented {
    var failure: TimelineItemSendFailure.VerifiedUser?
    var resolver: VerifiedUserSendFailureResolver?

    func record(_ failure: TimelineItemSendFailure.VerifiedUser, _ resolver: VerifiedUserSendFailureResolver) {
        self.failure = failure
        self.resolver = resolver
    }
}

/// A raw send's attempts, answered in order; from `holdFrom` on, each waits on `hold` first.
@MainActor
private final class Attempts {
    private let results: [Result<String, RoomProxyError>]
    private(set) var count = 0
    var holdFrom = Int.max
    var hold: Hold?

    init(_ results: [Result<String, RoomProxyError>]) {
        self.results = results
    }

    func next() async -> Result<String, RoomProxyError> {
        count += 1
        let result = results[min(count, results.count) - 1]
        if count >= holdFrom, let hold {
            await hold.wait()
        }
        return result
    }
}

/// A call held until the test lets it go.
@MainActor
private final class Hold {
    private var continuations: [CheckedContinuation<Void, Never>] = []

    var isWaiting: Bool {
        !continuations.isEmpty
    }

    func wait() async {
        await withCheckedContinuation { continuations.append($0) }
    }

    func release() {
        continuations.forEach { $0.resume() }
        continuations = []
    }
}

/// Counts the retries of a pending send.
@MainActor
private final class Retries {
    private(set) var count = 0

    func retry() async -> Result<Void, Error> {
        count += 1
        return .success(())
    }
}
