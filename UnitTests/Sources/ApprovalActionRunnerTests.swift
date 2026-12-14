//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: what a lock-screen Approve / Reject leaves behind for each
// answer of the decide route — the attempt record and the local notification.
//
// AD49 (operator, 2026-11-28): a lock-screen decision that failed is never sent
// later. The attempt is recorded before the send and cleared on any final
// answer; one left behind by a killed launch only says the decision may not
// have gone, and its tap opens the card (defect 8 a). Nothing replays it (8 b,
// e, f). A 409 on one's own tap that the card shows decided by the same account
// with the same verb says nothing (8 c). An Approve recorded but not delivered
// says «Approved, but the message wasn't sent.» with no Retry (8 d, AD48).
//

import Foundation
@testable import Spiral
import Testing
import UserNotifications

@MainActor
struct ApprovalActionRunnerTests {
    private let service = AgentPlatformServiceMock()
    private let notificationCenter = UserNotificationCenterMock()
    private let defaults: UserDefaults
    private let attemptStore: ApprovalAttemptStore
    private let runner: ApprovalActionRunner

    init() throws {
        let suite = "test.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        attemptStore = ApprovalAttemptStore(userDefaults: defaults)
        runner = Self.makeRunner(service: service, attemptStore: attemptStore, notificationCenter: notificationCenter)
    }

    // MARK: - The attempt (8 a)

    /// The attempt is on disk while the send is in flight, so a launch killed
    /// mid-send leaves it for the next one to find.
    @Test
    func aLockScreenDecisionIsRecordedBeforeItIsSent() async {
        var recordedDuringSend: [String] = []
        service.decideApprovalIdDecisionClosure = { [attemptStore] _, _ in
            recordedDuringSend = attemptStore.attempts(userID: Self.userID).map(\.approvalID)
            return .success(ApprovalDecisionResult(approval: Self.card(state: .approved), delivery: .sent(eventID: "$sent")))
        }

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)

        #expect(recordedDuringSend == ["appr-1"])
    }

    /// Every answer from the platform, good or bad, is final for this tap: the
    /// attempt goes, so no later launch reports it as unanswered.
    @Test(arguments: Answer.allCases)
    func everyAnswerClearsTheAttempt(_ answer: Answer) async {
        service.decideApprovalIdDecisionReturnValue = answer.result
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .approved, decidedBy: Self.userID))

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)

        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    /// The launch that made the tap was killed (or its background time ran out)
    /// before an answer: the next launch says the decision may not have gone,
    /// and the tap opens the card. It sends nothing.
    @Test
    func anAttemptLeftByAKilledLaunchSaysTheDecisionMayNotHaveGoneAndOpensTheCard() async throws {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .pending))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!service.decideApprovalIdDecisionCalled, "AD49: no resend")
        #expect(notificationCenter.addCallsCount == 1)
        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.identifier == "agent-platform.approval-unconfirmed.appr-1")
        #expect(request.content.title == Self.strings.unconfirmedTitle)
        #expect(request.content.body == Self.strings.unconfirmedBody)
        // A tap opens the card, in the account that made the decision; no Approve / Reject on the notice.
        #expect(request.content.categoryIdentifier == NotificationConstants.Category.approvalNotice)
        #expect(request.content.agentPlatformRoute == .approvalDetail(approvalID: "appr-1"))
        #expect(request.content.agentPlatformTap?.userID == Self.userID)
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty, "said once, not at every launch")
    }

    /// A decision still in flight in this launch is not unanswered: the check
    /// must not tell the owner it may not have gone while it is going.
    @Test
    func aDecisionStillInFlightIsNotReportedAsUnanswered() async {
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .pending))
        service.decideApprovalIdDecisionClosure = { [runner] _, _ in
            await runner.reportUnansweredAttempts(userID: Self.userID)
            return .success(ApprovalDecisionResult(approval: Self.card(state: .approved), delivery: .sent(eventID: "$sent")))
        }

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)

        #expect(!notificationCenter.addCalled)
    }

    /// Attempts belong to the account that made them (multi-account): another
    /// account's launch neither reports nor clears them.
    @Test
    func anotherAccountsUnansweredAttemptIsNotReported() async {
        attemptStore.record(approvalID: "appr-bob", userID: "@bob:spiral.md")
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .pending))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: "@bob:spiral.md").map(\.approvalID) == ["appr-bob"])
    }

    /// The decision went (its answer was lost with the launch), or the owner
    /// decided on the card since: the card shows it decided by this account,
    /// so nothing is said, and the attempt is done.
    @Test
    func anUnansweredAttemptTheCardShowsDecidedByMeSaysNothing() async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .approved, decidedBy: Self.userID))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    /// The card can't be read now, so whether the decision went isn't known:
    /// nothing is said yet, and the attempt waits for the next report.
    @Test
    func anUnansweredAttemptWhoseCardCannotBeReadIsKeptForTheNextReport() async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdReturnValue = .failure(.transport(underlying: URLError(.notConnectedToInternet)))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).map(\.approvalID) == ["appr-1"])
    }

    /// The card can never be read: it is gone (its person erased, whatever was
    /// decided), or isn't this account's. Nothing surely true can be said, so
    /// the attempt ends unsaid instead of being kept for ever.
    @Test(arguments: [FinalReadFailure.gone, .forbidden, .validation])
    func anUnansweredAttemptWhoseCardCanNeverBeReadEndsUnsaid(_ failure: FinalReadFailure) async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdReturnValue = .failure(failure.error)

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    /// An attempt kept for more than a day whose card can't be read (here: no
    /// session) is dropped unsaid; a younger one is kept.
    @Test
    func anUnreadableUnansweredAttemptOlderThanADayIsDroppedUnsaid() async {
        attemptStore.record(approvalID: "appr-old", userID: Self.userID, recordedAt: .now.addingTimeInterval(-25 * 60 * 60))
        attemptStore.record(approvalID: "appr-new", userID: Self.userID, recordedAt: .now.addingTimeInterval(-60))
        let noSession = ApprovalActionRunner(serviceForAccount: { _ in nil },
                                             attemptStore: attemptStore,
                                             notificationCenter: notificationCenter,
                                             strings: Self.strings)

        await noSession.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).map(\.approvalID) == ["appr-new"])
    }

    /// The same with a session whose card read fails: older than a day, dropped;
    /// younger, kept.
    @Test
    func anOldAttemptWhoseCardReadFailsIsDroppedUnsaid() async {
        attemptStore.record(approvalID: "appr-old", userID: Self.userID, recordedAt: .now.addingTimeInterval(-25 * 60 * 60))
        attemptStore.record(approvalID: "appr-new", userID: Self.userID, recordedAt: .now.addingTimeInterval(-60))
        service.fetchApprovalIdReturnValue = .failure(.serverError(status: 503))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).map(\.approvalID) == ["appr-new"])
    }

    /// Age alone says nothing while the card can be read: a cold-outreach card
    /// lives 7 days, so one still pending after a day is said all the same.
    @Test
    func anOldAttemptWhoseCardIsStillPendingIsSaid() async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID, recordedAt: .now.addingTimeInterval(-25 * 60 * 60))
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .pending))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(notificationCenter.addReceivedRequest?.identifier == "agent-platform.approval-unconfirmed.appr-1")
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    /// Without the account's live session (not up yet) the card can't be read:
    /// the attempt is kept, nothing is said.
    @Test
    func anUnansweredAttemptWithoutItsAccountsSessionIsKept() async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        let noSession = ApprovalActionRunner(serviceForAccount: { _ in nil },
                                             attemptStore: attemptStore,
                                             notificationCenter: notificationCenter,
                                             strings: Self.strings)

        await noSession.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(!service.fetchApprovalIdCalled)
        #expect(attemptStore.attempts(userID: Self.userID).map(\.approvalID) == ["appr-1"])
    }

    /// The cold launch's restore and the foreground can report at once: the
    /// owner hears it once.
    @Test
    func twoReportsAtOnceSayItOnce() async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdClosure = { _ in
            try? await Task.sleep(for: .milliseconds(100))
            return .success(Self.card(state: .pending))
        }

        async let first: Void = runner.reportUnansweredAttempts(userID: Self.userID)
        async let second: Void = runner.reportUnansweredAttempts(userID: Self.userID)
        _ = await (first, second)

        #expect(notificationCenter.addCallsCount == 1)
    }

    /// The account signed out while its card was being read: nothing is said
    /// for an account no longer here.
    @Test
    func anAccountThatSignedOutDuringTheReportHearsNothing() async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdClosure = { [attemptStore] _ in
            attemptStore.removeAll(userID: Self.userID)
            return .success(Self.card(state: .pending))
        }

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
    }

    // MARK: - Stopped (the background time ran out)

    /// The work is stopped while it waits for the session: it must not send
    /// when the session comes up later (a suspended app wakes hours after).
    @Test
    func aDecisionStoppedBeforeItIsSentIsNeverSent() async {
        let readiness = SessionReadiness(service: service)
        let lateSession = ApprovalActionRunner(serviceForAccount: { _ in readiness.next() },
                                               attemptStore: attemptStore,
                                               notificationCenter: notificationCenter,
                                               strings: Self.strings)
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.card(state: .approved), delivery: .sent(eventID: "$sent")))

        let tap = Task {
            await lateSession.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)
        }
        tap.cancel()
        await tap.value

        #expect(!service.decideApprovalIdDecisionCalled)
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    /// Stopped during the request, which may have gone without its answer: the
    /// attempt is kept, for the next report to check on the card.
    @Test
    func aDecisionStoppedDuringTheRequestIsKeptForTheNextReport() async {
        let started = AsyncStream<Void>.makeStream()
        service.decideApprovalIdDecisionClosure = { _, _ in
            started.continuation.yield()
            try? await Task.sleep(for: .seconds(5))
            return .failure(.transport(underlying: URLError(.cancelled)))
        }

        let tap = Task {
            await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)
        }
        for await _ in started.stream {
            break
        }
        tap.cancel()
        await tap.value

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).map(\.approvalID) == ["appr-1"])
    }

    /// A request cut off when the background time ran out, in an app that
    /// lives on: the owner reopens it, and the foreground's report says it then,
    /// not only at the next cold launch.
    @Test
    func aDecisionCutOffIsReportedInTheSameLaunch() async {
        let started = AsyncStream<Void>.makeStream()
        service.decideApprovalIdDecisionClosure = { _, _ in
            started.continuation.yield()
            try? await Task.sleep(for: .seconds(5))
            return .failure(.transport(underlying: URLError(.cancelled)))
        }
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .pending))

        let tap = Task {
            await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)
        }
        for await _ in started.stream {
            break
        }
        tap.cancel()
        await tap.value
        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(notificationCenter.addReceivedInvocations.map(\.identifier) == ["agent-platform.approval-unconfirmed.appr-1"])
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    /// An answer that did arrive as the work was stopped is final: acted on,
    /// not kept as unanswered.
    @Test
    func anAnswerThatArrivesAsTheWorkStopsIsActedOn() async {
        let started = AsyncStream<Void>.makeStream()
        service.decideApprovalIdDecisionClosure = { _, _ in
            started.continuation.yield()
            try? await Task.sleep(for: .seconds(5))
            return .failure(.approvalNotFound)
        }

        let tap = Task {
            await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)
        }
        for await _ in started.stream {
            break
        }
        tap.cancel()
        await tap.value

        #expect(notificationCenter.addReceivedRequest?.identifier == "agent-platform.approval-gone.appr-1")
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    /// A 409 as the work stops, the card the same tap's own: nothing is said and the attempt is done.
    @Test
    func aConflictThatArrivesAsTheWorkStopsIsCheckedOnTheCard() async {
        let started = AsyncStream<Void>.makeStream()
        service.decideApprovalIdDecisionClosure = { _, _ in
            started.continuation.yield()
            try? await Task.sleep(for: .seconds(5))
            return .failure(.conflict(detail: "approval has already been decided"))
        }
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .approved, decidedBy: Self.userID))

        let tap = Task {
            await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)
        }
        for await _ in started.stream {
            break
        }
        tap.cancel()
        await tap.value

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    /// A 409 as the work stops, the card unread: it may be this tap's own, so
    /// nothing «closed» is said and the next report checks the card.
    @Test
    func aConflictWhoseCardIsUnreadAsTheWorkStopsIsKept() async {
        let started = AsyncStream<Void>.makeStream()
        service.decideApprovalIdDecisionClosure = { _, _ in
            started.continuation.yield()
            try? await Task.sleep(for: .seconds(5))
            return .failure(.conflict(detail: "approval has already been decided"))
        }
        service.fetchApprovalIdReturnValue = .failure(.transport(underlying: URLError(.cancelled)))

        let tap = Task {
            await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)
        }
        for await _ in started.stream {
            break
        }
        tap.cancel()
        await tap.value

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).map(\.approvalID) == ["appr-1"])
    }

    // MARK: - Never sent later (AD49: 8 b, e, f)

    /// A tap that failed is said once ("Couldn't deliver decision. Tap to open
    /// and try again.") and never sent again by the app, at any later launch or
    /// foreground: the owner may have changed their mind, decided on the card,
    /// or signed into another account meanwhile.
    @Test(arguments: [Answer.serverError, .notFound, .transport, .rateLimited])
    func aFailedDecisionIsNeverSentAgain(_ answer: Answer) async {
        service.decideApprovalIdDecisionReturnValue = answer.result
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .pending))

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)
        await runner.reportUnansweredAttempts(userID: Self.userID)
        // The next launch: a fresh runner over the same storage.
        let nextLaunch = Self.makeRunner(service: service,
                                         attemptStore: ApprovalAttemptStore(userDefaults: defaults),
                                         notificationCenter: notificationCenter)
        await nextLaunch.reportUnansweredAttempts(userID: Self.userID)

        #expect(service.decideApprovalIdDecisionCallsCount == 1)
        #expect(notificationCenter.addReceivedInvocations.map(\.identifier) == ["agent-platform.approval-failed.appr-1"])
        #expect(notificationCenter.addReceivedRequest?.content.title == Self.strings.failureTitle)
    }

    // MARK: - A 409 on one's own tap (8 c)

    /// The decide committed but its answer was lost, so the platform's 409 is
    /// this very tap: the card shows it approved by this account. Nothing to say.
    @Test
    func aConflictOnMyApproveThatTheCardShowsApprovedByMeSaysNothing() async {
        service.decideApprovalIdDecisionReturnValue = .failure(.conflict(detail: "approval has already been decided"))
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .approved, decidedBy: Self.userID))

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)

        #expect(service.fetchApprovalIdReceivedId == "appr-1")
        #expect(!notificationCenter.addCalled, "no «already answered» for one's own decision")
    }

    @Test
    func aConflictOnMyRejectThatTheCardShowsRejectedByMeSaysNothing() async {
        service.decideApprovalIdDecisionReturnValue = .failure(.conflict(detail: "approval has already been decided"))
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .rejected, decidedBy: Self.userID))

        await runner.run(approvalID: "appr-1", decision: .reject, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)

        #expect(!notificationCenter.addCalled)
    }

    /// The card ended otherwise — the other verb, expired, another account's
    /// decision, or the card can't be read: the tap decided nothing, so the
    /// owner hears it is closed.
    @Test(arguments: [ClosedOtherwise.otherVerb, .expired, .otherAccount, .unreadable])
    func aConflictThatTheCardDoesNotShowAsMyDecisionSaysTheCardIsClosed(_ closed: ClosedOtherwise) async throws {
        service.decideApprovalIdDecisionReturnValue = .failure(.conflict(detail: "approval has already been decided"))
        service.fetchApprovalIdReturnValue = closed.fetchResult

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: "thread-1")

        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.identifier == "agent-platform.approval-closed.appr-1")
        #expect(request.content.title == Self.strings.closedTitle)
        #expect(request.content.body == Self.strings.closedBody)
        #expect(request.content.categoryIdentifier.isEmpty, "no actions on a closed card")
        #expect(notificationCenter.removeDeliveredNotificationsWithIdentifiersReceivedIdentifiers == ["agent-platform.approval-failed.appr-1"])
    }

    // MARK: - Recorded but not delivered (8 d, AD48)

    /// The Approve is recorded, but its message didn't go (`send_failed`), and
    /// nothing resends it. The owner hears exactly that; the tap opens the card,
    /// and the notice offers no Retry (no Approve / Reject).
    @Test
    func anApproveRecordedButNotSentSaysSoAndOpensTheCard() async throws {
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.card(state: .approved, decidedBy: Self.userID),
                                                                                      delivery: .sendFailed(reason: "homeserver unreachable")))

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: "thread-1")

        #expect(notificationCenter.addCallsCount == 1)
        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.identifier == "agent-platform.approval-send-failed.appr-1")
        #expect(request.content.title == Self.strings.sendFailedTitle)
        #expect(request.content.threadIdentifier == "thread-1")
        #expect(request.content.categoryIdentifier == NotificationConstants.Category.approvalNotice)
        #expect(request.content.agentPlatformRoute == .approvalDetail(approvalID: "appr-1"))
        #expect(request.content.agentPlatformTap?.userID == Self.userID)
        #expect(service.decideApprovalIdDecisionCallsCount == 1, "no resend")
    }

    /// The operator's text, 2026-11-28.
    @Test
    func theNotSentNoticeReadsAsTheOperatorApproved() {
        #expect(ApprovalActionRunnerStrings.live.sendFailedTitle == "Approved, but the message wasn't sent.")
    }
    
    /// Multi-account iOS-2: the not-sent notice now comes only for an account signed out since the push came.
    @Test
    func theNotSentNoticeSaysTheAccountIsSignedOut() {
        #expect(ApprovalActionRunnerStrings.live.notSentTitle == "Your decision wasn't sent")
        #expect(ApprovalActionRunnerStrings.live.notSentSignedOutBody == "You're signed out of the account this came to. Sign in to it, then open the request.")
    }

    /// A sent Approve and a Reject (which sends nothing: `not_sent`) say nothing.
    /// Already true today; kept so the `send_failed` notice stays on its one case.
    @Test
    func aDeliveredApproveAndARejectSayNothing() async {
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.card(state: .approved), delivery: .sent(eventID: "$sent")))
        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)

        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.card(state: .rejected), delivery: .notSent))
        await runner.run(approvalID: "appr-2", decision: .reject, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)

        #expect(!notificationCenter.addCalled)
    }

    // MARK: - An unanswered decision whose message wasn't sent (L3, 1.0.4)

    /// A killed launch's Approve (or edit) went: the card shows it decided by this account. The platform says its
    /// message wasn't sent (`approval.delivery = not_sent`), so the next launch says exactly that, once, with the
    /// operator's text; the tap opens the card, and nothing resends it.
    @Test(arguments: [ApprovalState.approved, .edited(newBody: "Hi there")])
    func anUnansweredApproveDecidedByMeWhoseMessageWasNotSentSaysSoOnce(state: ApprovalState) async throws {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdReturnValue = .success(Self.card(state: state, decidedBy: Self.userID, delivery: .notSent))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(notificationCenter.addCallsCount == 1)
        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.identifier == "agent-platform.approval-send-failed.appr-1")
        #expect(request.content.title == Self.strings.sendFailedTitle)
        #expect(request.content.categoryIdentifier == NotificationConstants.Category.approvalNotice)
        #expect(request.content.agentPlatformRoute == .approvalDetail(approvalID: "appr-1"))
        #expect(request.content.agentPlatformTap?.userID == Self.userID)
        #expect(!service.decideApprovalIdDecisionCalled, "AD49: no resend")
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)

        await runner.reportUnansweredAttempts(userID: Self.userID)
        #expect(notificationCenter.addCallsCount == 1, "Said once, not at every launch")
    }

    /// Decided by this account, and its message went, or the platform says nothing of it (left out, or a value newer
    /// than this build): nothing is said, and the attempt is done.
    @Test(arguments: [ApprovalMessageDelivery.sent, .unknown("delivered_by_owl"), nil])
    func anUnansweredApproveDecidedByMeWhoseMessageWentSaysNothing(delivery: ApprovalMessageDelivery?) async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .approved, decidedBy: Self.userID, delivery: delivery))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    /// Decided by this account while its message is still `sending` (a lock-screen Approve cut off while the send
    /// hangs): nothing is said yet, and the attempt is kept for a later report to say what came of it.
    @Test(arguments: [ApprovalState.approved, .edited(newBody: "Hi there")])
    func anUnansweredApproveWhoseMessageIsStillSendingIsKept(state: ApprovalState) async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdReturnValue = .success(Self.card(state: state, decidedBy: Self.userID, delivery: .sending))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).map(\.approvalID) == ["appr-1"], "Kept for the next report")
        #expect(!service.decideApprovalIdDecisionCalled, "AD49: no resend")
    }

    /// Still `sending` at one report, `not_sent` at the next: the next says it wasn't sent, once.
    @Test
    func anUnansweredApproveSendingThenNotSentSaysSoOnce() async throws {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID)
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .approved, decidedBy: Self.userID, delivery: .sending))
        await runner.reportUnansweredAttempts(userID: Self.userID)
        #expect(!notificationCenter.addCalled)

        service.fetchApprovalIdReturnValue = .success(Self.card(state: .approved, decidedBy: Self.userID, delivery: .notSent))
        await runner.reportUnansweredAttempts(userID: Self.userID)
        #expect(notificationCenter.addCallsCount == 1)
        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.identifier == "agent-platform.approval-send-failed.appr-1")
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)

        await runner.reportUnansweredAttempts(userID: Self.userID)
        #expect(notificationCenter.addCallsCount == 1, "Said once")
        #expect(!service.decideApprovalIdDecisionCalled, "AD49: no resend")
    }

    /// A message the platform calls `sending` for longer than an attempt lives isn't waited for forever: the attempt
    /// is dropped unsaid, as one whose card can't be read.
    @Test
    func anUnansweredApproveStillSendingAfterADayIsDropped() async {
        attemptStore.record(approvalID: "appr-1", userID: Self.userID, recordedAt: .now.addingTimeInterval(-25 * 60 * 60))
        service.fetchApprovalIdReturnValue = .success(Self.card(state: .approved, decidedBy: Self.userID, delivery: .sending))

        await runner.reportUnansweredAttempts(userID: Self.userID)

        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.userID).isEmpty)
    }

    // MARK: - The push's account

    /// The decide carries the token of the push's account. One that signed out
    /// since the push came sends nothing with another account's: the owner hears
    /// it wasn't sent, at once. The tap carries that account, so the root never
    /// opens the card in another one.
    @Test
    func aDecisionForAnAccountNoLongerSignedInIsNotSent() async throws {
        let started = ContinuousClock.now
        await runner.run(approvalID: "appr-1", decision: .approve, userID: "@bob:spiral.md", userInfo: Self.userInfo, threadIdentifier: "thread-1")

        #expect(!service.decideApprovalIdDecisionCalled)
        #expect(notificationCenter.addCallsCount == 1)
        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.identifier == "agent-platform.approval-not-sent.appr-1")
        #expect(request.content.title == Self.strings.notSentTitle)
        #expect(request.content.body == Self.strings.notSentSignedOutBody)
        #expect(request.content.categoryIdentifier == NotificationConstants.Category.approvalNotice)
        #expect(request.content.agentPlatformRoute == .approvalDetail(approvalID: "appr-1"))
        #expect(request.content.agentPlatformTap?.userID == "@bob:spiral.md")
        #expect(attemptStore.attempts(userID: "@bob:spiral.md").isEmpty)
        #expect(ContinuousClock.now - started < .seconds(ApprovalActionRunner.sessionWaitBudget), "no wait for a session that can't come")
    }
    
    /// Signed out while the decision waited for its session: still nothing is
    /// sent with another account's token, and the owner hears it wasn't sent.
    @Test
    func aDecisionWhoseAccountSignsOutWhileItWaitsIsNotSent() async throws {
        var signedIn = true
        let aliceIsShown = AgentPlatformServiceMock()
        let runner = ApprovalActionRunner(serviceForAccount: { $0 == Self.userID ? aliceIsShown : nil },
                                          isSignedIn: { _ in
                                              defer { signedIn = false }
                                              return signedIn
                                          },
                                          attemptStore: attemptStore,
                                          notificationCenter: notificationCenter,
                                          strings: Self.strings)

        await runner.run(approvalID: "appr-1", decision: .approve, userID: "@bob:spiral.md", userInfo: Self.userInfo, threadIdentifier: nil)

        #expect(!aliceIsShown.decideApprovalIdDecisionCalled)
        #expect(!service.decideApprovalIdDecisionCalled)
        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.identifier == "agent-platform.approval-not-sent.appr-1")
        #expect(request.content.body == Self.strings.notSentSignedOutBody)
        #expect(attemptStore.attempts(userID: "@bob:spiral.md").isEmpty)
    }

    /// The NSE stamps every push it shows with its account. Should a tap without
    /// one come anyway, nothing is sent on a guess, and the notice opens no card,
    /// whose account isn't known.
    @Test
    func aDecisionFromAPushThatNamesNoAccountIsNotSentAndOpensNoCard() async throws {
        await runner.run(approvalID: "appr-1", decision: .approve, userID: nil, userInfo: Self.userInfo, threadIdentifier: nil)

        #expect(!service.decideApprovalIdDecisionCalled)
        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.identifier == "agent-platform.approval-not-sent.appr-1")
        #expect(request.content.title == Self.strings.notSentTitle)
        #expect(request.content.body == Self.strings.notSentNoAccountBody)
        #expect(request.content.agentPlatformTap == nil)
        #expect(request.content.categoryIdentifier.isEmpty)
    }

    // MARK: - Final refusals (behaviour kept)

    /// An approve of a cold-outreach card to someone the owner blocked is
    /// refused and the card closed: the owner hears it was not sent.
    @Test
    func aRefusedApproveSaysNotSent() async {
        service.decideApprovalIdDecisionReturnValue = .failure(.targetBlocked)

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: "thread-1")

        #expect(notificationCenter.addCallsCount == 1)
        let request = notificationCenter.addReceivedRequest
        #expect(request?.identifier == "agent-platform.approval-refused.appr-1")
        #expect(request?.content.title == Self.strings.targetBlockedTitle)
        #expect(request?.content.body == Self.strings.targetBlockedBody)
        #expect(request?.content.threadIdentifier == "thread-1")
        // No Approve / Reject on it and no route to the closed card.
        #expect(request?.content.categoryIdentifier.isEmpty == true)
        #expect(request?.content.userInfo.isEmpty == true)
        // An earlier "couldn't deliver" for this card offers a retry that cannot succeed.
        #expect(notificationCenter.removeDeliveredNotificationsWithIdentifiersReceivedIdentifiers == ["agent-platform.approval-failed.appr-1"])
    }

    /// A paused agent's card: nothing was decided. The owner hears so.
    @Test
    func anApproveWhilePausedSaysSo() async {
        service.decideApprovalIdDecisionReturnValue = .failure(.agentPaused)

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: "thread-1")

        let request = notificationCenter.addReceivedRequest
        #expect(request?.identifier == "agent-platform.approval-paused.appr-1")
        #expect(request?.content.title == Self.strings.agentPausedTitle)
        #expect(request?.content.body == Self.strings.agentPausedBody)
        #expect(request?.content.categoryIdentifier.isEmpty == true)
    }

    /// The platform answers 404 `/errors/approval-not-found` when the card is
    /// gone: its person was erased, so it was deleted and nothing was sent.
    @Test
    func aDecideOfACardThatIsGoneSaysSo() async {
        service.decideApprovalIdDecisionReturnValue = .failure(.approvalNotFound)

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: "thread-1")

        let request = notificationCenter.addReceivedRequest
        #expect(request?.identifier == "agent-platform.approval-gone.appr-1")
        #expect(request?.content.title == Self.strings.notFoundTitle)
        #expect(request?.content.body == Self.strings.notFoundBody)
        #expect(request?.content.categoryIdentifier.isEmpty == true, "no actions and no route to a card that is gone")
        #expect(notificationCenter.removeDeliveredNotificationsWithIdentifiersReceivedIdentifiers == ["agent-platform.approval-failed.appr-1"])
    }

    /// Any other failure says it couldn't deliver, keeping Approve / Reject for
    /// the owner's own new tap (the owner trying again, not a replay).
    @Test
    func aFailedApproveSaysItCouldNotDeliver() async {
        service.decideApprovalIdDecisionReturnValue = .failure(.serverError(status: 500))

        await runner.run(approvalID: "appr-1", decision: .approve, userID: Self.userID, userInfo: Self.userInfo, threadIdentifier: nil)

        #expect(notificationCenter.addReceivedRequest?.identifier == "agent-platform.approval-failed.appr-1")
        #expect(notificationCenter.addReceivedRequest?.content.categoryIdentifier == NotificationConstants.Category.approval)
    }

    // MARK: - Fixtures

    nonisolated static let userID = "@alice:spiral.md"

    static let strings = ApprovalActionRunnerStrings(failureTitle: "Couldn't deliver",
                                                     failureBody: "Try again",
                                                     authRequiredTitle: "Sign in",
                                                     authRequiredBody: "Open the app",
                                                     targetBlockedTitle: "Not sent",
                                                     targetBlockedBody: "You blocked them",
                                                     notFoundTitle: "Gone",
                                                     notFoundBody: "Nothing was sent",
                                                     agentPausedTitle: "Paused",
                                                     agentPausedBody: "Resume it",
                                                     closedTitle: "Already closed",
                                                     closedBody: "Expired or answered",
                                                     unconfirmedTitle: "May not have gone",
                                                     unconfirmedBody: "Open to check",
                                                     sendFailedTitle: "Approved, not sent",
                                                     notSentTitle: "Not sent",
                                                     notSentSignedOutBody: "Signed out of it",
                                                     notSentNoAccountBody: "Open in Spiral")

    static let userInfo: [AnyHashable: Any] = [NotificationConstants.UserInfoKey.agentApprovalIdentifier: "appr-1",
                                               NotificationConstants.UserInfoKey.receiverIdentifier: userID]

    private static func makeRunner(service: AgentPlatformServiceMock,
                                   attemptStore: ApprovalAttemptStore,
                                   notificationCenter: UserNotificationCenterMock) -> ApprovalActionRunner {
        // Only Alice is signed in on this phone.
        ApprovalActionRunner(serviceForAccount: { $0 == Self.userID ? service : nil },
                             isSignedIn: { $0 == Self.userID },
                             attemptStore: attemptStore,
                             notificationCenter: notificationCenter,
                             strings: strings)
    }

    /// - Parameter delivery: what the platform says of the card's message (`approval.delivery`); left out unless given.
    nonisolated static func card(state: ApprovalState, decidedBy: String? = nil, delivery: ApprovalMessageDelivery? = nil) -> ApprovalDetail {
        var card = ApprovalDetail(id: "appr-1",
                                  agentID: "agent-1",
                                  ownerUserID: userID,
                                  draftBody: "Hi",
                                  targetRoomID: "!room:spiral.md",
                                  state: state,
                                  context: .generic(senderMXID: nil),
                                  createdAt: .now,
                                  updatedAt: .now,
                                  expiresAt: nil,
                                  decidedAt: state == .pending ? nil : .now,
                                  decidedBy: decidedBy,
                                  escalationReason: nil)
        card.messageDelivery = delivery
        return card
    }

    /// A session that comes up on the third look, as on a cold launch.
    final class SessionReadiness: @unchecked Sendable {
        private let service: AgentPlatformServiceMock
        private var looks = 0

        init(service: AgentPlatformServiceMock) {
            self.service = service
        }

        func next() -> AgentPlatformServiceProtocol? {
            looks += 1
            return looks >= 3 ? service : nil
        }
    }

    /// The card reads that end an unanswered attempt.
    nonisolated enum FinalReadFailure {
        case gone, forbidden, validation

        var error: AgentPlatformError {
            switch self {
            case .gone: .approvalNotFound
            case .forbidden: .forbidden
            case .validation: .validation(detail: "bad id")
            }
        }
    }

    /// Every answer the decide route can give a lock-screen Approve.
    nonisolated enum Answer: CaseIterable {
        case sent, sendFailed, deferred, conflict, targetBlocked, approvalNotFound, agentPaused
        case unauthorized, forbidden, notFound, rateLimited, serverError, transport

        var result: Result<ApprovalDecisionResult, AgentPlatformError> {
            let approved = ApprovalActionRunnerTests.card(state: .approved, decidedBy: ApprovalActionRunnerTests.userID)
            return switch self {
            case .sent: .success(ApprovalDecisionResult(approval: approved, delivery: .sent(eventID: "$sent")))
            case .sendFailed: .success(ApprovalDecisionResult(approval: approved, delivery: .sendFailed(reason: "boom")))
            case .deferred: .success(ApprovalDecisionResult(approval: approved, delivery: .deferred(deferredKind: "cold_outreach")))
            case .conflict: .failure(.conflict(detail: "approval has already been decided"))
            case .targetBlocked: .failure(.targetBlocked)
            case .approvalNotFound: .failure(.approvalNotFound)
            case .agentPaused: .failure(.agentPaused)
            case .unauthorized: .failure(.unauthorized)
            case .forbidden: .failure(.forbidden)
            case .notFound: .failure(.notFound)
            case .rateLimited: .failure(.rateLimited)
            case .serverError: .failure(.serverError(status: 500))
            case .transport: .failure(.transport(underlying: URLError(.notConnectedToInternet)))
            }
        }
    }

    /// How a card can be closed other than by this account's same decision.
    nonisolated enum ClosedOtherwise {
        case otherVerb, expired, otherAccount, unreadable

        var fetchResult: Result<ApprovalDetail, AgentPlatformError> {
            switch self {
            case .otherVerb: .success(ApprovalActionRunnerTests.card(state: .rejected, decidedBy: ApprovalActionRunnerTests.userID))
            case .expired: .success(ApprovalActionRunnerTests.card(state: .expired))
            case .otherAccount: .success(ApprovalActionRunnerTests.card(state: .approved, decidedBy: "@bob:spiral.md"))
            case .unreadable: .failure(.serverError(status: 503))
            }
        }
    }
}
