//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4, multi-account iOS-2, row 6 of DESIGNS/multi-account-ios.md): a lock-screen Approve or Reject
// goes to the push's account. The runner resolves that account's session (`UserSessionManager.session(for:)`), not
// the active one, so the decide carries the receiver's token, and an unanswered attempt is checked on the card with
// its own account's service (AD49: checked, never sent again). With the receiver known, an approval offers Approve and
// Reject whatever the number of accounts signed in.

import Foundation
@testable import Spiral
import Testing
import UserNotifications

@MainActor
struct MultiAccountApprovalActionTests {
    private nonisolated static let alice = "@alice:spiral.md"
    private nonisolated static let bob = "@bob:spiral.md"

    private let aliceService = AgentPlatformServiceMock()
    private let bobService = AgentPlatformServiceMock()
    private let notificationCenter = UserNotificationCenterMock()
    private let attemptStore: ApprovalAttemptStore
    private let runner: ApprovalActionRunner

    init() throws {
        let suite = "test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        attemptStore = ApprovalAttemptStore(userDefaults: defaults)
        // Alice is the account shown; both are signed in.
        let services: [String: AgentPlatformServiceProtocol] = [Self.alice: aliceService, Self.bob: bobService]
        runner = ApprovalActionRunner(serviceForAccount: { services[$0] },
                                      attemptStore: attemptStore,
                                      notificationCenter: notificationCenter,
                                      strings: ApprovalActionRunnerTests.strings)
    }

    // MARK: - The decide

    @Test("Approve or Reject on the account not shown is sent with that account's service and token",
          arguments: [ApprovalDecision.approve, .reject])
    func aDecisionForTheAccountNotShownGoesToThatAccount(_ decision: ApprovalDecision) async {
        let decided = Self.card(state: decision == .approve ? .approved : .rejected, owner: Self.bob)
        bobService.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: decided, delivery: .sent(eventID: "$sent")))

        await runner.run(approvalID: "appr-bob", decision: decision, userID: Self.bob, userInfo: Self.userInfo(for: Self.bob), threadIdentifier: nil)

        #expect(bobService.decideApprovalIdDecisionCallsCount == 1)
        #expect(bobService.decideApprovalIdDecisionReceivedArguments?.id == "appr-bob")
        #expect(bobService.decideApprovalIdDecisionReceivedArguments?.decision == decision)
        #expect(!aliceService.decideApprovalIdDecisionCalled, "never with the shown account's token")
        // Plainly delivered: nothing is said, and nothing is left to report.
        #expect(!notificationCenter.addCalled)
        #expect(attemptStore.attempts(userID: Self.bob).isEmpty)
    }

    // MARK: - An unanswered attempt (AD49: checked, never sent again)

    @Test("An unanswered decision of the account not shown is checked on the card with that account's service")
    func anUnansweredAttemptOfTheAccountNotShownIsCheckedWithItsService() async throws {
        attemptStore.record(approvalID: "appr-bob", userID: Self.bob)
        bobService.fetchApprovalIdReturnValue = .success(Self.card(state: .pending, owner: Self.bob))

        await runner.reportUnansweredAttempts(userID: Self.bob)

        #expect(bobService.fetchApprovalIdReceivedInvocations == ["appr-bob"])
        #expect(!aliceService.fetchApprovalIdCalled)
        #expect(!bobService.decideApprovalIdDecisionCalled && !aliceService.decideApprovalIdDecisionCalled, "AD49: no resend")
        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.identifier == "agent-platform.approval-unconfirmed.appr-bob")
        #expect(request.content.agentPlatformTap?.userID == Self.bob, "its tap opens the card in Bob's account")
        #expect(attemptStore.attempts(userID: Self.bob).isEmpty)
    }

    // MARK: - The lock-screen actions

    @Test("An approval push offers Approve and Reject with two accounts signed in, stamped with its account")
    func anApprovalPushWithTwoAccountsOffersTheActions() throws {
        let base = UNMutableNotificationContent()
        base.userInfo = ["spiral": ["version": 1, "kind": "approval", "id": "appr-bob"], "aps": ["mutable-content": 1]]
        let subject = try #require(SpiralPushContentBuilder.extractSubject(from: base.userInfo))

        // The builder isn't told how many accounts are signed in: the category can't depend on it.
        let content = try #require(SpiralPushContentBuilder.build(subject: subject,
                                                                  baseContent: base,
                                                                  receiverID: Self.bob))

        #expect(content.categoryIdentifier == NotificationConstants.Category.approval)
        #expect(content.receiverID == Self.bob)
        #expect(content.agentPlatformTap?.userID == Self.bob)
    }

    // MARK: - Fixtures

    private static func userInfo(for userID: String) -> [AnyHashable: Any] {
        [NotificationConstants.UserInfoKey.agentApprovalIdentifier: "appr-bob",
         NotificationConstants.UserInfoKey.receiverIdentifier: userID]
    }

    private nonisolated static func card(state: ApprovalState, owner: String) -> ApprovalDetail {
        ApprovalDetail(id: "appr-bob",
                       agentID: "agent-bob",
                       ownerUserID: owner,
                       draftBody: "Hi",
                       targetRoomID: "!room:spiral.md",
                       state: state,
                       context: .generic(senderMXID: nil),
                       createdAt: .now,
                       updatedAt: .now,
                       expiresAt: nil,
                       decidedAt: state == .pending ? nil : .now,
                       decidedBy: state == .pending ? nil : owner,
                       escalationReason: nil)
    }
}
