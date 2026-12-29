//
// Copyright 2025 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Combine
@testable import Spiral
import Testing

// TODO: Rebuild as a UI test, unit tests can't interact with the presented screens.
@MainActor
struct OnboardingFlowCoordinatorTests {
    private let sessionSecurityStateSubject = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .unknown, recoveryState: .unknown))
    private let userSessionManager = UserSessionManagerMock(.init()) // AGENT-PLATFORM (1.0.5)
    private let navigationStackCoordinator = NavigationStackCoordinator()
    private let onboardingFlowCoordinator: OnboardingFlowCoordinator
    
    init() {
        let userSession = UserSessionMock(.init())
        userSession.sessionSecurityStatePublisher = sessionSecurityStateSubject.asCurrentValuePublisher()
        userSessionManager.userIDs = [userSession.clientProxy.userID]
        
        let flowParameters = CommonFlowParameters(userSession: userSession,
                                                  availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  callKitService: CallKitServiceMock(.init()), // AGENT-PLATFORM (Brief 0067)
                                                  timelineControllerFactory: TimelineControllerFactoryMock(.init()),
                                                  emojiProvider: EmojiProvider(userSettings: userSession.userSettings),
                                                  linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                                  appMediator: AppMediatorMock(.init()),
                                                  analytics: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: UserIndicatorControllerMock(),
                                                  stateMachineFactory: PublishedStateMachineFactory(),
                                                  signOutDeletedAccount: { _ in }, // AGENT-PLATFORM (1.0.4 R1)
                                                  hasSeveralAccounts: { [userSessionManager] in userSessionManager.userIDs.count > 1 })
        
        onboardingFlowCoordinator = OnboardingFlowCoordinator(isNewLogin: true,
                                                              appLockService: AppLockServiceMock(),
                                                              navigationStackCoordinator: navigationStackCoordinator,
                                                              flowParameters: flowParameters)
    }
    
    // AGENT-PLATFORM (1.0.3, operator 2026-11-21): Spiral waits on a neutral screen while the verification state is
    // unknown, where upstream opens identity confirmation at once, and its flow can't finish before it knows whether
    // to ask for AI consent (no agents store here: nothing to ask). See `SpiralAIConsentTests` for the wait itself.
    @Test
    func newAccountBecomingVerifiedSkipsIdentityConfirmation() async throws {
        await onboardingFlowCoordinator.refreshAIConsent()
        onboardingFlowCoordinator.start()
        #expect(navigationStackCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        sessionSecurityStateSubject.send(.init(verificationState: .verified, recoveryState: .unknown))
        try await deferred.fulfill()
        
        #expect(navigationStackCoordinator.stackCoordinators.last is NotificationPermissionsScreenCoordinator)
        #expect(!(navigationStackCoordinator.rootCoordinator is IdentityConfirmationScreenCoordinator))
    }
    
    // AGENT-PLATFORM (1.0.5): the other account is stored, with no session of its own yet.
    @Test("Signing out of identity confirmation names the account when the phone has another", arguments: [false, true])
    func signingOutNamesTheAccount(hasAnotherAccount: Bool) async throws {
        onboardingFlowCoordinator.verificationStateWaitTimeout = 0
        onboardingFlowCoordinator.start()
        for _ in 0..<200 where !(navigationStackCoordinator.rootCoordinator is IdentityConfirmationScreenCoordinator) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let screen = try #require(navigationStackCoordinator.rootCoordinator as? IdentityConfirmationScreenCoordinator)
        if hasAnotherAccount {
            userSessionManager.userIDs.append("@other:spiral.md")
        }
        
        screen.contextForTesting.send(viewAction: .logout)
        let message = try #require(screen.contextForTesting.alertInfo?.message)
        #expect(message.contains(RoomMemberProxyMock.mockMe.userID) == hasAnotherAccount)
        #expect(message.hasSuffix(UntranslatedL10n.screenIdentityConfirmationSignOutContentSpiral))
    }
}
