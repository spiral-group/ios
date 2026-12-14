//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDKMocks // AGENT-PLATFORM (1.0.4, lane U)
@testable import Spiral
import SwiftUI
import Synchronization
import Testing

@MainActor
struct RootFlowCoordinatorTests {
    private let navigationRootCoordinator = NavigationRootCoordinator()
    private let userSessionManager: UserSessionManagerMock
    private let userSessionManagerCallbacks = PassthroughSubject<UserSessionManagerCallback, Never>()
    private let targetContext = Target.Context.mock
    private let userIndicatorController = UserIndicatorControllerMock()
    private let clientProxy: ClientProxyMock
    private let userSession: UserSessionMock
    private let callKitService = CallKitServiceMock(.init()) // AGENT-PLATFORM (Brief 0067)
    private let roomID = "1"
    private let appMediator: AppMediatorMock // AGENT-PLATFORM (1.0.4, lane U)
    private let inviteRoomID = "someAwesomeRoomId1"
    
    private let rootFlowCoordinator: RootFlowCoordinator
    
    init() {
        clientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org",
                                            deviceID: "alice-device-id",
                                            roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded([RoomSummary].mockRooms + .mockInvites)))))
        clientProxy.roomPreviewForIdentifierViaReturnValue = .success(RoomPreviewProxyMock.invited())
        
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        self.userSession = userSession
        userSessionManager = UserSessionManagerMock(.init(sessions: [userSession],
                                                          callbacksPublisher: userSessionManagerCallbacks.eraseToAnyPublisher()))
        userSessionManager.sessionForClosure = { userID in userID == "@alice:matrix.org" ? userSession : nil }
        
        let appMediator = AppMediatorMock(.init())
        (appMediator.windowManager as? WindowManagerMock)?.mainWindow = UIWindow()
        self.appMediator = appMediator
        
        rootFlowCoordinator = RootFlowCoordinator(navigationRootCoordinator: navigationRootCoordinator,
                                                  userSessionManager: userSessionManager,
                                                  callKitService: callKitService, // AGENT-PLATFORM (Brief 0067)
                                                  appLockService: AppLockServiceMock(),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  appMediator: appMediator,
                                                  appSettings: .volatile(),
                                                  appHooks: AppHooks(),
                                                  analyticsService: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  targetContext: targetContext)
    }
    
    // MARK: Pending routes
    
    @Test("A route received before the user session flow starts is opened once it does")
    func pendingRoute() async throws {
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferred = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await deferred.fulfill()
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator is RoomScreenCoordinator)
    }
    
    @Test("A pending invite only waits for its room to sync once the user session flow starts")
    func pendingInvite() {
        rootFlowCoordinator.handleAppRoute(.room(roomID: inviteRoomID, via: []), userID: "@alice:matrix.org", awaitsRoom: true, animated: false)
        #expect(clientProxy.roomsToAwait.isEmpty)
        
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        #expect(clientProxy.roomsToAwait == [inviteRoomID])
    }
    
    // MARK: Routes while a flow is shown
    
    // AGENT-PLATFORM (decision 111): signed out, Spiral stores a link and replays it once a session starts, where
    // upstream drops it. Here the session starts with the room list route, so the stored room opens.
    @Test("A route that needs a session is kept while signing in and opens once a session starts")
    func routeDuringAuthentication() async throws {
        #expect(navigationRootCoordinator.rootCoordinator == nil)
        #expect(targetContext.statePublisher.value.authenticationHomeserver == nil)
        
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        #expect(targetContext.statePublisher.value.authenticationHomeserver == .undiscovered)
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), animated: false)
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferred = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await deferred.fulfill()
    }
    
    // MARK: Session restoration
    
    @Test("Restoring the active account's session shows its flow")
    func activeSessionRestoration() {
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        
        #expect(navigationRootCoordinator.rootCoordinator is NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
    }
    
    @Test("Restoring an account that isn't active shows nothing")
    func inactiveSessionRestoration() {
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@bob:matrix.org"))
        
        #expect(navigationRootCoordinator.rootCoordinator == nil)
    }
    
    @Test("A failed restore at launch shows a toast and waits for the other accounts to restore")
    func failedRestoration() {
        // Given an account that's still restoring.
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = ["@bob:matrix.org"]
        
        // When another account fails to restore.
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: .failedRestoringSession))
        
        // Then the failure is shown without leaving the launch screen.
        #expect(userIndicatorController.submitIndicatorDelayReceivedArguments?.indicator.title == "Failed logging in")
        #expect(navigationRootCoordinator.rootCoordinator == nil)
    }
    
    @Test("Authentication is shown once every account has failed to restore at launch")
    func lastFailedRestoration() {
        // Given no accounts left to restore.
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = []
        
        // When the last account fails to restore.
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: .failedRestoringSession))
        
        // Then authentication is shown along with the failure.
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        #expect(userIndicatorController.submitIndicatorDelayReceivedArguments?.indicator.title == "Failed logging in")
    }
    
    // MARK: Account removal
    
    @Test("Removing the shown account switches to the next account's flow")
    func shownAccountRemoval() async throws {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let aliceRootCoordinator = navigationRootCoordinator.rootCoordinator
        
        let bob = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@bob:matrix.org"))))
        userSessionManager.activeSession = bob
        userSessionManager.sessionsPublisher = .init([bob])
        let deferred = deferFulfillment(rootFlowCoordinator.actionsPublisher) { action in
            guard case .closeSecondaryWindows = action else { return false }
            return true
        }
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        try await deferred.fulfill()
        
        #expect(navigationRootCoordinator.rootCoordinator is NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        #expect(navigationRootCoordinator.rootCoordinator !== aliceRootCoordinator)
    }
    
    @Test("Removing the shown account waits while another account is still restoring")
    func shownAccountRemovalWhileRestoring() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let aliceRootCoordinator = navigationRootCoordinator.rootCoordinator
        
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = ["@bob:matrix.org"]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: .remoteLogout))
        
        #expect(navigationRootCoordinator.rootCoordinator === aliceRootCoordinator)
    }
    
    @Test("Removing an account that isn't shown leaves the root untouched")
    func backgroundAccountRemoval() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let rootCoordinator = navigationRootCoordinator.rootCoordinator
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: .remoteLogout))
        
        #expect(navigationRootCoordinator.rootCoordinator === rootCoordinator)
    }
    
    // MARK: Authentication
    
    @Test("Starting authentication from a user session flow closes its secondary windows")
    func authenticationFromUserSession() async throws {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        
        let deferred = deferFulfillment(rootFlowCoordinator.actionsPublisher) { action in
            guard case .closeSecondaryWindows = action else { return false }
            return true
        }
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        try await deferred.fulfill()
        
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
    }
    
    // MARK: Account selection
    
    @Test("Selecting an account during authentication leaves it in place")
    func accountSelectionDuringAuthentication() {
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        let authenticationRootCoordinator = navigationRootCoordinator.rootCoordinator
        #expect(authenticationRootCoordinator is NavigationStackCoordinator)
        
        userSessionManagerCallbacks.send(.didSelectAccount(userID: "@alice:matrix.org"))
        
        #expect(navigationRootCoordinator.rootCoordinator === authenticationRootCoordinator)
    }
    
    // AGENT-PLATFORM (Brief 0067): no Calls tests, calls are CallKit + native MatrixRTC in the user session flow,
    // not upstream's ElementCallManager call screens over the root.
    
    // MARK: Spiral's routes and calls (1.0.3)
    
    @Test("A call received before the user session flow starts is placed once it does")
    func pendingCall() async throws {
        let callRoomID = "!not-joined:matrix.org"
        let tearDowns = PassthroughSubject<String?, Never>()
        callKitService.tearDownCallSessionForRoomIDClosure = { tearDowns.send($0) }
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .call(roomID: callRoomID, isVoiceCall: true))
        
        // The room isn't joined, so placing the call ends by tearing its CallKit session down: proof it was replayed.
        let deferred = deferFulfillment(tearDowns) { $0 == callRoomID }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await deferred.fulfill()
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    @Test("An invitation received at launch goes to the authentication flow")
    func pendingInviteLinkGoesToAuthentication() throws {
        let link = try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))
        rootFlowCoordinator.handleAppRoute(.inviteLink(link), userID: nil, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .inviteLink(link))
        
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    // AGENT-PLATFORM (decision 111): upstream drops a session route when authentication starts.
    @Test("A link that launches the app signed out is kept through authentication and opens once signed in")
    func coldLaunchRouteThroughAuthentication() async throws {
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: nil, awaitsRoom: false, animated: false)
        
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .room(roomID: roomID, via: []))
        
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferred = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await deferred.fulfill()
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator is RoomScreenCoordinator)
    }
    
    // AGENT-PLATFORM (decision 111): upstream drops a route that arrives while logging out.
    @Test("A route received while the shown account logs out is kept and opens once signed in again")
    func routeDuringLogout() async throws {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: nil, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .room(roomID: roomID, via: []))
        
        // Logged out with no other account, authentication keeps it…
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = []
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: .remoteLogout))
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .room(roomID: roomID, via: []))
        
        // …until a session starts again.
        userSessionManager.activeSession = userSession
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferred = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await deferred.fulfill()
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator is RoomScreenCoordinator)
    }
    
    // MARK: Routes while clearing the cache and calls while signed out (1.0.3)
    
    @Test("A route received while clearing the cache opens in the restarted flow")
    func routeDuringClearingCache() async throws {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        rootFlowCoordinator.handleUserSessionFlowAction(.clearCache)
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: nil, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .room(roomID: roomID, via: []))
        
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferred = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await deferred.fulfill()
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator is RoomScreenCoordinator)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    @Test("A call received while clearing the cache is placed once the same session is back")
    func callDuringClearingCache() async throws {
        let callRoomID = "!not-joined:matrix.org"
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        rootFlowCoordinator.handleUserSessionFlowAction(.clearCache)
        let tearDowns = PassthroughSubject<String?, Never>()
        callKitService.tearDownCallSessionForRoomIDClosure = { tearDowns.send($0) }
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .call(roomID: callRoomID, isVoiceCall: true))
        
        // The room isn't joined, so placing the call ends by tearing its CallKit session down: proof it was replayed.
        let deferred = deferFulfillment(tearDowns) { $0 == callRoomID }
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (review follow-up M1): a stored call would ring the other person at a sign-in maybe much later.
    @Test("A call received while logging out isn't placed after the next sign-in")
    func callDuringLogout() async throws {
        let callRoomID = "!not-joined:matrix.org"
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        // A ring answered meanwhile isn't left live in CallKit with no screen, and its caller stops ringing.
        #expect(callKitService.tearDownCallSessionForRoomIDReceivedInvocations == [nil])
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == [callRoomID])
        
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = []
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: .remoteLogout))
        try await expectNoCallPlaced(in: callRoomID)
    }
    
    @Test("A call received during authentication isn't placed after the sign-in")
    func callDuringAuthentication() async throws {
        let callRoomID = "!not-joined:matrix.org"
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        // The answered call ends as a decline, so the caller stops ringing (1.0.4).
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == [callRoomID])
        #expect(!callKitService.tearDownCallSessionForRoomIDCalled)
        
        try await expectNoCallPlaced(in: callRoomID)
    }
    
    @Test("A call received at launch is dropped as a decline when authentication starts")
    func pendingCallDroppedByAuthentication() async throws {
        let callRoomID = "!not-joined:matrix.org"
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute != nil)
        
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        // A VoIP launch whose session didn't restore: the answered call ends as a decline instead of staying live
        // with no screen.
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == [callRoomID])
        #expect(!callKitService.tearDownCallSessionForRoomIDCalled)
        
        try await expectNoCallPlaced(in: callRoomID)
    }
    
    @Test("A call waiting at launch that another route replaces ends as a decline")
    func pendingCallReplaced() {
        let callRoomID = "!not-joined:matrix.org"
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: nil, awaitsRoom: false, animated: false)
        
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == [callRoomID])
        #expect(!callKitService.tearDownCallSessionForRoomIDCalled)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .room(roomID: roomID, via: []))
    }
    
    @Test("A stored route for another account isn't opened when a different account signs in")
    func pendingRouteForAnotherAccount() async throws {
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute?.userID == "@bob:matrix.org")
        
        // Alice signs in.
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferred = deferFailure(splitCoordinator.observe(\.detailRootCoordinatorID), timeout: .milliseconds(500)) { $0 != nil }
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (review follow-up L1): the app coordinator passes an approval push's account.
    @Test("An approval push for an account that signed out isn't opened in the next account's session")
    func approvalPushForAnotherAccount() throws {
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-1"), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        
        // Alice signs in.
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        
        let tabCoordinator = try #require(navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        #expect(tabCoordinator.selectedTab != .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    @Test("An invitation received while logging out goes to the authentication flow")
    func inviteLinkDuringLogout() throws {
        let link = try #require(SpiralInviteLink(token: "Qz8Hf72Kd91"))
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        
        rootFlowCoordinator.handleAppRoute(.inviteLink(link), userID: nil, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .inviteLink(link))
        
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = []
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: .remoteLogout))
        
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    // MARK: Remote logout (1.0.3)
    
    // AGENT-PLATFORM (1.0.3): as a sign-out from Settings does, and as the app coordinator did.
    @Test("A remote logout stops the shown account's flow before its session is torn down")
    func remoteLogoutStopsTheFlowFirst() async throws {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        #expect(!callKitService.tearDownCallSessionForRoomIDCalled)
        let logouts = PassthroughSubject<String, Never>()
        userSessionManager.logoutUserIDClosure = { logouts.send($0) }
        
        let deferred = deferFailure(logouts, timeout: .milliseconds(300)) { _ in true }
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        
        // The flow stopped at once: its call is torn down and the placeholder shows while the manager logs out.
        #expect(callKitService.tearDownCallSessionForRoomIDReceivedInvocations == [nil])
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        // The manager began this logout, so it isn't asked a second time.
        try await deferred.fulfill()
        #expect(!userSessionManager.logoutUserIDCalled)
    }
    
    @Test("A sign-out from Settings asks the manager once, and its announcement changes nothing")
    func settingsLogoutThenAnnouncement() async throws {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let logouts = PassthroughSubject<String, Never>()
        userSessionManager.logoutUserIDClosure = { logouts.send($0) }
        
        let deferred = deferFulfillment(logouts) { $0 == "@alice:matrix.org" }
        rootFlowCoordinator.handleUserSessionFlowAction(.logout)
        try await deferred.fulfill()
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        let placeholder = navigationRootCoordinator.rootCoordinator
        
        // The manager's teardown announces the logout the root already began: without the state check this would be
        // a second `logout` from `loggingOut`, a fatal transition.
        let secondLogout = deferFailure(logouts, timeout: .milliseconds(300)) { _ in true }
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        // Gives a second logout Task, if one were started, the time to run.
        try await secondLogout.fulfill()
        
        #expect(navigationRootCoordinator.rootCoordinator === placeholder)
        #expect(userSessionManager.logoutUserIDCallsCount == 1)
        #expect(callKitService.tearDownCallSessionForRoomIDReceivedInvocations == [nil])
    }
    
    @Test("The logout of an account that isn't shown leaves its flow alone")
    func backgroundAccountLogout() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let rootCoordinator = navigationRootCoordinator.rootCoordinator
        
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@bob:matrix.org"))
        
        #expect(navigationRootCoordinator.rootCoordinator === rootCoordinator)
        #expect(!callKitService.tearDownCallSessionForRoomIDCalled)
    }
    
    // MARK: Switching accounts (AGENT-PLATFORM, 1.0.4)
    
    // AGENT-PLATFORM (1.0.4, multi-account row 9): the session outlives its flow on a switch, and a stopped presence
    // poll never polled again, so coming back to Alice after Bob showed no presence dots for the rest of the run.
    @Test("After switching to another account and back, the account's presence poll polls again")
    func presencePollResumesAfterASwitch() async throws {
        let asked = Counter()
        let presenceClient = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        presenceClient.userPresenceForClosure = { userID in
            asked.value.withLock { $0 += 1 }
            return .success(UserPresence(userID: userID, state: .online, lastActiveAgo: 5, currentlyActive: true, receivedAt: Date()))
        }
        let service = PresenceObserverService(clientProxy: presenceClient,
                                              notificationCenter: NotificationCenter(),
                                              initialApplicationState: .active,
                                              tickInterval: 0.05,
                                              focusedInterval: 0.1,
                                              listInterval: 0.1)
        userSession.presenceObserverService = service
        let bob = makeBob()
        
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let screen = NSObject()
        service.observe("@carol:matrix.org", by: ObjectIdentifier(screen))
        try await eventually { asked.count > 0 }
        #expect(asked.count > 0)
        
        switchAccount(to: bob)
        try await Task.sleep(for: .milliseconds(100))
        let whileHidden = asked.count
        try await Task.sleep(for: .milliseconds(300))
        #expect(asked.count == whileHidden, "a hidden account kept polling presence")
        
        switchAccount(to: userSession)
        service.observe("@carol:matrix.org", by: ObjectIdentifier(screen)) // The returning flow's screen, as it appears.
        try await eventually { asked.count > whileHidden }
        #expect(asked.count > whileHidden, "the account shown again never polled presence again")
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account row 10): the account left behind stayed «online» until the server timed it
    // out, its own presence being its flow's.
    @Test("On a switch the account left behind reports away, and it reports online again when shown")
    func ownPresenceFollowsTheShownAccount() async throws {
        let sends = PassthroughSubject<(userID: String, presence: ClientProxyPresence), Never>()
        clientProxy.configurePresenceSendImmediatelyClosure = { presence, _ in
            sends.send(("@alice:matrix.org", presence))
            return .success(())
        }
        let bob = makeBob()
        let bobClientProxy = try #require(bob.clientProxy as? ClientProxyMock)
        bobClientProxy.configurePresenceSendImmediatelyClosure = { presence, _ in
            sends.send(("@bob:matrix.org", presence))
            return .success(())
        }
        
        let aliceOnline = deferFulfillment(sends) { $0.userID == "@alice:matrix.org" && $0.presence == .online }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await aliceOnline.fulfill()
        
        let aliceAway = deferFulfillment(sends) { $0.userID == "@alice:matrix.org" && $0.presence == .unavailable }
        switchAccount(to: bob)
        try await aliceAway.fulfill()
        
        let aliceBack = deferFulfillment(sends) { $0.userID == "@alice:matrix.org" && $0.presence == .online }
        switchAccount(to: userSession)
        try await aliceBack.fulfill()
        try await eventually { bobClientProxy.configurePresenceSendImmediatelyReceivedInvocations.count == 2 }
        
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.online, .unavailable, .online])
        #expect(bobClientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.online, .unavailable])
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account iOS-3 with iOS-4): the switch for a call answered for the other account
    // stops the flow left behind as a switch does, reporting away, and keeps that call.
    @Test("A switch for a call answered for the other account keeps the call and reports the account left behind away")
    func aSwitchForAnAnsweredCallKeepsItAndReportsAway() async throws {
        let sends = PassthroughSubject<(userID: String, presence: ClientProxyPresence), Never>()
        clientProxy.configurePresenceSendImmediatelyClosure = { presence, _ in
            sends.send(("@alice:matrix.org", presence))
            return .success(())
        }
        let bob = makeBob()
        let tearDowns = TearDownRecorder()
        callKitService.tearDownCallSessionForRoomIDClosure = { tearDowns.values.append($0) }
        userSessionManager.selectAccountUserIDClosure = { _ in switchAccount(to: bob) }
        let aliceOnline = deferFulfillment(sends) { $0.userID == "@alice:matrix.org" && $0.presence == .online }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await aliceOnline.fulfill()
        callKitService.ongoingCallRoomIDPublisher = .init(.init("!bob-call:matrix.org"))
        let aliceAway = deferFulfillment(sends) { $0.userID == "@alice:matrix.org" && $0.presence == .unavailable }

        rootFlowCoordinator.handleAppRoute(.call(roomID: "!bob-call:matrix.org", isVoiceCall: true), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)

        try await aliceAway.fulfill()
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations == ["@bob:matrix.org"])
        #expect(!tearDowns.values.contains(nil), "the answered call goes on")
    }

    // AGENT-PLATFORM (1.0.4, review): the away of the flow left behind and the online of the account's next flow go
    // through the account's one lane, so a slow first PUT can't put a late away after the new online.
    @Test("Switching away and back while the first PUT is slow sends online once, with no away in between")
    func switchingBackWhileTheFirstPUTIsSlow() async throws {
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        puts.hold(call: 0)
        let bob = makeBob()
        
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await puts.waitForCalls(1)
        switchAccount(to: bob)
        #expect(userSession.presenceLane.isAwayPending)
        switchAccount(to: userSession)
        try await eventually { !userSession.presenceLane.isAwayPending }
        #expect(!userSession.presenceLane.isAwayPending, "the account shown again dropped the away")
        puts.release()
        await userSession.presenceLane.waitForQueuedSends()
        
        #expect(puts.presences == [.online])
    }
    
    @Test("Add account reports the account away, and cancelling it reports the account online again")
    func addAccountThenCancel() async throws {
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await puts.waitForCalls(1)
        
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        try await puts.waitForCalls(2)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        try await puts.waitForCalls(3)
        await userSession.presenceLane.waitForQueuedSends()
        
        #expect(puts.presences == [.online, .unavailable, .online])
    }
    
    // Synapse allows about one presence PUT per 10 s: Add account and Cancel within that runs into its 429s, which the
    // SDK already retries; the lane adds no retry of its own (review round 2).
    @Test("Add account then Cancel within the rate limit: a refused online isn't tried again by the app")
    func addAccountThenCancelWhileRateLimited() async throws {
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        puts.rateLimit(call: 2, retryAfterMs: 7000)
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await puts.waitForCalls(1)
        
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        try await puts.waitForCalls(2)
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        try await puts.waitForCalls(3)
        try await Task.sleep(for: .milliseconds(100))
        await userSession.presenceLane.waitForQueuedSends()
        
        #expect(puts.presences == [.online, .unavailable, .online])
    }
    
    // AGENT-PLATFORM (1.0.4): the flow of an account that was just removed reports nothing: its token is gone.
    @Test("A switch away from an account that was just removed reports no away for it")
    func switchingAwayFromARemovedAccountSendsNothing() async throws {
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        let bob = makeBob()
        let bobPUTs = PresencePUTs()
        try bobPUTs.attach(to: #require(bob.clientProxy as? ClientProxyMock))
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await puts.waitForCalls(1)
        
        userSessionManager.sessionForClosure = { $0 == "@bob:matrix.org" ? bob : nil }
        userSessionManager.activeSession = bob
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        try await bobPUTs.waitForCalls(1)
        await userSession.presenceLane.waitForQueuedSends()
        
        #expect(puts.presences == [.online])
    }
    
    // AGENT-PLATFORM (1.0.4, review round 3): the merge's rule, an account signing out (between `willRemoveAccount`
    // and `didRemoveAccount`) reports no away on a switch either.
    @Test("A switch away from an account that is signing out reports no away for it")
    func switchingAwayFromAnAccountSigningOutSendsNoAway() async throws {
        let puts = PresencePUTs()
        puts.attach(to: clientProxy)
        let bob = makeBob()
        let bobPUTs = PresencePUTs()
        try bobPUTs.attach(to: #require(bob.clientProxy as? ClientProxyMock))
        userSessionManager.activeSession = bob
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await bobPUTs.waitForCalls(1)
        
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        switchAccount(to: userSession)
        try await puts.waitForCalls(1)
        switchAccount(to: bob)
        try await bobPUTs.waitForCalls(3)
        await userSession.presenceLane.waitForQueuedSends()
        
        #expect(!puts.presences.contains(.unavailable), "Alice, signing out, reported away")
    }
    
    // AGENT-PLATFORM (1.0.4): an account that signs out reports nothing on its way out: its token is about to go.
    @Test("Signing out reports no away for the account on its way out")
    func signingOutReportsNoAway() async throws {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await eventually { clientProxy.configurePresenceSendImmediatelyReceivedInvocations.count == 1 }
        userSessionManager.logoutUserIDClosure = { _ in }
        
        rootFlowCoordinator.handleUserSessionFlowAction(.logout)
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(clientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.online])
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account row 11): one stream, the shown account's. Coming back resumes the account's
    // stream where it left off, and its resumed `ready` re-reads what went stale, once; no second stream opens.
    @Test("Only the shown account's platform sync runs, and a switch back resumes it with one re-read")
    func platformSyncFollowsTheShownAccount() async throws {
        let alice = try await SyncRecorder(positionPrefix: "a")
        userSession.platformSync = alice.sync
        let bob = makeBob()
        let bobSync = try await SyncRecorder(positionPrefix: "b")
        bob.platformSync = bobSync.sync
        
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await eventually { alice.sync.state == .live && alice.stub.openStreams == 1 }
        
        switchAccount(to: bob)
        try await eventually { bobSync.sync.state == .live && bobSync.stub.openStreams == 1 && alice.stub.openStreams == 0 }
        #expect(alice.sync.state == .idle)
        
        switchAccount(to: userSession)
        try await eventually { alice.sync.state == .live && alice.stub.openStreams == 1 && bobSync.stub.openStreams == 0 }
        try await Task.sleep(for: .milliseconds(100))
        
        // The first open of each is the recorder's own, made before the account is shown.
        #expect(alice.resumedOpens == [false, true, true], "the shown account's stream resumes from its position")
        #expect(bobSync.resumedOpens == [false, true])
        #expect(bobSync.sync.state == .idle)
        #expect(alice.stub.openStreams == 1, "no second stream of the shown account")
    }
    
    // MARK: - Helpers
    
    /// Alice's flow is shown, then Add account; the accounts signed in stay so.
    private func startAddingAccount() {
        if userSessionManager.userIDs.isEmpty {
            userSessionManager.userIDs = ["@alice:matrix.org"]
        }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
    }
    
    /// What the root asked the manager to add behind which account (`addSessionBehind(_:keepingInFront:)`).
    private struct AddedBehind: Equatable {
        let userID: String
        let inFront: String?
    }
    
    private var addedBehind: [AddedBehind] {
        userSessionManager.addSessionBehindKeepingInFrontReceivedInvocations.map { .init(userID: $0.userSession.clientProxy.userID, inFront: $0.userID) }
    }
    
    /// Every room a client looks up: placing a call looks its room up first.
    private func roomLookups(of clientProxy: ClientProxyMock) -> PassthroughSubject<String, Never> {
        let lookups = PassthroughSubject<String, Never>()
        let lookUpRoom = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            lookups.send(identifier)
            return await lookUpRoom?(identifier)
        }
        return lookups
    }
    
    /// Bob, signed in beside Alice, for the manager to switch to.
    private func makeBob() -> UserSessionMock {
        let bob = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@bob:matrix.org"))))
        let alice = userSession
        userSessionManager.sessionForClosure = { userID in
            switch userID {
            case "@alice:matrix.org": alice
            case "@bob:matrix.org": bob
            default: nil
            }
        }
        return bob
    }
    
    /// Every `tearDownCallSession(forRoomID:)`: `nil` ends whatever call is live.
    private final class TearDownRecorder {
        var values: [String?] = []
    }

    /// What the manager does when the person picks another account.
    private func switchAccount(to session: UserSessionMock) {
        userSessionManager.activeSession = session
        userSessionManagerCallbacks.send(.didSelectAccount(userID: session.clientProxy.userID))
    }
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    
    /// Signs in (the active session's flow starts) and checks no call is placed in the room: placing one looks the
    /// room up first.
    private func expectNoCallPlaced(in callRoomID: String) async throws {
        let lookups = PassthroughSubject<String, Never>()
        let lookUpRoom = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            lookups.send(identifier)
            return await lookUpRoom?(identifier)
        }
        let deferred = deferFailure(lookups, timeout: .milliseconds(500)) { $0 == callRoomID }
        
        userSessionManager.activeSession = userSession
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        
        try await deferred.fulfill()
        #expect(!clientProxy.roomForIdentifierReceivedInvocations.contains(callRoomID))
    }
    
    private var chatsSplitCoordinator: NavigationSplitCoordinator? {
        let tabCoordinator = navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>
        return tabCoordinator?.tabCoordinators.first as? NavigationSplitCoordinator
    }
}

// AGENT-PLATFORM (1.0.4, lane U): in an extension, so the suite's body stays within SwiftLint's length.
extension RootFlowCoordinatorTests {
    // MARK: Routes during Add account (AGENT-PLATFORM, 1.0.4, lane U)
    
    // Add account keeps the other accounts signed in. Their routes used to be kept for whichever account signed in
    // next, and an answered call was declined.
    
    @Test("A call answered for the account in front during Add account is placed there, not declined")
    func answeredCallOfTheAccountInFrontDuringAddAccount() async throws {
        let callRoomID = "!alice-call:matrix.org"
        startAddingAccount()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID)) // Answered in CallKit.
        // Add account stopped the flow shown, which ends no call yet: only what comes after the answer counts.
        let tearDownsBeforeTheCall = callKitService.tearDownCallSessionForRoomIDReceivedInvocations.count
        let lookedUp = deferFulfillment(roomLookups(of: clientProxy)) { $0 == callRoomID }
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        
        #expect(navigationRootCoordinator.rootCoordinator is NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        try await lookedUp.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "the answered call was declined")
        #expect(!callKitService.tearDownCallSessionForRoomIDReceivedInvocations.dropFirst(tearDownsBeforeTheCall).contains(nil))
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations.isEmpty)
    }
    
    @Test("A call answered for another signed-in account during Add account switches to it and is placed there")
    func answeredCallOfAnotherAccountDuringAddAccount() async throws {
        let callRoomID = "!bob-call:matrix.org"
        let bob = makeBob()
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { _ in switchAccount(to: bob) }
        startAddingAccount()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        // Add account stopped the flow shown, which ends no call yet: only what comes after the answer counts.
        let tearDownsBeforeTheCall = callKitService.tearDownCallSessionForRoomIDReceivedInvocations.count
        let bobClientProxy = try #require(bob.clientProxy as? ClientProxyMock)
        let lookedUp = deferFulfillment(roomLookups(of: bobClientProxy)) { $0 == callRoomID }
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations == ["@bob:matrix.org"])
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        try await lookedUp.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "the answered call was declined")
        #expect(!callKitService.tearDownCallSessionForRoomIDReceivedInvocations.dropFirst(tearDownsBeforeTheCall).contains(nil), "the switch ended the answered call")
        #expect(!clientProxy.roomForIdentifierReceivedInvocations.contains(callRoomID), "placed in the account in front")
    }
    
    @Test("A notification tapped during Add account opens in its account")
    func notificationDuringAddAccountOpensInItsAccount() async throws {
        startAddingAccount()
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferred = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await deferred.fulfill()
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator is RoomScreenCoordinator)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    @Test("A notification of another signed-in account tapped during Add account switches to that account")
    func notificationOfAnotherAccountDuringAddAccountSwitches() {
        let bob = makeBob()
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { _ in switchAccount(to: bob) }
        startAddingAccount()
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "approval-1"), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations == ["@bob:matrix.org"])
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(rootFlowCoordinator.pendingAppRoute == nil, "replayed in Bob's flow, not kept for a later sign-in")
    }
    
    @Test("A route of an account not on this phone during Add account is kept for the sign-in, and its call declined")
    func routeOfAnUnknownAccountDuringAddAccountIsKept() {
        startAddingAccount()
        let authenticationRoot = navigationRootCoordinator.rootCoordinator
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@carol:matrix.org", awaitsRoom: false, animated: false)
        #expect(navigationRootCoordinator.rootCoordinator === authenticationRoot)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .room(roomID: roomID, via: []))
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: "!carol-call:matrix.org", isVoiceCall: true), userID: "@carol:matrix.org", awaitsRoom: false, animated: false)
        #expect(navigationRootCoordinator.rootCoordinator === authenticationRoot)
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == ["!carol-call:matrix.org"])
    }
    
    @Test("At the first sign-in a route naming an account is still kept for the next session, and a call declined")
    func firstSignInStillKeepsRoutesForTheNextSession() {
        userSessionManager.userIDs = ["@alice:matrix.org"]
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        let authenticationRoot = navigationRootCoordinator.rootCoordinator
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        #expect(navigationRootCoordinator.rootCoordinator === authenticationRoot)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .room(roomID: roomID, via: []))
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: "!alice-call:matrix.org", isVoiceCall: true), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        #expect(navigationRootCoordinator.rootCoordinator === authenticationRoot)
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == ["!alice-call:matrix.org"])
    }
    
    @Test("A route while Add account's sign-in completes takes its logo away, and that sign-in adds its account behind")
    func routeWhileTheSignInCompletes() async throws {
        let callRoomID = "!alice-call:matrix.org"
        startAddingAccount()
        rootFlowCoordinator.handleAuthenticationFlowAction(.setSignInCover(isShown: true)) // The callback is being exchanged.
        #expect(navigationRootCoordinator.coverCoordinator != nil)
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        // Add account stopped the flow shown, which ends no call yet: only what comes after the answer counts.
        let tearDownsBeforeTheCall = callKitService.tearDownCallSessionForRoomIDReceivedInvocations.count
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        #expect(navigationRootCoordinator.coverCoordinator == nil, "the sign-in's logo stayed over the call")
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        let aliceFlowRoot = navigationRootCoordinator.rootCoordinator
        
        // The sign-in the route left finishes: its account is added, and the account in front stays.
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org"))))
        userSessionManager.selectAccountUserIDClosure = { [userSessionManagerCallbacks] userID in
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID)) // As the manager announces it.
        }
        rootFlowCoordinator.handleAuthenticationFlowAction(.setSignInCover(isShown: true), isFromCurrentFlow: false)
        rootFlowCoordinator.handleAuthenticationFlowAction(.signInComplete(userSession: carol), isFromCurrentFlow: false)
        
        #expect(navigationRootCoordinator.coverCoordinator == nil)
        #expect(addedBehind == [AddedBehind(userID: "@carol:matrix.org", inFront: "@alice:matrix.org")])
        #expect(!userSessionManager.addNewSessionCalled && !userSessionManager.selectAccountUserIDCalled)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        #expect(navigationRootCoordinator.rootCoordinator === aliceFlowRoot, "the flow of the account in front was restarted")
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
        #expect(!callKitService.tearDownCallSessionForRoomIDReceivedInvocations.dropFirst(tearDownsBeforeTheCall).contains(nil), "the late sign-in ended the call")
    }
    
    // MARK: Routes during Add account, review round (AGENT-PLATFORM, 1.0.4, lane U)
    
    @Test("The sign-in of a flow a route left, sent through the flow's own sink, is added behind and switches nothing")
    func aLeftFlowsSignInThroughItsSinkIsAddedBehind() throws {
        let callRoomID = "!alice-call:matrix.org"
        startAddingAccount()
        let leftFlow = try #require(rootFlowCoordinator.authenticationFlowCoordinator)
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        let tearDownsBeforeTheCall = callKitService.tearDownCallSessionForRoomIDReceivedInvocations.count
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        let aliceFlowRoot = navigationRootCoordinator.rootCoordinator
        userSessionManager.selectAccountUserIDClosure = { [userSessionManagerCallbacks] userID in
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID))
        }
        
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org"))))
        leftFlow.finishOAuthAuthentication(with: .success(carol)) // The exchange the route didn't wait for ends.
        
        #expect(addedBehind == [AddedBehind(userID: "@carol:matrix.org", inFront: "@alice:matrix.org")])
        #expect(!userSessionManager.addNewSessionCalled)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org", "the left flow's sign-in switched accounts")
        #expect(navigationRootCoordinator.rootCoordinator === aliceFlowRoot)
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
        #expect(!callKitService.tearDownCallSessionForRoomIDReceivedInvocations.dropFirst(tearDownsBeforeTheCall).contains(nil), "the call ended")
        #expect(!rootFlowCoordinator.isShownFlowANewLogin)
        
        // Shown later, the account added behind starts as a new login, once.
        switchAccount(to: carol)
        #expect(rootFlowCoordinator.shownUserID == "@carol:matrix.org")
        #expect(rootFlowCoordinator.isShownFlowANewLogin, "shown without the onboarding and verification of a new sign-in")
        switchAccount(to: userSession)
        switchAccount(to: carol)
        #expect(!rootFlowCoordinator.isShownFlowANewLogin, "a new login again on the next switch")
    }
    
    @Test("A route while Add account's web sign-in is up cancels it: the flow ends quietly and is released")
    func aRouteWithTheWebSignInUpAbandonsIt() async throws {
        startAddingAccount()
        weak var leftFlow: AuthenticationFlowCoordinator?
        do {
            let flow = try #require(rootFlowCoordinator.authenticationFlowCoordinator)
            leftFlow = flow
            let sdkData = OAuthAuthorizationDataSDKMock()
            sdkData.loginUrlReturnValue = "spiral-test://authorize?state=1" // Opened by the app mediator, no web sheet.
            flow.showOAuthAuthentication(oAuthData: OAuthAuthorizationDataProxy(underlyingData: sdkData, homeserver: "matrix.org", inviteToken: nil),
                                         presentationAnchor: UIWindow())
        }
        try await eventually { appMediator.openCalled }
        #expect(appMediator.openCalled, "the sign-in didn't start")
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        try await eventually { leftFlow == nil }
        #expect(leftFlow == nil, "the cancelled sign-in never ended, keeping its flow")
        #expect(!userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title).contains(L10n.errorUnknown))
    }
    
    @Test("A call answered for an account still restoring during Add account is placed there once it restores")
    func anAnswerForARestoringAccountDuringAddAccountWaits() async throws {
        let callRoomID = "!dave-call:matrix.org"
        let dave = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@dave:matrix.org"))))
        let alice = userSession
        let isDaveLive = Mutex(false)
        userSessionManager.sessionForClosure = { userID in
            switch userID {
            case "@alice:matrix.org": alice
            case "@dave:matrix.org": isDaveLive.withLock { $0 } ? dave : nil
            default: nil
            }
        }
        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { _ in switchAccount(to: dave) }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        startAddingAccount()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        let daveClientProxy = try #require(dave.clientProxy as? ClientProxyMock)
        let lookedUp = deferFulfillment(roomLookups(of: daveClientProxy)) { $0 == callRoomID }
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@dave:matrix.org", awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org", "Add account is left while Dave restores")
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations.isEmpty)
        
        isDaveLive.withLock { $0 = true }
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations == ["@dave:matrix.org"])
        try await lookedUp.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
    }
    
    @Test("A call answered for an account that doesn't restore in time during Add account ends as a decline")
    func anAnswerForAnAccountNotRestoredInTimeIsDeclined() async throws {
        let callRoomID = "!dave-call:matrix.org"
        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        let restoreWait = PassthroughSubject<Void, Never>()
        rootFlowCoordinator.waitForAccountRestore = { [restoreWait] in
            for await _ in restoreWait.values { return }
        }
        startAddingAccount()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@dave:matrix.org", awaitsRoom: false, animated: false)
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "declined before its wait ended")
        
        try await Task.sleep(for: .milliseconds(50)) // The wait has started listening.
        restoreWait.send(())
        
        try await eventually { callKitService.declineCallSessionForRoomIDCalled }
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == [callRoomID])
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
    }
    
    @Test("A route waiting for its account when Add account is reopened leaves it once the account restores")
    func aRouteWaitingWhenAddAccountReopensLeavesIt() {
        let dave = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@dave:matrix.org"))))
        let alice = userSession
        let isDaveLive = Mutex(false)
        userSessionManager.sessionForClosure = { userID in
            switch userID {
            case "@alice:matrix.org": alice
            case "@dave:matrix.org": isDaveLive.withLock { $0 } ? dave : nil
            default: nil
            }
        }
        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { _ in switchAccount(to: dave) }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "approval-dave"), userID: "@dave:matrix.org", awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        
        isDaveLive.withLock { $0 = true }
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations == ["@dave:matrix.org"])
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org", "kept for a later sign-in instead")
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    @Test("A route of another account during Add account while the account in front signs out goes straight there")
    func aRouteWhileTheAccountInFrontSignsOutDuringAddAccount() {
        let bob = makeBob()
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { _ in switchAccount(to: bob) }
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        // A flow stopped closes its secondary windows: one started for Alice would be stopped by the switch to Bob.
        var flowsStopped = 0
        let stops = rootFlowCoordinator.actionsPublisher.sink { action in
            if case .closeSecondaryWindows = action { flowsStopped += 1 }
        }
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "approval-bob"), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        stops.cancel()
        
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations == ["@bob:matrix.org"])
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(flowsStopped == 0, "the signing-out account's flow was started again on the way")
    }
    
    @Test("A call answered for an account still restoring, while the account in front signs out during Add account, waits and is placed")
    func anAnswerWaitsWhileTheAccountInFrontSignsOut() async throws {
        let callRoomID = "!dave-call:matrix.org"
        let dave = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@dave:matrix.org"))))
        let alice = userSession
        let isDaveLive = Mutex(false)
        userSessionManager.sessionForClosure = { userID in
            switch userID {
            case "@alice:matrix.org": alice
            case "@dave:matrix.org": isDaveLive.withLock { $0 } ? dave : nil
            default: nil
            }
        }
        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { _ in userSessionManager.activeSession = dave }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org")) // Signed out remotely.
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        let tearDownsBeforeTheCall = callKitService.tearDownCallSessionForRoomIDReceivedInvocations.count
        let daveClientProxy = try #require(dave.clientProxy as? ClientProxyMock)
        let lookedUp = deferFulfillment(roomLookups(of: daveClientProxy)) { $0 == callRoomID }
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@dave:matrix.org", awaitsRoom: false, animated: false)
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "declined while Dave restores")
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator, "Alice's flow, signing out, was shown again")
        
        // Restored while Add account is still up (the L6 path): Add account is left for Dave's flow, which places it.
        isDaveLive.withLock { $0 = true }
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations == ["@dave:matrix.org"])
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org")
        try await lookedUp.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
        #expect(!callKitService.tearDownCallSessionForRoomIDReceivedInvocations.dropFirst(tearDownsBeforeTheCall).contains(nil), "the call ended")
    }
    
    @Test("Cancelling Add account while an answered call waits for its account's restore keeps it waiting, never declined")
    func cancellingAddAccountKeepsAWaitingCall() async throws {
        let callRoomID = "!dave-call:matrix.org"
        let dave = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@dave:matrix.org"))))
        let alice = userSession
        let isDaveLive = Mutex(false)
        userSessionManager.sessionForClosure = { userID in
            switch userID {
            case "@alice:matrix.org": alice
            case "@dave:matrix.org": isDaveLive.withLock { $0 } ? dave : nil
            default: nil
            }
        }
        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { _ in switchAccount(to: dave) }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        let daveClientProxy = try #require(dave.clientProxy as? ClientProxyMock)
        let lookedUp = deferFulfillment(roomLookups(of: daveClientProxy)) { $0 == callRoomID }
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@dave:matrix.org", awaitsRoom: false, animated: false)
        
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "Cancel declined the call waiting for its account")
        #expect(rootFlowCoordinator.shownUserID == nil, "Back reopened Alice, who is signing out") // AGENT-PLATFORM (1.0.4)
        isDaveLive.withLock { $0 = true }
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org")
        try await lookedUp.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
    }
    
    @Test("Cancelling Add account still drops a route other than a call that waits for its account's restore")
    func cancellingAddAccountDropsAWaitingRoute() {
        let dave = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@dave:matrix.org"))))
        let alice = userSession
        let isDaveLive = Mutex(false)
        userSessionManager.sessionForClosure = { userID in
            switch userID {
            case "@alice:matrix.org": alice
            case "@dave:matrix.org": isDaveLive.withLock { $0 } ? dave : nil
            default: nil
            }
        }
        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { _ in switchAccount(to: dave) }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "approval-dave"), userID: "@dave:matrix.org", awaitsRoom: false, animated: false)
        
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        #expect(rootFlowCoordinator.pendingAppRoute == nil, "the Cancel kept the route")
        isDaveLive.withLock { $0 = true }
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        
        // AGENT-PLATFORM (1.0.4): Alice is signing out, so Back waits on her placeholder and Dave, the first account to
        // restore, is shown then, for that reason alone.
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations == ["@dave:matrix.org"])
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org")
    }
    
    @Test("A sign-in the flow completes after it is complete is discarded, not left on the server holding its account")
    func aSignInTheFlowCantTakeIsDiscarded() async throws {
        startAddingAccount()
        let flow = try #require(rootFlowCoordinator.authenticationFlowCoordinator)
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org"))))
        let dave = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@dave:matrix.org"))))
        flow.finishOAuthAuthentication(with: .success(carol)) // The flow is complete now.
        
        flow.finishOAuthAuthentication(with: .success(dave)) // A second, late result nothing takes.
        
        try await eventually { userSessionManager.discardSignInCalled }
        #expect(userSessionManager.discardSignInReceivedInvocations.map(\.clientProxy.userID) == ["@dave:matrix.org"])
        #expect(userSessionManager.addNewSessionReceivedInvocations.map(\.clientProxy.userID) == ["@carol:matrix.org"])
    }
    
    @Test("A call back from Recents with one account signed in leaves Add account for that account")
    func aCallBackWithOneAccountLeavesAddAccount() async throws {
        let callRoomID = "!alice-call:matrix.org"
        startAddingAccount()
        let lookedUp = deferFulfillment(roomLookups(of: clientProxy)) { $0 == callRoomID }
        
        rootFlowCoordinator.handleCallBack(.room(roomID: callRoomID, isVoiceCall: true), animated: false)
        
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org", "the call back did nothing")
        try await lookedUp.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
    }
    
    @Test("A link naming no account during Add account is still kept for the sign-in")
    func aLinkNamingNoAccountDuringAddAccountIsKept() {
        startAddingAccount()
        let authenticationRoot = navigationRootCoordinator.rootCoordinator
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: nil, awaitsRoom: false, animated: false)
        
        #expect(navigationRootCoordinator.rootCoordinator === authenticationRoot)
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .room(roomID: roomID, via: []))
    }
    
    @Test("A left flow's late sign-in with no account signed in any more is shown, as any sign-in is")
    func aLateSignInWithNoActiveSessionIsShown() {
        startAddingAccount()
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = []
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: .remoteLogout))
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org"))))
        userSessionManager.addNewSessionClosure = { userSessionManager.activeSession = $0 }
        
        rootFlowCoordinator.handleAuthenticationFlowAction(.signInComplete(userSession: carol), isFromCurrentFlow: false)
        
        #expect(userSessionManager.addNewSessionReceivedInvocations.map(\.clientProxy.userID) == ["@carol:matrix.org"])
        #expect(rootFlowCoordinator.shownUserID == "@carol:matrix.org")
    }
    
    @Test("A left flow's late sign-in while the account in front signs out becomes the account shown next")
    func aLateSignInWhileLoggingOut() {
        startAddingAccount()
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        userSessionManager.logoutUserIDClosure = { _ in }
        rootFlowCoordinator.handleUserSessionFlowAction(.logout)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org"))))
        userSessionManager.addSessionBehindKeepingInFrontClosure = { session, inFront in // As the manager does.
            if inFront == nil { userSessionManager.activeSession = session }
        }
        
        rootFlowCoordinator.handleAuthenticationFlowAction(.signInComplete(userSession: carol), isFromCurrentFlow: false)
        #expect(addedBehind == [AddedBehind(userID: "@carol:matrix.org", inFront: nil)], "the account signing out was kept in front")
        #expect(!userSessionManager.selectAccountUserIDCalled)
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        
        userSessionManager.userIDs = ["@carol:matrix.org"]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        #expect(rootFlowCoordinator.shownUserID == "@carol:matrix.org")
        #expect(rootFlowCoordinator.isShownFlowANewLogin, "shown without the onboarding and verification of a new sign-in")
    }
    
    @Test("A left flow's late sign-in while the account in front clears its cache leaves that account in front")
    func aLateSignInWhileClearingTheCache() {
        startAddingAccount()
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleUserSessionFlowAction(.clearCache)
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org"))))
        
        rootFlowCoordinator.handleAuthenticationFlowAction(.signInComplete(userSession: carol), isFromCurrentFlow: false)
        #expect(addedBehind == [AddedBehind(userID: "@carol:matrix.org", inFront: "@alice:matrix.org")])
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        #expect(!rootFlowCoordinator.isShownFlowANewLogin, "Alice's flow came back as a new login")
    }
}

// AGENT-PLATFORM (1.0.4 R1, review round 5): a Spiral account's deletion has one logout, the manager's, by the deleted
// account's ID. The flow sends the root nothing for it: `.accountDeactivated` logged out whichever account was shown.
extension RootFlowCoordinatorTests {
    @Test("A deletion of the shown account signs it out once, through the manager")
    func aDeletionOfTheShownAccountSignsItOutOnce() async throws {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let logouts = PassthroughSubject<String, Never>()
        userSessionManager.logoutUserIDClosure = { logouts.send($0) }
        
        let deferred = deferFulfillment(logouts) { $0 == "@alice:matrix.org" }
        rootFlowCoordinator.signOutDeletedAccount(userID: "@alice:matrix.org")
        try await deferred.fulfill()
        
        // The manager's teardown announces it; the root stops the flow and asks for no second logout.
        let secondLogout = deferFailure(logouts, timeout: .milliseconds(300)) { _ in true }
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        try await secondLogout.fulfill()
        
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        #expect(userSessionManager.logoutUserIDReceivedInvocations == ["@alice:matrix.org"])
    }
    
    @Test("A deletion answered after another account's flow replaced the deleting one signs out only the deleted account")
    func aDeletionAfterASwitchSignsOutOnlyTheDeletedAccount() async throws {
        let bob = makeBob()
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let alicesFlow = navigationRootCoordinator.rootCoordinator
        switchAccount(to: bob)
        try await eventually { navigationRootCoordinator.rootCoordinator !== alicesFlow }
        let bobsFlow = navigationRootCoordinator.rootCoordinator
        try #require(bobsFlow !== alicesFlow, "Bob's flow is shown")
        let logouts = PassthroughSubject<String, Never>()
        userSessionManager.logoutUserIDClosure = { logouts.send($0) }
        
        let deferred = deferFulfillment(logouts) { $0 == "@alice:matrix.org" }
        rootFlowCoordinator.signOutDeletedAccount(userID: "@alice:matrix.org")
        try await deferred.fulfill()
        let noOtherLogout = deferFailure(logouts, timeout: .milliseconds(300)) { _ in true }
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        try await noOtherLogout.fulfill()
        
        #expect(userSessionManager.logoutUserIDReceivedInvocations == ["@alice:matrix.org"])
        #expect(navigationRootCoordinator.rootCoordinator === bobsFlow, "Bob's flow stays shown")
    }

    // MARK: Actions of a flow a switch stopped

    @Test("A sign-out confirmed in the flow a switch stopped signs out nothing, the account shown included")
    func aSignOutFromAStoppedFlowSignsOutNothing() async throws {
        let bob = makeBob()
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(true)
        userSessionManager.logoutUserIDClosure = { _ in }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let alicesFlow = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        await alicesFlow.runLogoutFlow()
        let signOut = try #require(navigationRootCoordinator.alertInfo?.primaryButton.action, "Alice's «Sign out?»")
        switchAccount(to: bob)
        try await eventually { rootFlowCoordinator.shownUserID == "@bob:matrix.org" }
        let bobsFlow = navigationRootCoordinator.rootCoordinator
        try #require(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(navigationRootCoordinator.alertInfo == nil, "Alice's «Sign out?» stayed over Bob's home")

        signOut() // Sent through Alice's flow's own sink.
        try await Task.sleep(for: .milliseconds(200))

        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org", "the shown account was signed out")
        #expect(navigationRootCoordinator.rootCoordinator === bobsFlow)
        #expect(!userSessionManager.logoutUserIDCalled)
    }

    @Test("A deactivation finished by the flow a switch stopped signs out only the deactivated account")
    func aDeactivationFromAStoppedFlowSignsOutOnlyItsAccount() async throws {
        let bob = makeBob()
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let alicesFlow = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        switchAccount(to: bob)
        try await eventually { rootFlowCoordinator.shownUserID == "@bob:matrix.org" }
        let bobsFlow = navigationRootCoordinator.rootCoordinator
        let logouts = PassthroughSubject<String, Never>()
        userSessionManager.logoutUserIDClosure = { logouts.send($0) }

        let deferred = deferFulfillment(logouts) { $0 == "@alice:matrix.org" }
        alicesFlow.actionsSubject.send(.accountDeactivated) // Through Alice's flow's own sink.
        try await deferred.fulfill()

        #expect(userSessionManager.logoutUserIDReceivedInvocations == ["@alice:matrix.org"])
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(navigationRootCoordinator.rootCoordinator === bobsFlow, "Bob's flow stays shown")
    }

    @Test("A sign-out from the flow Add account stopped leaves Add account in place and signs out nothing")
    func aSignOutFromAFlowAddAccountStoppedIsIgnored() throws {
        userSessionManager.logoutUserIDClosure = { _ in }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let alicesFlow = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        startAddingAccount()
        let addAccount = navigationRootCoordinator.rootCoordinator
        
        alicesFlow.actionsSubject.send(.logout) // Through Alice's flow's own sink.
        
        #expect(rootFlowCoordinator.authenticationFlowCoordinator != nil)
        #expect(navigationRootCoordinator.rootCoordinator === addAccount)
        #expect(!userSessionManager.logoutUserIDCalled)
    }
    
    // MARK: Back on Add account while the account in front signs out

    @Test("Back on Add account while the account in front signs out goes to the next account, never back to it")
    func backOnAddAccountSkipsTheAccountSigningOut() {
        let bob = makeBob()
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { _ in switchAccount(to: bob) }
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        // A flow stopped closes its secondary windows: one started for Alice would be stopped by the switch to Bob.
        var flowsStopped = 0
        let stops = rootFlowCoordinator.actionsPublisher.sink { action in
            if case .closeSecondaryWindows = action { flowsStopped += 1 }
        }

        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        stops.cancel()

        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org", "Back reopened the account signing out")
        #expect(userSessionManager.selectAccountUserIDReceivedInvocations == ["@bob:matrix.org"])
        #expect(flowsStopped == 0, "the signing-out account's flow was started again on the way")
    }

    @Test("Back on Add account while the only account signs out goes to the sign-in its removal ends on")
    func backOnAddAccountWhileTheOnlyAccountSignsOut() {
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))

        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)

        #expect(rootFlowCoordinator.shownUserID == nil, "Back reopened the account signing out")
        #expect(rootFlowCoordinator.authenticationFlowCoordinator != nil)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
    }
    
    @Test("Back on Add account while the account in front signs out and the others restore waits, then shows the first restored")
    func backOnAddAccountWaitsForTheOthersToRestore() {
        let dave = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@dave:matrix.org"))))
        let alice = userSession
        let isDaveLive = Mutex(false)
        userSessionManager.sessionForClosure = { userID in
            switch userID {
            case "@alice:matrix.org": alice
            case "@dave:matrix.org": isDaveLive.withLock { $0 } ? dave : nil
            default: nil
            }
        }
        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        
        #expect(rootFlowCoordinator.shownUserID == nil, "Back reopened the account signing out")
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        #expect(!userSessionManager.logoutUserIDCalled, "the manager's teardown is already running")
        
        // Alice's removal ends before Dave restores: the placeholder stays, no flow of the removed account comes back.
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = ["@dave:matrix.org"]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        #expect(rootFlowCoordinator.shownUserID == nil)
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        
        isDaveLive.withLock { $0 = true }
        userSessionManager.activeSession = dave
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org")
    }
    
    @Test("The signing-out placeholder handing over to the first account restored keeps a call waiting for another one")
    func thePlaceholderHandoverKeepsAWaitingCall() async throws {
        let callRoomID = "!carol-call:matrix.org"
        let accounts = RestoringAccounts(alice: userSession, restoring: ["@carol:matrix.org", "@dave:matrix.org"])
        userSessionManager.sessionForClosure = accounts.session(for:)
        userSessionManager.userIDs = ["@alice:matrix.org", "@carol:matrix.org", "@dave:matrix.org"]
        // As the real manager, a selection announces itself at once.
        userSessionManager.selectAccountUserIDClosure = { userID in
            if let session = accounts.sessions[userID] { switchAccount(to: session) }
        }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@carol:matrix.org", awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        
        accounts.restore("@dave:matrix.org")
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org")
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "Dave's restore declined the call waiting for Carol")
        let carolClientProxy = try #require(accounts.sessions["@carol:matrix.org"]?.clientProxy as? ClientProxyMock)
        let lookedUp = deferFulfillment(roomLookups(of: carolClientProxy)) { $0 == callRoomID }
        accounts.restore("@carol:matrix.org")
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@carol:matrix.org"))
        #expect(rootFlowCoordinator.shownUserID == "@carol:matrix.org")
        try await lookedUp.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
    }
    
    @Test("The signing-out placeholder goes to the sign-in when the last account it waited for fails to restore")
    func thePlaceholderGoesToSignInWhenTheLastRestoreFails() {
        let accounts = RestoringAccounts(alice: userSession, restoring: ["@dave:matrix.org"])
        userSessionManager.sessionForClosure = accounts.session(for:)
        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = ["@dave:matrix.org"]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        
        userSessionManager.userIDs = []
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@dave:matrix.org", error: .failedRestoringSession))
        
        #expect(rootFlowCoordinator.authenticationFlowCoordinator != nil, "«Loading» stayed up with no account left")
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
    }
    
    @Test("A call answered for an account still restoring while the signing-out placeholder is up waits and is placed")
    func aCallDuringThePlaceholderWaitsForItsAccount() async throws {
        let callRoomID = "!dave-call:matrix.org"
        let accounts = RestoringAccounts(alice: userSession, restoring: ["@dave:matrix.org"])
        userSessionManager.sessionForClosure = accounts.session(for:)
        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        userSessionManager.selectAccountUserIDClosure = { userID in
            if let session = accounts.sessions[userID] { switchAccount(to: session) }
        }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        try #require(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@dave:matrix.org", awaitsRoom: false, animated: false)
        
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "the placeholder declined the call")
        let daveClientProxy = try #require(accounts.sessions["@dave:matrix.org"]?.clientProxy as? ClientProxyMock)
        let lookedUp = deferFulfillment(roomLookups(of: daveClientProxy)) { $0 == callRoomID }
        accounts.restore("@dave:matrix.org")
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org")
        try await lookedUp.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
    }
}

/// Alice live, the other accounts signed in and still restoring until `restore(_:)`.
private final class RestoringAccounts: Sendable {
    let sessions: [String: UserSessionMock]
    private let live: Mutex<Set<String>>
    
    init(alice: UserSessionMock, restoring userIDs: [String]) {
        var sessions = ["@alice:matrix.org": alice]
        for userID in userIDs {
            sessions[userID] = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: userID))))
        }
        self.sessions = sessions
        live = Mutex(["@alice:matrix.org"])
    }
    
    func session(for userID: String) -> UserSessionProtocol? {
        live.withLock { $0.contains(userID) } ? sessions[userID] : nil
    }
    
    func restore(_ userID: String) {
        live.withLock { _ = $0.insert(userID) }
    }
}

/// Counts across the mock's closures, which run off the main actor.
private final class Counter: Sendable {
    let value = Mutex(0)
    
    var count: Int {
        value.withLock { $0 }
    }
}

/// An account's platform sync over a stream on 127.0.0.1 (1.0.4 R1), stopped until the account is shown.
@MainActor
private final class SyncRecorder {
    let stub: PlatformSyncStreamStub
    let sync: PlatformSync
    
    /// Whether each open of the stream resumed from a position, in order.
    var resumedOpens: [Bool] {
        stub.requests.map { $0.path.contains("since=") }
    }
    
    init(positionPrefix: String) async throws {
        let feedService = FeedServiceMock()
        feedService.activityCursorLimitReturnValue = .success(FeedActivityPage(items: [], nextCursor: nil, unread: 0))
        feedService.noticesCursorLimitLanguageReturnValue = .success(FeedNoticePage(items: [], nextCursor: nil, unread: 0))
        stub = try await PlatformSyncStreamStub()
        sync = try await stub.platformSync(feedService: feedService, currentUserID: "@\(positionPrefix):matrix.org")
        sync.stop()
        try await syncEventually("the recorder's stream closes") { [stub] in stub.openStreams == 0 }
    }
}

// AGENT-PLATFORM (1.0.4, lane U): a route leaves Add account by cancelling its web sign-in (`clearRoute`). The cancel
// used to resume nothing, so the sign-in never ended (its flow, presenter and service kept, the login never aborted),
// and a flow left while it exchanged the callback showed «Unknown error» over whatever replaced it.
@MainActor
struct OAuthAuthenticationPresenterCancelTests {
    private let service = GatedAuthenticationService()
    private let appMediator = AppMediatorMock(.init())
    private let userIndicatorController = UserIndicatorControllerMock()
    private let presenter: OAuthAuthenticationPresenter
    private let outcome = Outcome()
    
    init() throws {
        presenter = OAuthAuthenticationPresenter(authenticationService: service,
                                                 redirectURL: try #require(URL(string: "spiral-test://callback")),
                                                 presentationAnchor: UIWindow(),
                                                 appMediator: appMediator,
                                                 presenterHook: DefaultOAuthAuthenticationPresenterHook(),
                                                 userIndicatorController: userIndicatorController)
    }
    
    @Test("Cancelled before a callback came, the sign-in ends as a cancellation and aborts the login")
    func cancelBeforeTheCallback() async throws {
        startSignIn()
        try await eventually { appMediator.openCalled }
        
        presenter.cancel()
        
        try await eventually { outcome.result != nil }
        guard case .failure(.oAuthError(.userCancellation)) = outcome.result else {
            Issue.record("the cancelled sign-in didn't end as a cancellation: \(String(describing: outcome.result))")
            return
        }
        #expect(service.aborts == 1)
        #expect(!failureShown)
    }
    
    @Test("Left while the callback is exchanged, a failed exchange shows nothing")
    func leftDuringTheExchange() async throws {
        startSignIn()
        try await eventually { appMediator.openCalled }
        presenter.handleUniversalLinkCallback(try #require(URL(string: "spiral-test://callback?code=1&state=1")))
        try await eventually { service.isExchanging }
        
        presenter.cancel(silently: true) // The flow is left for a route.
        service.finishExchange()
        
        try await eventually { outcome.result != nil }
        guard case .failure(.failedLoggingIn) = outcome.result else {
            Issue.record("unexpected end: \(String(describing: outcome.result))")
            return
        }
        #expect(!failureShown, "«Unknown error» over what replaced the left flow")
    }
    
    @Test("Cancelled by the flow still shown while the callback is exchanged, a failed exchange still says so")
    func cancelledByTheShownFlowDuringTheExchange() async throws {
        startSignIn()
        try await eventually { appMediator.openCalled }
        presenter.handleUniversalLinkCallback(try #require(URL(string: "spiral-test://callback?code=1&state=1")))
        try await eventually { service.isExchanging }
        
        presenter.cancel() // `clearRoute` of the flow still shown, as an invitation link does.
        service.finishExchange()
        
        try await eventually { outcome.result != nil }
        #expect(failureShown, "the shown flow's failure was silenced")
    }
    
    @Test("Cancelled before it started, the sign-in doesn't start and ends as a cancellation")
    func cancelBeforeItStarted() async throws {
        presenter.cancel()
        
        startSignIn()
        
        try await eventually { outcome.result != nil }
        guard case .failure(.oAuthError(.userCancellation)) = outcome.result else {
            Issue.record("unexpected end: \(String(describing: outcome.result))")
            return
        }
        #expect(!appMediator.openCalled, "the sign-in was opened after its cancel")
        #expect(service.aborts == 1)
        #expect(!failureShown)
    }
    
    @Test("A request's continuation is resumed once: a second answer is ignored")
    func aSecondAnswerIsIgnored() async throws {
        let first = try #require(URL(string: "spiral-test://callback?code=first"))
        let second = try #require(URL(string: "spiral-test://callback?code=second"))
        let response = await withCheckedContinuation { checkedContinuation in
            let continuation = OAuthAuthenticationPresenter.ResponseContinuation(checkedContinuation)
            continuation.resume(returning: .init(url: first, isExternal: false, error: nil))
            continuation.resume(returning: .init(url: second, isExternal: true, error: nil)) // The cancel, after the session.
        }
        #expect(response.url == first)
        #expect(!response.isExternal)
    }
    
    // MARK: - Helpers
    
    private func startSignIn() {
        let sdkData = OAuthAuthorizationDataSDKMock()
        sdkData.loginUrlReturnValue = "spiral-test://authorize?state=1" // Opened by the app mediator, no web sheet.
        let data = OAuthAuthorizationDataProxy(underlyingData: sdkData, homeserver: "matrix.org", inviteToken: nil)
        let presenter = presenter
        let outcome = outcome
        Task { outcome.result = await presenter.authenticate(using: data) { } }
    }
    
    private var failureShown: Bool {
        userIndicatorController.submitIndicatorDelayReceivedInvocations.contains { $0.indicator.title == L10n.errorUnknown }
    }
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    
    private final class Outcome {
        var result: Result<UserSessionProtocol, AuthenticationServiceError>?
    }
}

/// An authentication service whose callback exchange waits for the test, and fails.
@MainActor
private final class GatedAuthenticationService: AuthenticationServiceProtocol {
    private let homeserverSubject = CurrentValueSubject<LoginHomeserver, Never>(.mockMatrixDotOrg)
    var homeserver: CurrentValuePublisher<LoginHomeserver, Never> { homeserverSubject.asCurrentValuePublisher() }
    let flow = AuthenticationFlow.login
    private(set) var aborts = 0
    private(set) var isExchanging = false
    private var exchange: CheckedContinuation<Void, Never>?
    
    func configure(for serverNameOrBaseURL: String, flow: AuthenticationFlow) async -> Result<Void, AuthenticationServiceError> { .success(()) }
    func urlForOAuthLogin(loginHint: String?) async -> Result<OAuthAuthorizationDataProxy, AuthenticationServiceError> { .failure(.oAuthError(.unknown)) }
    func abortOAuthLogin(data: OAuthAuthorizationDataProxy) async { aborts += 1 }
    
    func loginWithOAuthCallback(_ callbackURL: URL) async -> Result<UserSessionProtocol, AuthenticationServiceError> {
        isExchanging = true
        await withCheckedContinuation { exchange = $0 }
        return .failure(.failedLoggingIn)
    }
    
    func finishExchange() {
        exchange?.resume()
        exchange = nil
    }
    
    func login(username: String, password: String, initialDeviceName: String?, deviceID: String?) async -> Result<UserSessionProtocol, AuthenticationServiceError> {
        .failure(.failedLoggingIn)
    }
    
    func reset() { }
    func loginWithQRCode(data: Data) -> QRLoginOperation { fatalError("Not used") }
    func discardSignIn(_ userSession: UserSessionProtocol) async { }
}
