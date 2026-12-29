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
    private let appSettings = AppSettings.volatile() // AGENT-PLATFORM (1.0.5)
    
    private let rootFlowCoordinator: RootFlowCoordinator
    
    /// The server logging an account out, with the details the manager loads before deleting its cache.
    private static func remoteLogout(_ userID: String) -> UserSessionManagerError {
        .remoteLogout(.init(userProfile: .init(userID: userID), unreadCount: 0, mediaProvider: MediaProviderMock(.init())))
    }
    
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
                                                  appLockService: AppLockServiceMock.mock(pinCode: nil),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  appMediator: appMediator,
                                                  appSettings: appSettings,
                                                  appHooks: AppHooks(),
                                                  analyticsService: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  targetContext: targetContext)
        rootFlowCoordinator.keptModalDismissalDelay = .milliseconds(100)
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
    
    /// AGENT-PLATFORM (1.0.5): the next start screen, of Add account say, isn't told of an old link.
    @Test
    func aSessionForgetsTheInvitationThatCouldNotBeUsed() {
        appSettings.deadInvitation = DeadInvitation(token: "Qz8Hf72Kd91", reason: .usedUp)
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        #expect(appSettings.deadInvitation != nil)
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        #expect(appSettings.deadInvitation == nil)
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
    
    // AGENT-PLATFORM (1.0.5)
    @Test("Only the launch's flow starts with the chats first: not a switch, nor a sign-in")
    func onlyTheLaunchStartsTheChatsFirst() async throws {
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        let launched = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        #expect(launched.startsChatsFirst)
        
        switchAccount(to: makeBob())
        try await eventually { rootFlowCoordinator.userSessionFlowCoordinator !== launched }
        let switched = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        #expect(switched !== launched)
        #expect(!switched.startsChatsFirst)
    }
    
    // AGENT-PLATFORM (1.0.5)
    @Test("A flow started by a sign-in starts every tab at once")
    func aSignInStartsEveryTabAtOnce() throws {
        rootFlowCoordinator.handleAppRoute(.authentication, animated: false)
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        
        let signedIn = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        #expect(!signedIn.startsChatsFirst)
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
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: Self.remoteLogout("@alice:matrix.org")))
        
        #expect(navigationRootCoordinator.rootCoordinator === aliceRootCoordinator)
    }
    
    @Test("Removing an account that isn't shown leaves the root untouched")
    func backgroundAccountRemoval() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let rootCoordinator = navigationRootCoordinator.rootCoordinator
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        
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
        
        userSessionManagerCallbacks.send(.didSelectAccount(userID: "@alice:matrix.org", animated: false))
        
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
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: Self.remoteLogout("@alice:matrix.org")))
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
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: Self.remoteLogout("@alice:matrix.org")))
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
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: Self.remoteLogout("@alice:matrix.org")))
        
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
    
    // AGENT-PLATFORM (1.0.5): the manager may ask the person first, so the flow stops only at its announcement.
    @Test("A sign-out from Settings asks the manager once, and its announcement stops the flow")
    func settingsLogoutThenAnnouncement() async throws {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let signOuts = PassthroughSubject<String, Never>()
        userSessionManager.signOutUserIDLeavesAnywayClosure = { userID, _ in signOuts.send(userID) }
        
        let deferred = deferFulfillment(signOuts) { $0 == "@alice:matrix.org" }
        rootFlowCoordinator.handleUserSessionFlowAction(.logout)
        try await deferred.fulfill()
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        #expect(!callKitService.tearDownCallSessionForRoomIDCalled)
        
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        // Gives a second sign-out, if one were started, the time to run.
        try await Task.sleep(for: .milliseconds(300))
        
        #expect(userSessionManager.signOutUserIDLeavesAnywayCallsCount == 1)
        #expect(!userSessionManager.logoutUserIDCalled, "the manager's teardown is already running")
        #expect(callKitService.tearDownCallSessionForRoomIDReceivedInvocations == [nil])
    }
    
    // MARK: The remote logout screen (AGENT-PLATFORM, 1.0.5, Q9)
    
    /// Upstream 26.12.3's screen, in the cover over the root.
    private var remoteLogoutScreenCoordinator: RemoteLogoutScreenCoordinator? {
        let fullScreenCoverCoordinator = navigationRootCoordinator.fullScreenCoverCoordinator as? NavigationRootCoordinator
        return fullScreenCoverCoordinator?.rootCoordinator as? RemoteLogoutScreenCoordinator
    }
    
    @Test("The server signing out the shown account tells the person, over the next account's flow")
    func shownAccountRemoteLogoutIsTold() async throws {
        let bob = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@bob:matrix.org"))))
        Self.settleOnboarding(of: bob) // Its onboarding's cover would hold the notice (Q9 review).
        try showAccountWithNothingOverItsTabs()
        let alicesFlow = navigationRootCoordinator.rootCoordinator
        userSessionManager.activeSession = bob
        userSessionManager.sessionsPublisher = .init([bob])
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: Self.remoteLogout("@alice:matrix.org")))
        
        #expect(navigationRootCoordinator.rootCoordinator !== alicesFlow)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        #expect(remoteLogoutScreenCoordinator != nil)
    }
    
    @Test("The server signing out the last account tells the person over the sign-in")
    func lastAccountRemoteLogoutIsTold() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = []
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: Self.remoteLogout("@alice:matrix.org")))
        
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        #expect(rootFlowCoordinator.authenticationFlowCoordinator != nil)
        #expect(remoteLogoutScreenCoordinator != nil)
    }
    
    @Test("The server signing out an account that isn't shown tells the person, leaving the shown account in place")
    func backgroundAccountRemoteLogoutIsTold() throws {
        try showAccountWithNothingOverItsTabs()
        let rootCoordinator = navigationRootCoordinator.rootCoordinator
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        
        #expect(navigationRootCoordinator.rootCoordinator === rootCoordinator)
        #expect(remoteLogoutScreenCoordinator != nil)
    }
    
    @Test("A sign-out the person asked for, or a deletion, shows no remote logout screen")
    func ownSignOutIsNotTold() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = []
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil)
        #expect(rootFlowCoordinator.remoteLogoutFlowCoordinator == nil)
    }
    
    @Test("Accounts the server signs out while the screen shows follow one another, and OK on the last closes it")
    func remoteLogoutsFollowOneAnother() throws {
        try showAccountWithNothingOverItsTabs()
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        let cover = try #require(navigationRootCoordinator.fullScreenCoverCoordinator)
        let first = try #require(remoteLogoutScreenCoordinator)
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@charlie:matrix.org", error: Self.remoteLogout("@charlie:matrix.org")))
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator === cover, "a second cover replaced the first")
        #expect(remoteLogoutScreenCoordinator === first)
        
        try pressOK(on: first)
        let second = try #require(remoteLogoutScreenCoordinator)
        #expect(second !== first)
        #expect(screenUserID(second) == "@charlie:matrix.org")
        
        try pressOK(on: second)
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil)
        #expect(rootFlowCoordinator.remoteLogoutFlowCoordinator == nil)
        
        // Shown afresh for the next one.
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@dan:matrix.org", error: Self.remoteLogout("@dan:matrix.org")))
        #expect(remoteLogoutScreenCoordinator.flatMap(screenUserID) == "@dan:matrix.org")
    }
    
    @Test("A call needing the screen closes the remote logout screen, as it does the share sheet")
    func callClosesTheRemoteLogoutScreen() throws {
        try showAccountWithNothingOverItsTabs()
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        try #require(remoteLogoutScreenCoordinator != nil)
        
        NotificationCenter.default.post(name: .callScreenWillCoverTheApp, object: NSObject())
        #expect(remoteLogoutScreenCoordinator != nil, "another flow's call closed it")
        
        NotificationCenter.default.post(name: .callScreenWillCoverTheApp, object: rootFlowCoordinator.userSessionFlowCoordinator)
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil)
        #expect(rootFlowCoordinator.remoteLogoutFlowCoordinator == nil)
    }
    
    // AGENT-PLATFORM (1.0.5, Q9 review): one rule, the notice waits while anything is presented above the root.
    @Test("An account signed out while a call is on screen, full screen or in its bar, is told once the call ends")
    func remoteLogoutWaitsForTheCall() async throws {
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        tabCoordinator.setOverlayCoordinator(BlankFormCoordinator(), presentationMode: .fullScreen) // Alice's call.
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil, "the notice covered the call")
        #expect(rootFlowCoordinator.remoteLogoutsWaiting.map(\.userID) == ["@bob:matrix.org"])
        
        tabCoordinator.setOverlayPresentationMode(.minimized)
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil, "the notice covered the call's bar")
        
        tabCoordinator.setOverlayCoordinator(nil) // The call ends.
        try await expectRemoteLogoutScreen(of: "@bob:matrix.org")
        #expect(rootFlowCoordinator.remoteLogoutsWaiting.isEmpty)
    }
    
    @Test("An account signed out while a sheet is open in a tab is told once it closes")
    func remoteLogoutWaitsForATabSheet() async throws {
        try showAccountWithNothingOverItsTabs()
        let settingsStack = try #require(settingsStackCoordinator)
        let sheet = NavigationStackCoordinator()
        sheet.setRootCoordinator(BlankFormCoordinator())
        settingsStack.setSheetCoordinator(sheet) // The sign-out sheet, say.
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil, "the notice tried to present over the sheet")
        #expect(rootFlowCoordinator.remoteLogoutFlowCoordinator == nil)
        
        settingsStack.setSheetCoordinator(nil)
        try await expectRemoteLogoutScreen(of: "@bob:matrix.org")
    }
    
    @Test("A notice waiting on a tab sheet is told on the sign-in when the person signs the shown account out")
    func remoteLogoutWaitingIsToldOnTheSignIn() async throws {
        try showAccountWithNothingOverItsTabs()
        let settingsStack = try #require(settingsStackCoordinator)
        let sheet = NavigationStackCoordinator()
        sheet.setRootCoordinator(BlankFormCoordinator())
        settingsStack.setSheetCoordinator(sheet)
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        try #require(rootFlowCoordinator.remoteLogoutsWaiting.count == 1)
        
        userSessionManager.activeSession = nil // Alice signs out, from the sheet: the last account.
        userSessionManager.userIDs = []
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        
        #expect(rootFlowCoordinator.authenticationFlowCoordinator != nil)
        try await expectRemoteLogoutScreen(of: "@bob:matrix.org")
    }
    
    @Test("A call that closes the remote logout screen keeps the accounts not told yet, and they show after it")
    func callKeepsTheAccountsNotToldYet() async throws {
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@charlie:matrix.org", error: Self.remoteLogout("@charlie:matrix.org")))
        try #require(remoteLogoutScreenCoordinator != nil)
        
        NotificationCenter.default.post(name: .callScreenWillCoverTheApp, object: rootFlowCoordinator.userSessionFlowCoordinator)
        tabCoordinator.setOverlayCoordinator(BlankFormCoordinator(), presentationMode: .fullScreen) // The call comes up.
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil)
        #expect(rootFlowCoordinator.remoteLogoutsWaiting.map(\.userID) == ["@bob:matrix.org", "@charlie:matrix.org"])
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil, "the notice came back over the call")
        
        tabCoordinator.setOverlayCoordinator(nil) // The call ends.
        let first = try await expectRemoteLogoutScreen(of: "@bob:matrix.org")
        try pressOK(on: first)
        #expect(remoteLogoutScreenCoordinator.flatMap(screenUserID) == "@charlie:matrix.org")
    }
    
    @Test("An account signed out while the share sheet is up is told once it closes")
    func remoteLogoutWaitsForTheShareSheet() async throws {
        try showAccountWithNothingOverItsTabs()
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        try #require(navigationRootCoordinator.sheetCoordinator != nil, "the share sheet didn't show")
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil, "the notice tried to present over the share sheet")
        #expect(navigationRootCoordinator.sheetCoordinator != nil, "the notice closed the share")
        
        navigationRootCoordinator.setSheetCoordinator(nil) // The person finishes, or cancels.
        try await expectRemoteLogoutScreen(of: "@bob:matrix.org")
    }
    
    @Test("A share sheet closed by Add account lets the waiting notice show, over the sign-in")
    func remoteLogoutAfterTheShareSheetClosesForASignIn() async throws {
        userSessionManager.userIDs = ["@alice:matrix.org"]
        try showAccountWithNothingOverItsTabs()
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        try #require(navigationRootCoordinator.sheetCoordinator != nil, "the share sheet didn't show")
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount) // `closeShareSheet`.
        
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        try await expectRemoteLogoutScreen(of: "@bob:matrix.org")
    }
    
    @Test("A share sheet a call closes lets the waiting notice show after the call, and the share after the notice")
    func remoteLogoutAfterACallClosedTheShareSheet() async throws {
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        try #require(navigationRootCoordinator.sheetCoordinator != nil, "the share sheet didn't show")
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@bob:matrix.org", error: Self.remoteLogout("@bob:matrix.org")))
        
        NotificationCenter.default.post(name: .callScreenWillCoverTheApp, object: rootFlowCoordinator.userSessionFlowCoordinator)
        tabCoordinator.setOverlayCoordinator(BlankFormCoordinator(), presentationMode: .fullScreen) // `yieldShareSheetToCall`.
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil, "the notice covered the call")
        
        tabCoordinator.setOverlayCoordinator(nil) // The call ends.
        for _ in 0..<300 where navigationRootCoordinator.sheetCoordinator == nil && remoteLogoutScreenCoordinator == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        if navigationRootCoordinator.sheetCoordinator != nil { // The share came back first; the notice waits for it.
            #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil, "both presented at once")
            navigationRootCoordinator.setSheetCoordinator(nil)
        }
        let notice = try await expectRemoteLogoutScreen(of: "@bob:matrix.org")
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "both presented at once")
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share presented over the notice")
        try pressOK(on: notice)
    }
    
    @discardableResult
    private func expectRemoteLogoutScreen(of userID: String) async throws -> RemoteLogoutScreenCoordinator {
        for _ in 0..<300 where remoteLogoutScreenCoordinator == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let screen = try #require(remoteLogoutScreenCoordinator, "the notice didn't show")
        #expect(screenUserID(screen) == userID)
        return screen
    }
    
    private func pressOK(on screen: RemoteLogoutScreenCoordinator) throws {
        let viewModel = try #require(Mirror(reflecting: screen).descendant("viewModel") as? RemoteLogoutScreenViewModel)
        viewModel.context.send(viewAction: .done)
    }
    
    private func screenUserID(_ screen: RemoteLogoutScreenCoordinator) -> String? {
        (Mirror(reflecting: screen).descendant("viewModel") as? RemoteLogoutScreenViewModel)?.context.viewState.userProfile.id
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: bob) }
        let aliceOnline = deferFulfillment(sends) { $0.userID == "@alice:matrix.org" && $0.presence == .online }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try await aliceOnline.fulfill()
        callKitService.ongoingCallRoomIDPublisher = .init(.init("!bob-call:matrix.org"))
        let aliceAway = deferFulfillment(sends) { $0.userID == "@alice:matrix.org" && $0.presence == .unavailable }

        rootFlowCoordinator.handleAppRoute(.call(roomID: "!bob-call:matrix.org", isVoiceCall: true), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)

        try await aliceAway.fulfill()
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@bob:matrix.org"])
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
        
        rootFlowCoordinator.handleUserSessionFlowAction(.logout)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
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
        userSessionManagerCallbacks.send(.didSelectAccount(userID: session.clientProxy.userID, animated: false))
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
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID).isEmpty)
    }
    
    @Test("A call answered for another signed-in account during Add account switches to it and is placed there")
    func answeredCallOfAnotherAccountDuringAddAccount() async throws {
        let callRoomID = "!bob-call:matrix.org"
        let bob = makeBob()
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: bob) }
        startAddingAccount()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        // Add account stopped the flow shown, which ends no call yet: only what comes after the answer counts.
        let tearDownsBeforeTheCall = callKitService.tearDownCallSessionForRoomIDReceivedInvocations.count
        let bobClientProxy = try #require(bob.clientProxy as? ClientProxyMock)
        let lookedUp = deferFulfillment(roomLookups(of: bobClientProxy)) { $0 == callRoomID }
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@bob:matrix.org"])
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: bob) }
        startAddingAccount()
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "approval-1"), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@bob:matrix.org"])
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManagerCallbacks] userID, _ in
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false)) // As the manager announces it.
        }
        rootFlowCoordinator.handleAuthenticationFlowAction(.setSignInCover(isShown: true), isFromCurrentFlow: false)
        rootFlowCoordinator.handleAuthenticationFlowAction(.signInComplete(userSession: carol), isFromCurrentFlow: false)
        
        #expect(navigationRootCoordinator.coverCoordinator == nil)
        #expect(addedBehind == [AddedBehind(userID: "@carol:matrix.org", inFront: "@alice:matrix.org")])
        #expect(!userSessionManager.addNewSessionCalled && !userSessionManager.selectAccountUserIDAnimatedCalled)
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManagerCallbacks] userID, _ in
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false))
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: dave) }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        startAddingAccount()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        let daveClientProxy = try #require(dave.clientProxy as? ClientProxyMock)
        let lookedUp = deferFulfillment(roomLookups(of: daveClientProxy)) { $0 == callRoomID }
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@dave:matrix.org", awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org", "Add account is left while Dave restores")
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID).isEmpty)
        
        isDaveLive.withLock { $0 = true }
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@dave:matrix.org"])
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: dave) }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "approval-dave"), userID: "@dave:matrix.org", awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator)
        
        isDaveLive.withLock { $0 = true }
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@dave:matrix.org"])
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org", "kept for a later sign-in instead")
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    @Test("A route of another account during Add account while the account in front signs out goes straight there")
    func aRouteWhileTheAccountInFrontSignsOutDuringAddAccount() {
        let bob = makeBob()
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: bob) }
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        // A flow stopped closes its secondary windows: one started for Alice would be stopped by the switch to Bob.
        var flowsStopped = 0
        let stops = rootFlowCoordinator.actionsPublisher.sink { action in
            if case .closeSecondaryWindows = action { flowsStopped += 1 }
        }
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "approval-bob"), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        stops.cancel()
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@bob:matrix.org"])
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in userSessionManager.activeSession = dave }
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
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@dave:matrix.org"])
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: dave) }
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: dave) }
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
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@dave:matrix.org"])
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
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: Self.remoteLogout("@alice:matrix.org")))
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
        rootFlowCoordinator.handleUserSessionFlowAction(.logout)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org"))))
        userSessionManager.addSessionBehindKeepingInFrontClosure = { session, inFront in // As the manager does.
            if inFront == nil { userSessionManager.activeSession = session }
        }
        
        rootFlowCoordinator.handleAuthenticationFlowAction(.signInComplete(userSession: carol), isFromCurrentFlow: false)
        #expect(addedBehind == [AddedBehind(userID: "@carol:matrix.org", inFront: nil)], "the account signing out was kept in front")
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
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

    // AGENT-PLATFORM (1.0.5): accounts are restored one by one, the shown one first.
    @Test("The sign-out alert names the account while the phone's other one is stored and not restored yet")
    func signOutAlertCountsTheStoredAccounts() async throws {
        // AGENT-PLATFORM (1.0.5, Q9): the key backup's warning, the sign-out that is still an alert.
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(false)
        clientProxy.secureBackupController = SecureBackupControllerMock(.init(recoveryState: .enabled, keyBackupState: .unknown))
        userSessionManager.userIDs = ["@alice:matrix.org"]
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let alicesFlow = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        await alicesFlow.runLogoutFlow()
        #expect(navigationRootCoordinator.alertInfo?.message == L10n.screenSignoutKeyBackupDisabledSubtitle)
        
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        try #require(userSessionManager.sessionsPublisher.value.count == 1)
        await alicesFlow.runLogoutFlow()
        
        let message = try #require(navigationRootCoordinator.alertInfo?.message)
        #expect(message.contains("(@alice:matrix.org)\n\n"))
        #expect(message.hasSuffix(L10n.screenSignoutKeyBackupDisabledSubtitle))
    }

    // MARK: Actions of a flow a switch stopped

    @Test("A sign-out confirmed in the flow a switch stopped signs out nothing, the account shown included")
    func aSignOutFromAStoppedFlowSignsOutNothing() async throws {
        let bob = makeBob()
        // AGENT-PLATFORM (1.0.5, Q9): the key backup's warning, the sign-out that is still an alert on the shared root.
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(false)
        clientProxy.secureBackupController = SecureBackupControllerMock(.init(recoveryState: .enabled, keyBackupState: .unknown))
        userSessionManager.logoutUserIDClosure = { _ in }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let alicesFlow = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        await alicesFlow.runLogoutFlow()
        let signOut = try #require(navigationRootCoordinator.alertInfo?.primaryButton.action, "Alice's «Sign out»")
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
        #expect(!userSessionManager.logoutUserIDCalled && !userSessionManager.signOutUserIDLeavesAnywayCalled)
    }
    
    // MARK: Back on Add account while the account in front signs out

    @Test("Back on Add account while the account in front signs out goes to the next account, never back to it")
    func backOnAddAccountSkipsTheAccountSigningOut() {
        let bob = makeBob()
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: bob) }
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
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@bob:matrix.org"])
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { userID, _ in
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
        userSessionManager.selectAccountUserIDAnimatedClosure = { userID, _ in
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

    // AGENT-PLATFORM (1.0.5): the placeholder's edges the lane DB review named, and Back that skips the account signing out.

    @Test("The signing-out placeholder stays up when the last-but-one account it waits for fails to restore")
    func thePlaceholderStaysWhenTheLastButOneRestoreFails() {
        let accounts = showThePlaceholderWithAliceGone(restoring: ["@carol:matrix.org", "@dave:matrix.org"])

        userSessionManager.userIDs = ["@dave:matrix.org"]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@carol:matrix.org", error: .failedRestoringSession))

        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator, "Carol's failed restore left the placeholder")
        #expect(rootFlowCoordinator.authenticationFlowCoordinator == nil, "the sign-in came while Dave still restores")
        accounts.restore("@dave:matrix.org")
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org")
    }

    @Test("While the signing-out placeholder is up, a call for an account unknown here or removed is still declined",
          arguments: ["@zed:matrix.org", "@carol:matrix.org"])
    func thePlaceholderDeclinesACallOfNoAccountHere(userID: String) {
        let callRoomID = "!call:matrix.org"
        _ = showThePlaceholderWithAliceGone(restoring: ["@carol:matrix.org", "@dave:matrix.org"])
        userSessionManager.userIDs = ["@dave:matrix.org"]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@carol:matrix.org", error: .failedRestoringSession))
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))

        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: userID, awaitsRoom: false, animated: false)

        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == [callRoomID], "the call waits for an account that won't restore")
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
    }

    @Test("A call kept across the placeholder's handover is declined when its account's restore then fails")
    func aCallKeptAcrossTheHandoverIsDeclinedWhenItsRestoreFails() {
        let callRoomID = "!carol-call:matrix.org"
        let accounts = RestoringAccounts(alice: userSession, restoring: ["@carol:matrix.org", "@dave:matrix.org"])
        userSessionManager.sessionForClosure = accounts.session(for:)
        userSessionManager.userIDs = ["@alice:matrix.org", "@carol:matrix.org", "@dave:matrix.org"]
        userSessionManager.selectAccountUserIDAnimatedClosure = { userID, _ in
            if let session = accounts.sessions[userID] { switchAccount(to: session) }
        }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) } // Never reached: no timeout.
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@carol:matrix.org", awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        accounts.restore("@dave:matrix.org")
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@dave:matrix.org"))
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org")
        #expect(!callKitService.declineCallSessionForRoomIDCalled)

        userSessionManager.userIDs = ["@alice:matrix.org", "@dave:matrix.org"]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@carol:matrix.org", error: .failedRestoringSession))

        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == [callRoomID], "the answered call stayed up with no account to join it")
        #expect(rootFlowCoordinator.shownUserID == "@dave:matrix.org")
    }

    @Test("Back on Add account that skips the account signing out for a live one keeps a call waiting for an account still restoring")
    func backToALiveAccountKeepsAWaitingCall() async throws {
        let callRoomID = "!carol-call:matrix.org"
        let accounts = startAddingAccountWhileAliceSignsOut(waitingInCarol: .call(roomID: callRoomID, isVoiceCall: true))

        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)

        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "Back to Bob declined the call waiting for Carol")
        let carolClientProxy = try #require(accounts.sessions["@carol:matrix.org"]?.clientProxy as? ClientProxyMock)
        let lookedUp = deferFulfillment(roomLookups(of: carolClientProxy)) { $0 == callRoomID }
        accounts.restore("@carol:matrix.org")
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@carol:matrix.org"))
        #expect(rootFlowCoordinator.shownUserID == "@carol:matrix.org")
        try await lookedUp.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
    }

    @Test("A call kept waiting by Back to a live account is declined when its account's restore doesn't come in time")
    func aCallKeptByBackIsDeclinedAtItsBound() async throws {
        let callRoomID = "!carol-call:matrix.org"
        let (bound, endBound) = AsyncStream<Void>.makeStream()
        rootFlowCoordinator.waitForAccountRestore = { for await _ in bound { return } }
        _ = startAddingAccountWhileAliceSignsOut(waitingInCarol: .call(roomID: callRoomID, isVoiceCall: true), keepingTheBound: true)
        let declines = PassthroughSubject<String, Never>()
        callKitService.declineCallSessionForRoomIDClosure = { declines.send($0) }
        let declined = deferFulfillment(declines) { $0 == callRoomID }
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "Back declined it")

        endBound.finish() // Carol's 10 s are up.

        try await declined.fulfill()
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
    }

    @Test("Back to a live account still drops a route other than a call that waits for its account's restore")
    func backToALiveAccountDropsAWaitingRoute() {
        let accounts = startAddingAccountWhileAliceSignsOut(waitingInCarol: .approvalDetail(approvalID: "approval-carol"))

        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        accounts.restore("@carol:matrix.org")
        userSessionManagerCallbacks.send(.didRestoreSession(userID: "@carol:matrix.org"))

        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org", "the approval waited and switched to Carol")
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == ["@bob:matrix.org"])
    }

    /// Alice in front signs out during Add account, Bob is live, Carol restores, and `route` waits for Carol.
    private func startAddingAccountWhileAliceSignsOut(waitingInCarol route: AppRoute, keepingTheBound: Bool = false) -> RestoringAccounts {
        let accounts = RestoringAccounts(alice: userSession, restoring: ["@bob:matrix.org", "@carol:matrix.org"])
        accounts.restore("@bob:matrix.org")
        userSessionManager.sessionForClosure = accounts.session(for:)
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org", "@carol:matrix.org"]
        userSessionManager.selectAccountUserIDAnimatedClosure = { userID, _ in
            if let session = accounts.sessions[userID] { switchAccount(to: session) }
        }
        if !keepingTheBound {
            rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) } // Never reached: no timeout.
        }
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        if case .call(let roomID, _) = route {
            callKitService.ongoingCallRoomIDPublisher = .init(.init(roomID))
        }
        rootFlowCoordinator.handleAppRoute(route, userID: "@carol:matrix.org", awaitsRoom: false, animated: false)
        return accounts
    }

    /// Alice signs out during Add account, Back waits on her placeholder while `restoring` restore, and her removal ends.
    private func showThePlaceholderWithAliceGone(restoring userIDs: [String]) -> RestoringAccounts {
        let accounts = RestoringAccounts(alice: userSession, restoring: userIDs)
        userSessionManager.sessionForClosure = accounts.session(for:)
        userSessionManager.userIDs = ["@alice:matrix.org"] + userIDs
        userSessionManager.selectAccountUserIDAnimatedClosure = { userID, _ in
            if let session = accounts.sessions[userID] { switchAccount(to: session) }
        }
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) } // Never reached: no timeout.
        startAddingAccount()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = userIDs
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        return accounts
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

// Element X 26.12.3: a share without a room opens the root's share sheet, upstream's tests adapted to this suite.
extension RootFlowCoordinatorTests {
    // MARK: Sharing
    
    @Test("Sharing without a room asks which room to share to, above the shown account's screens")
    func shareWithoutRoom() throws {
        try showAccountWithNothingOverItsTabs() // AGENT-PLATFORM (1.0.5)
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        
        let stackCoordinator = try #require(navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(stackCoordinator.rootCoordinator is RoomSelectionScreenCoordinator)
        #expect(chatsSplitCoordinator?.sheetCoordinator == nil)
    }
    
    @Test("Sharing with a room open closes the room and shows the share sheet")
    func shareWithRoomOpen() async throws {
        try showAccountWithNothingOverItsTabs() // AGENT-PLATFORM (1.0.5)
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferred = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await deferred.fulfill()
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator is RoomScreenCoordinator)
        
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        
        #expect(splitCoordinator.detailCoordinator == nil)
        let stackCoordinator = try #require(navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(stackCoordinator.rootCoordinator is RoomSelectionScreenCoordinator)
    }
    
    @Test("A route handed to the shown account's screens closes the share sheet")
    func routeClosesShareSheet() async throws {
        try showAccountWithNothingOverItsTabs() // AGENT-PLATFORM (1.0.5)
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        #expect(navigationRootCoordinator.sheetCoordinator != nil)
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferredRoom = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await deferredRoom.fulfill()
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator is RoomScreenCoordinator)
    }
    
    @Test("A share suggested for an account that isn't signed in asks which room to share to instead")
    func shareForUnknownAccount() throws {
        try showAccountWithNothingOverItsTabs() // AGENT-PLATFORM (1.0.5)
        let aliceRootCoordinator = navigationRootCoordinator.rootCoordinator
        
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: roomID, userID: "@carol:matrix.org", text: "Hello")),
                                           userID: "@carol:matrix.org",
                                           awaitsRoom: false,
                                           animated: false)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(navigationRootCoordinator.rootCoordinator === aliceRootCoordinator)
        let stackCoordinator = try #require(navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(stackCoordinator.rootCoordinator is RoomSelectionScreenCoordinator)
    }
    
    /// AGENT-PLATFORM (Element X 26.12.3 sync): a share from Photos while a sheet is up over Settings, Feed or Agents
    /// presented nothing, the root's sheet having nowhere to go.
    @Test("Sharing without a room closes the sheets over the tabs before asking which room to share to")
    func shareClosesTheSheetsOverTheTabs() throws {
        try showAccountWithNothingOverItsTabs() // AGENT-PLATFORM (1.0.5)
        let tabCoordinator = try #require(navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        let settingsStack = try #require(tabCoordinator.tabCoordinators.last as? NavigationStackCoordinator)
        let feedSplit = try #require(tabCoordinator.tabCoordinators[1] as? NavigationSplitCoordinator)
        let agentsSplit = try #require(tabCoordinator.tabCoordinators.dropLast().last as? NavigationSplitCoordinator)
        func sheet() -> NavigationStackCoordinator {
            let stack = NavigationStackCoordinator()
            stack.setRootCoordinator(BlankFormCoordinator())
            return stack
        }
        settingsStack.setSheetCoordinator(sheet())
        feedSplit.setSheetCoordinator(sheet())
        agentsSplit.setSheetCoordinator(sheet())
        tabCoordinator.setSheetCoordinator(sheet())
        
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        
        #expect(settingsStack.sheetCoordinator == nil)
        #expect(feedSplit.sheetCoordinator == nil)
        #expect(agentsSplit.sheetCoordinator == nil)
        #expect(tabCoordinator.sheetCoordinator == nil, "the tab bar's own sheet stayed")
        let stackCoordinator = try #require(navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(stackCoordinator.rootCoordinator is RoomSelectionScreenCoordinator)
    }
    
    /// AGENT-PLATFORM (Element X 26.12.3 sync): what a person gets. A switch they can reach with the share sheet up
    /// carries a route, a push or a call for the other account, and the route's replay closes the sheet, as upstream's.
    @Test("A switch that replays another account's route closes the share sheet")
    func routedSwitchClosesTheShareSheet() throws {
        let bob = makeBob()
        // The room isn't in Bob's list, so his flow asks for its preview after the test; private, it shows nothing.
        try #require(bob.clientProxy as? ClientProxyMock).roomPreviewForIdentifierViaReturnValue = .failure(.roomPreviewIsPrivate)
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManager, userSessionManagerCallbacks] userID, _ in
            userSessionManager.activeSession = bob
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false)) // As the manager announces it.
        }
        try showAccountWithNothingOverItsTabs() // AGENT-PLATFORM (1.0.5)
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        #expect(navigationRootCoordinator.sheetCoordinator != nil)
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: "!bobs-room:matrix.org", via: []), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        
        #expect(userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
    }
    
    /// AGENT-PLATFORM (Element X 26.12.3 sync): a sign-in has no session to share with.
    @Test("Add account closes the share sheet")
    func addAccountClosesTheShareSheet() throws {
        userSessionManager.userIDs = ["@alice:matrix.org"]
        try showAccountWithNothingOverItsTabs() // AGENT-PLATFORM (1.0.5)
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        #expect(navigationRootCoordinator.sheetCoordinator != nil)
        
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        
        #expect(navigationRootCoordinator.rootCoordinator is NavigationStackCoordinator, "the sign-in didn't start")
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        #expect(rootFlowCoordinator.shareSheetFlowCoordinator == nil)
    }
    
    /// AGENT-PLATFORM (Element X 26.12.3 sync): the stop of a switch leaves the sheet to the route the switch carries.
    @Test("A switch with no route leaves the share sheet")
    func shareSheetStaysOnASwitch() throws {
        let bob = makeBob()
        try showAccountWithNothingOverItsTabs() // AGENT-PLATFORM (1.0.5)
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        let shareSheet = try #require(navigationRootCoordinator.sheetCoordinator)
        let aliceRootCoordinator = navigationRootCoordinator.rootCoordinator
        
        switchAccount(to: bob)
        
        #expect(navigationRootCoordinator.rootCoordinator !== aliceRootCoordinator, "the switch didn't happen")
        #expect(navigationRootCoordinator.sheetCoordinator === shareSheet)
        #expect(rootFlowCoordinator.shareSheetFlowCoordinator != nil)
    }
    
    /// AGENT-PLATFORM (Element X 26.12.3 sync): the sheet shares with the shown account's session, so it goes when that
    /// account is removed.
    @Test("The share sheet closes when the shown account is removed")
    func shareSheetGoesWithTheFlow() async throws {
        try showAccountWithNothingOverItsTabs() // AGENT-PLATFORM (1.0.5)
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        #expect(navigationRootCoordinator.sheetCoordinator != nil)
        
        let bob = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@bob:matrix.org"))))
        userSessionManager.activeSession = bob
        userSessionManager.sessionsPublisher = .init([bob])
        userSessionManager.sessionForClosure = { $0 == "@bob:matrix.org" ? bob : nil } // Alice's session is gone.
        let deferred = deferFulfillment(rootFlowCoordinator.actionsPublisher) { action in
            guard case .closeSecondaryWindows = action else { return false }
            return true
        }
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        try await deferred.fulfill()
        
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        #expect(rootFlowCoordinator.shareSheetFlowCoordinator == nil)
    }
}

// AGENT-PLATFORM (1.0.5): a share without a room waits for a modal the route leaves up, as before the Element X
// 26.12.3 sync; the root's share sheet would close it (live check 2026-12-19: the recovery key, the PIN being set).
extension RootFlowCoordinatorTests {
    @Test("A share while a kept modal is up waits for it, then the share sheet shows once")
    func shareWaitsForAKeptModal() async throws {
        try showAccountWithNothingOverItsTabs()
        let settingsStack = try #require(settingsStackCoordinator)
        let keptModal = Self.keptModal()
        settingsStack.setSheetCoordinator(keptModal)
        
        share()
        
        #expect(settingsStack.sheetCoordinator === keptModal, "the share closed the kept modal")
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet didn't wait")
        
        settingsStack.setSheetCoordinator(nil) // The person finishes, or cancels.
        
        try await expectOneShareSheet()
    }
    
    @Test("A second share while one waits replaces it, and one share sheet shows")
    func secondShareWhileOneWaits() async throws {
        try showAccountWithNothingOverItsTabs()
        let settingsStack = try #require(settingsStackCoordinator)
        settingsStack.setSheetCoordinator(Self.keptModal(pushed: true)) // A kept screen deeper in the sheet, as Key backup.
        
        share()
        share(text: "Newer text")
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        
        settingsStack.setSheetCoordinator(nil)
        
        try await expectOneShareSheet()
    }
    
    @Test("A kept modal opening just after the last one closed holds the share again")
    func keptModalReopensWithinTheDelay() async throws {
        rootFlowCoordinator.keptModalDismissalDelay = .milliseconds(500) // The app's own: the test acts within it.
        try showAccountWithNothingOverItsTabs()
        let settingsStack = try #require(settingsStackCoordinator)
        settingsStack.setSheetCoordinator(Self.keptModal())
        share()
        
        settingsStack.setSheetCoordinator(nil)
        try await Task.sleep(for: .milliseconds(100))
        let secondModal = Self.keptModal()
        settingsStack.setSheetCoordinator(secondModal) // Within the 0.5 s before the share would show.
        
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet showed over the second kept modal")
        #expect(settingsStack.sheetCoordinator === secondModal)
        
        settingsStack.setSheetCoordinator(nil)
        try await expectOneShareSheet()
    }
    
    @Test("A kept screen in the Chats split's sheet or in a tab's cover holds the share",
          arguments: [KeptModalPlace.chatsSheet, .chatsCover, .settingsCover])
    func keptScreenElsewhereHoldsTheShare(place: KeptModalPlace) async throws {
        try showAccountWithNothingOverItsTabs()
        let chatsSplit = try #require(chatsSplitCoordinator)
        let settingsStack = try #require(settingsStackCoordinator)
        let keptModal = Self.keptModal()
        switch place {
        case .chatsSheet: chatsSplit.setSheetCoordinator(keptModal)
        case .chatsCover: chatsSplit.setFullScreenCoverCoordinator(keptModal)
        case .settingsCover: settingsStack.setFullScreenCoverCoordinator(keptModal)
        }
        
        share()
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet didn't wait")
        
        switch place {
        case .chatsSheet: chatsSplit.setSheetCoordinator(nil)
        case .chatsCover: chatsSplit.setFullScreenCoverCoordinator(nil)
        case .settingsCover: settingsStack.setFullScreenCoverCoordinator(nil)
        }
        try await expectOneShareSheet()
    }
    
    /// Onboarding, the invite welcome and the in-app ring are covers over the tab view that a route leaves up; the
    /// share sheet on the root would close them, and with them the onboarding step, the welcome or the way to answer.
    @Test("A cover over the tabs holds the share, whatever it shows")
    func coverOverTheTabsHoldsTheShare() async throws {
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        let cover = BlankFormCoordinator()
        tabCoordinator.setFullScreenCoverCoordinator(cover)
        
        share()
        try await waitPastTheDismissalDelay()
        #expect(tabCoordinator.fullScreenCoverCoordinator === cover, "the share closed the cover")
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet didn't wait")
        
        tabCoordinator.setFullScreenCoverCoordinator(nil)
        try await expectOneShareSheet()
    }

    /// The ring's cover goes when the call is answered and the call screen comes up full screen in its place: the
    /// share sheet on the root would cover the answered call (review of cb4cdea5a9).
    @Test("A share waiting on the ring waits on the answered call, then shows once the call steps aside or ends",
          arguments: [CallStepsAside.minimised, .ends])
    func shareWaitsForTheAnsweredCall(stepsAside: CallStepsAside) async throws {
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        tabCoordinator.setFullScreenCoverCoordinator(BlankFormCoordinator()) // The ring.
        share()

        tabCoordinator.setFullScreenCoverCoordinator(nil) // Answered,
        tabCoordinator.setOverlayCoordinator(BlankFormCoordinator(), presentationMode: .fullScreen) // the call comes up.
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet covered the answered call")

        switch stepsAside {
        case .minimised: tabCoordinator.setOverlayPresentationMode(.minimized)
        case .ends: tabCoordinator.setOverlayCoordinator(nil)
        }
        try await expectOneShareSheet()
    }

    /// Answering takes the ring's cover down at once; the call screen comes up only after its room is looked up, up to
    /// a second or so later. The share waits through that gap, then for the call screen, or is let go if the open fails
    /// (review of 9268744f1d).
    @Test("A share waiting on the ring waits while the answered call's screen opens, and a failed open lets it go",
          arguments: [true, false])
    func shareWaitsWhileTheCallScreenOpens(opens: Bool) async throws {
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        let callRoomID = "!not-joined:matrix.org"
        let lookUp = AsyncStream<Void>.makeStream()
        let lookUpRoom = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            if identifier == callRoomID { for await _ in lookUp.stream { } } // A slow lookup.
            return await lookUpRoom?(identifier)
        }
        tabCoordinator.setFullScreenCoverCoordinator(BlankFormCoordinator()) // The ring,
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        share()
        tabCoordinator.setFullScreenCoverCoordinator(nil) // answered: its cover goes, the call screen is opening.

        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet showed before the call screen came up")

        guard opens else {
            lookUp.continuation.finish()
            try await expectOneShareSheet() // The room isn't joined: the open ends, the share shows.
            return
        }
        tabCoordinator.setOverlayCoordinator(BlankFormCoordinator(), presentationMode: .fullScreen) // The call screen.
        lookUp.continuation.finish()
        try await waitPastTheDismissalDelay() // The open is over, the screen stays full screen.
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet covered the answered call")

        tabCoordinator.setOverlayPresentationMode(.minimized)
        try await expectOneShareSheet()
    }

    @Test("A call brought back full screen within the delay holds the share again")
    func callExpandedWithinTheDelay() async throws {
        rootFlowCoordinator.keptModalDismissalDelay = .milliseconds(500) // The app's own: the test acts within it.
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        tabCoordinator.setOverlayCoordinator(BlankFormCoordinator(), presentationMode: .fullScreen)
        share()

        tabCoordinator.setOverlayPresentationMode(.minimized)
        try await Task.sleep(for: .milliseconds(200))
        tabCoordinator.setOverlayPresentationMode(.fullScreen) // Tapped back open before the share showed.

        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet covered the call brought back")

        tabCoordinator.setOverlayPresentationMode(.minimized)
        try await expectOneShareSheet()
    }

    @Test("A share while the call is in its bar shows at once")
    func shareWhileTheCallIsMinimised() throws {
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        tabCoordinator.setOverlayCoordinator(BlankFormCoordinator(), presentationMode: .minimized)

        share()

        let shareSheet = try #require(navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(shareSheet.rootCoordinator is RoomSelectionScreenCoordinator)
    }

    /// The delay after the last kept modal closes is counted from that close, not from an earlier one.
    @Test("A kept modal that opens and closes within the delay starts it again")
    func keptModalOpenedAndClosedWithinTheDelay() async throws {
        rootFlowCoordinator.keptModalDismissalDelay = .milliseconds(500) // The app's own: the test acts within it.
        try showAccountWithNothingOverItsTabs()
        let settingsStack = try #require(settingsStackCoordinator)
        settingsStack.setSheetCoordinator(Self.keptModal())
        share()

        settingsStack.setSheetCoordinator(nil) // 0 s: the first one closes.
        try await Task.sleep(for: .milliseconds(100))
        settingsStack.setSheetCoordinator(Self.keptModal()) // 0.1 s: another opens,
        try await Task.sleep(for: .milliseconds(100))
        settingsStack.setSheetCoordinator(nil) // 0.2 s: and closes. The share is due at 0.7 s.

        try await Task.sleep(for: .milliseconds(400))
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet came sooner than the delay after the last close")
        try await expectOneShareSheet()
    }

    @Test("A route while a share waits replaces it, as it replaces the share sheet")
    func routeDropsTheWaitingShare() async throws {
        try showAccountWithNothingOverItsTabs()
        let settingsStack = try #require(settingsStackCoordinator)
        settingsStack.setSheetCoordinator(Self.keptModal())
        share()
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferredRoom = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await deferredRoom.fulfill()
        settingsStack.setSheetCoordinator(nil)
        
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the replaced share showed")
    }
    
    @Test("The chat list's route while a share waits replaces it too")
    func roomListRouteDropsTheWaitingShare() async throws {
        try showAccountWithNothingOverItsTabs()
        let settingsStack = try #require(settingsStackCoordinator)
        settingsStack.setSheetCoordinator(Self.keptModal())
        share()
        
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        settingsStack.setSheetCoordinator(nil)
        
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the replaced share showed")
    }
    
    @Test("A share waiting for the shown account's modal is dropped when that account is removed")
    func removedAccountDropsTheWaitingShare() async throws {
        try showAccountWithNothingOverItsTabs()
        try #require(settingsStackCoordinator).setSheetCoordinator(Self.keptModal())
        share()
        
        let bob = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@bob:matrix.org"))))
        Self.settleOnboarding(of: bob)
        userSessionManager.activeSession = bob
        userSessionManager.sessionsPublisher = .init([bob])
        userSessionManager.sessionForClosure = { $0 == "@bob:matrix.org" ? bob : nil } // Alice's session is gone.
        let deferred = deferFulfillment(rootFlowCoordinator.actionsPublisher) { action in
            guard case .closeSecondaryWindows = action else { return false }
            return true
        }
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        try await deferred.fulfill()
        
        try await waitPastTheDismissalDelay()
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org", "the removal didn't switch")
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share showed over the next account")
    }
    
    /// Review of 03b6830f23: the watch on the first account's tabs outlived its share and held every later one.
    @Test("After a switch drops a waiting share, the next account's share waits for its own kept modal and shows")
    func switchThenShareOnTheNextAccount() async throws {
        let bob = makeBob()
        Self.settleOnboarding(of: bob)
        try showAccountWithNothingOverItsTabs()
        let aliceSettingsStack = try #require(settingsStackCoordinator)
        aliceSettingsStack.setSheetCoordinator(Self.keptModal())
        share()
        
        switchAccount(to: bob)
        try #require(rootFlowCoordinator.shownUserID == "@bob:matrix.org", "the switch didn't happen")
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the first account's share showed over the next one")
        
        try #require(tabCoordinator?.fullScreenCoverCoordinator == nil, "a cover is over the next account's tabs")
        let bobSettingsStack = try #require(settingsStackCoordinator)
        bobSettingsStack.setSheetCoordinator(Self.keptModal())
        share(text: "Bob's text")
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet didn't wait")
        
        bobSettingsStack.setSheetCoordinator(nil)
        try await expectOneShareSheet()
    }
    
    enum KeptModalPlace { case chatsSheet, chatsCover, settingsCover }
    enum CallStepsAside { case minimised, ends }
    
    private func share(text: String = "Important text") {
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: text)), animated: false)
    }
    
    /// Longer than the root waits for a dismissal before it presents: what would show by mistake has shown.
    private func waitPastTheDismissalDelay() async throws {
        try await Task.sleep(for: rootFlowCoordinator.keptModalDismissalDelay + .milliseconds(200))
    }
    
    /// The share sheet shows, and nothing presents another one after it.
    private func expectOneShareSheet() async throws {
        try await eventually { navigationRootCoordinator.sheetCoordinator != nil }
        let shareSheet = try #require(navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(shareSheet.rootCoordinator is RoomSelectionScreenCoordinator)
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator === shareSheet, "the share sheet was presented again")
    }
    
    /// Alice's tabs with onboarding done, so its cover (which a share now waits for) isn't over them.
    func showAccountWithNothingOverItsTabs() throws {
        Self.settleOnboarding(of: userSession)
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        try #require(tabCoordinator?.fullScreenCoverCoordinator == nil, "a cover is over the tabs")
    }
    
    static func settleOnboarding(of session: UserSessionMock) {
        session.userSettings.account.hasRunIdentityConfirmationOnboarding = true
        session.userSettings.app.hasRunNotificationPermissionsOnboarding = true
    }
    
    private var tabCoordinator: NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>? {
        navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>
    }
    
    private var settingsStackCoordinator: NavigationStackCoordinator? {
        tabCoordinator?.tabCoordinators.last as? NavigationStackCoordinator
    }
    
    /// A sheet showing a screen its person can't swipe away, like the recovery key's.
    private static func keptModal(pushed: Bool = false) -> NavigationStackCoordinator {
        let stack = NavigationStackCoordinator()
        if pushed {
            stack.setRootCoordinator(BlankFormCoordinator())
            stack.push(SwipeRefusingScreen())
        } else {
            stack.setRootCoordinator(SwipeRefusingScreen())
        }
        return stack
    }
}

// AGENT-PLATFORM (1.0.5, Brief 0088): the way back from the page that confirms a phone number.
extension RootFlowCoordinatorTests {
    @Test("A number confirmed for another account goes to that account, which comes on screen on its page")
    func confirmedNumberOfAnotherAccount() async throws {
        let bob = makeBob()
        Self.settleOnboarding(of: bob)
        let finished = CurrentValueSubject<[String], Never>([])
        userSession.contacts = Self.contacts(nonce: "alice", finished: finished)
        bob.contacts = Self.contacts(nonce: "bob", finished: finished)
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: bob) }
        try showAccountWithNothingOverItsTabs()
        
        let code = try #require(PhoneLinkCode(String(repeating: "a", count: 43)))
        rootFlowCoordinator.phoneLinkReturns.receive(.confirmed(code, nonce: "bob"))
        #expect(finished.value == ["bob"])
        try await eventually { settingsStackCoordinator?.stackCoordinators.last is PhoneNumberScreenCoordinator }
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(settingsStackCoordinator?.stackCoordinators.last is PhoneNumberScreenCoordinator)
        #expect(tabCoordinator?.selectedTab == .settings)
    }
    
    /// The code is sent all the same: only the switch would end the call.
    @Test("A number confirmed for another account during a call goes to that account, and the call stays")
    func confirmedNumberOfAnotherAccountDuringACall() async throws {
        let bob = makeBob()
        Self.settleOnboarding(of: bob)
        let finished = CurrentValueSubject<[String], Never>([])
        userSession.contacts = Self.contacts(nonce: "alice", finished: finished)
        bob.contacts = Self.contacts(nonce: "bob", finished: finished)
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: bob) }
        try showAccountWithNothingOverItsTabs()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        
        let code = try #require(PhoneLinkCode(String(repeating: "a", count: 43)))
        rootFlowCoordinator.phoneLinkReturns.receive(.confirmed(code, nonce: "bob"))
        #expect(finished.value == ["bob"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        #expect(userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title) == ["End the call to switch accounts."])
    }
    
    /// Anybody can make such a link, and a page in the browser can open it by itself.
    @Test("A link nobody here asked for is refused where the person is, under the share sheet too")
    func confirmedNumberNobodyAskedFor() async throws {
        let finished = CurrentValueSubject<[String], Never>([])
        let contacts = Self.contacts(nonce: "alice", finished: finished)
        (contacts.links as? PhoneLinkServiceMock)?.finishUnaskedRefusedClosure = { _, refused in
            finished.value.append("unasked")
            refused(.otherAccount)
            return true
        }
        userSession.contacts = contacts
        userSessionManager.userIDs = ["@alice:matrix.org"]
        try showAccountWithNothingOverItsTabs()
        share()
        let shareSheet = try #require(navigationRootCoordinator.sheetCoordinator)
        
        let code = try #require(PhoneLinkCode(String(repeating: "a", count: 43)))
        rootFlowCoordinator.phoneLinkReturns.receive(.confirmed(code, nonce: "somebody"))
        #expect(finished.value == ["unasked"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(navigationRootCoordinator.sheetCoordinator === shareSheet)
        #expect(tabCoordinator?.selectedTab == .chats)
        let said = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator)
        #expect(said.map(\.title) == ["This link was started on another account, so your number wasn't added. Start again in Settings → Phone number."])
        #expect(said.map(\.persistent) == [true], "2.5 seconds are too few for it")
    }
    
    private static func contacts(nonce: String, finished: CurrentValueSubject<[String], Never>) -> SpiralContacts {
        let contacts = SpiralContacts.mock(number: .missing(isReconfirmNeeded: false))
        let links = contacts.links as? PhoneLinkServiceMock
        links?.hasAskedForPageOfClosure = { $0 == nonce }
        links?.finishClosure = { _ in
            finished.value.append(nonce)
            return true
        }
        return contacts
    }
}

// AGENT-PLATFORM (1.0.5): a call wins over the root's share sheet, which sits above its ring and its screen; the share
// waits for the call and shows again once it steps aside (a check of fix/1.0.5-share-keeps-modal).
extension RootFlowCoordinatorTests {
    @Test("An in-app ring while the share sheet is up closes it and shows; the share shows again once the ring goes")
    func ringClosesTheShareSheet() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        share()
        try #require(navigationRootCoordinator.sheetCoordinator != nil, "the share sheet didn't show")
        
        ringActions.send(.startInAppRinging(roomID: callRoomID, callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true,
                                            rtcNotificationID: nil, receiverID: nil))
        try await eventually { tabCoordinator.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        
        #expect(tabCoordinator.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator, "the ring didn't show")
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet stayed over the ring")
        #expect(rootFlowCoordinator.shareSheetFlowCoordinator == nil)
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share showed again over the ring")
        
        ringActions.send(.stopInAppRinging(roomID: callRoomID)) // Unanswered.
        try await expectOneShareSheet()
    }
    
    @Test("A ring for another account leaves the share sheet")
    func ringForAnotherAccountLeavesTheShareSheet() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        try showAccountWithNothingOverItsTabs()
        share()
        let shareSheet = try #require(navigationRootCoordinator.sheetCoordinator)
        
        ringActions.send(.startInAppRinging(roomID: callRoomID, callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true,
                                            rtcNotificationID: nil, receiverID: "@bob:matrix.org"))
        try await Task.sleep(for: .milliseconds(500))
        
        #expect(navigationRootCoordinator.sheetCoordinator === shareSheet)
    }
    
    /// Answered from CallKit (the lock screen, a banner): the route comes first, the screen once the room is looked up.
    @Test("An answered call closes the share sheet; the share shows again once the call steps aside or ends",
          arguments: [CallStepsAside.minimised, .ends])
    func answeredCallClosesTheShareSheet(stepsAside: CallStepsAside) async throws {
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        share()
        try #require(navigationRootCoordinator.sheetCoordinator != nil, "the share sheet didn't show")
        
        let call = try await answerCall()
        
        #expect(tabCoordinator.overlayPresentationMode == .fullScreen)
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet covered the answered call")
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share showed again over the call")
        
        switch stepsAside {
        case .minimised: call.sendForTesting(.minimize)
        case .ends: call.sendForTesting(.dismiss)
        }
        try await expectOneShareSheet()
    }
    
    /// The floating window's restore button brings the call back full screen while the app shows the share sheet.
    @Test("A call brought back full screen closes the share sheet; the share shows again once the call steps aside")
    func callExpandedClosesTheShareSheet() async throws {
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        let call = try await answerCall()
        call.sendForTesting(.minimize)
        share()
        try #require(navigationRootCoordinator.sheetCoordinator != nil, "the share sheet didn't show over the call's bar")
        
        call.sendForTesting(.expand)
        
        #expect(tabCoordinator.overlayPresentationMode == .fullScreen)
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the call came full screen under the share sheet")
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share showed again over the call")
        
        call.sendForTesting(.minimize)
        try await expectOneShareSheet()
    }
    
    /// A share going out goes on when the sheet closes; offering it again after the call would send it twice
    /// (review of a4c8153e58). Text to several rooms is sent from the picker.
    @Test("Text already going out to several rooms isn't offered again after the call")
    func textGoingOutIsNotOfferedAgain() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        clientProxy.alternateRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded(.mockRooms)))
        try showAccountWithNothingOverItsTabs()
        clientProxy.roomForIdentifierClosure = { _ in
            try? await Task.sleep(for: .seconds(3)) // A slow send.
            return nil
        }
        share()
        let roomSelection = try shownRoomSelection()
        roomSelection.sendForTesting(.toggleRoom(roomID: "1"))
        roomSelection.sendForTesting(.toggleRoom(roomID: "2"))
        roomSelection.sendForTesting(.confirm)
        try #require(rootFlowCoordinator.shareSheetFlowCoordinator?.isSending == true, "the text isn't going out")
        
        try await ringAndDecline(ringActions)
        
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share going out was offered again")
    }
    
    /// Media goes out from its preview once Send is tapped; a preview still open sends nothing, as its preparation stops
    /// with the sheet, so that share is offered again.
    @Test("Media going out from its preview isn't offered again after the call; a preview not sent is",
          arguments: [true, false])
    func mediaGoingOutIsNotOfferedAgain(sendTapped: Bool) async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        clientProxy.alternateRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded(.mockRooms)))
        try showAccountWithNothingOverItsTabs()
        clientProxy.roomForIdentifierClosure = { .joined(Self.roomWithSlowSends(id: $0)) }
        let preview = try await previewSharedMedia()
        if sendTapped {
            preview.sendForTesting(.send)
            try await eventually { rootFlowCoordinator.shareSheetFlowCoordinator?.isSending == true }
            try #require(rootFlowCoordinator.shareSheetFlowCoordinator?.isSending == true, "the media isn't going out")
        } else {
            #expect(rootFlowCoordinator.shareSheetFlowCoordinator?.isSending == false, "an open preview counts as a send")
        }
        
        try await ringAndDecline(ringActions)
        
        if sendTapped {
            try await waitPastTheDismissalDelay()
            #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share going out was offered again")
        } else {
            try await expectOneShareSheet()
        }
    }
    
    /// The preview closes as its send ends; the picker finishes the share a main-actor hop later. A call in between used to
    /// offer media its rooms already had again.
    @Test("A call as the preview's send ends doesn't offer the media again; one no room got is offered again",
          arguments: [true, false])
    func mediaJustSentIsNotOfferedAgain(isSent: Bool) async throws {
        clientProxy.alternateRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded(.mockRooms)))
        try showAccountWithNothingOverItsTabs()
        clientProxy.roomForIdentifierClosure = { .joined(Self.room(id: $0, sends: isSent ? .success(()) : .failure(.sdkError(CancellationError())))) }
        let preview = try await previewSharedMedia()
        var isPickerFinished: Bool?
        // As the share sheet's flow takes the preview away, in the pass it learnt of the send's end. Not a second subscriber
        // of `preview.actions`: Combine calls those in no order, and one before the flow is a moment no call can come at.
        let shareStack = try #require(navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        withObservationTracking {
            _ = shareStack.sheetCoordinator
        } onChange: { [rootFlowCoordinator] in
            MainActor.assumeIsolated {
                isPickerFinished = rootFlowCoordinator.shareSheetFlowCoordinator == nil
                NotificationCenter.default.post(name: .callScreenWillCoverTheApp, object: rootFlowCoordinator.userSessionFlowCoordinator)
            }
        }
        
        preview.sendForTesting(.send)
        try await eventually { isPickerFinished != nil }
        
        #expect(isPickerFinished == false, "the call came after the picker finished the share: not the hop this checks")
        if isSent {
            try await waitPastTheDismissalDelay()
            #expect(navigationRootCoordinator.sheetCoordinator == nil, "the media sent was offered again")
        } else {
            try await expectOneShareSheet()
        }
    }
    
    /// Review of a4c8153e58: the call's route switches to its account, whose flow then takes the route.
    @Test("A call answered for another account closes the share sheet; the share shows again in that account")
    func answeredCallOfAnotherAccountReoffersTheShareThere() async throws {
        let bob = makeBob()
        Self.settleOnboarding(of: bob)
        userSessionManager.selectAccountUserIDAnimatedClosure = { _, _ in switchAccount(to: bob) }
        try showAccountWithNothingOverItsTabs()
        share()
        try #require(navigationRootCoordinator.sheetCoordinator != nil, "the share sheet didn't show")
        let bobClientProxy = try #require(bob.clientProxy as? ClientProxyMock)
        bobClientProxy.roomForIdentifierClosure = { .joined(Self.callableRoom(id: $0)) }
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: "@bob:matrix.org", awaitsRoom: false, animated: false)
        try await eventually { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet covered the answered call")
        let call = try #require(tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)
        call.sendForTesting(.minimize)
        try await expectOneShareSheet()
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
    }
    
    @Test("A parked call brought forward closes the share sheet")
    func parkedCallBroughtForwardClosesTheShareSheet() async throws {
        let callActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = callActions.eraseToAnyPublisher()
        try showAccountWithNothingOverItsTabs()
        let tabCoordinator = try #require(self.tabCoordinator)
        let secondRoomID = "!second-call:matrix.org"
        clientProxy.roomForIdentifierClosure = { .joined(Self.callableRoom(id: $0, joinHangs: true)) } // Both calls stay live.
        let ongoing = CurrentValueSubject<String?, Never>(callRoomID)
        let held = CurrentValueSubject<CallKitHeldCall?, Never>(nil)
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        callKitService.heldCallPublisher = held.asCurrentValuePublisher()
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        try await eventually { (tabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator)?.callRoomID == callRoomID }
        held.send(CallKitHeldCall(roomID: callRoomID, displayName: "Bob")) // A second call answered: the first one parks.
        ongoing.send(secondRoomID)
        rootFlowCoordinator.handleAppRoute(.call(roomID: secondRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        try await eventually { (tabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator)?.callRoomID == secondRoomID }
        let second = try #require(tabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator)
        second.sendForTesting(.minimize) // The second call to its bar.
        share()
        try #require(navigationRootCoordinator.sheetCoordinator != nil, "the share sheet didn't show over the call's bar")
        
        held.send(CallKitHeldCall(roomID: secondRoomID, displayName: "Carol"))
        ongoing.send(callRoomID)
        callActions.send(.activeCallChanged(roomID: callRoomID)) // The first call comes forward.
        try await eventually { (tabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator)?.callRoomID == callRoomID }
        
        #expect((tabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator)?.callRoomID == callRoomID, "the parked call didn't come forward")
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the parked call came forward under the share sheet")
    }
    
    @Test("A redial that asks first leaves the share sheet up until the person agrees")
    func shareStaysUnderACallsQuestion() async throws {
        try showAccountWithNothingOverItsTabs()
        let call = try await answerCall(joinHangs: true)
        call.sendForTesting(.minimize)
        let flow = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        let person = PersonAsked()
        flow.callStartQuestion = CallStartQuestion(liveCallRoomIDs: { [weak flow] in flow?.liveCallRoomIDs ?? [] },
                                                   callKitChanges: flow.callKitChanges,
                                                   ask: { await person.ask($0, $1, $2) },
                                                   takeAway: { })
        share()
        try #require(navigationRootCoordinator.sheetCoordinator != nil)
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: "!redialled:matrix.org", isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        try await eventually { person.answer != nil }
        #expect(navigationRootCoordinator.sheetCoordinator != nil)
        person.give(false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(navigationRootCoordinator.sheetCoordinator != nil)
        #expect((tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)?.callRoomID == call.callRoomID)
    }
    
    @Test("A share waiting for a kept modal still waits through a call's route, then shows once the call steps aside")
    func waitingShareSurvivesACallRoute() async throws {
        try showAccountWithNothingOverItsTabs()
        let settingsStack = try #require(settingsStackCoordinator)
        settingsStack.setSheetCoordinator(Self.keptModal())
        share()
        try #require(navigationRootCoordinator.sheetCoordinator == nil, "the share didn't wait")
        
        let call = try await answerCall()
        settingsStack.setSheetCoordinator(nil)
        try await waitPastTheDismissalDelay()
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share showed over the call")
        
        call.sendForTesting(.minimize)
        try await expectOneShareSheet()
    }
    
    @Test("A call route to a room that isn't joined shows the share again")
    func callToARoomNotJoinedShowsTheShareAgain() async throws {
        try showAccountWithNothingOverItsTabs()
        share()
        try #require(navigationRootCoordinator.sheetCoordinator != nil, "the share sheet didn't show")
        clientProxy.roomForIdentifierClosure = { _ in nil }
        
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the call's route didn't close the share sheet")
        try await expectOneShareSheet()
    }
    
    private func shownRoomSelection() throws -> RoomSelectionScreenCoordinator {
        let shareStack = try #require(navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator, "the share sheet didn't show")
        return try #require(shareStack.rootCoordinator as? RoomSelectionScreenCoordinator)
    }
    
    /// A picture shared to one room, its preview up.
    private func previewSharedMedia() async throws -> MediaUploadPreviewScreenCoordinator {
        let image = try #require(Bundle(for: SwipeRefusingScreen.self).url(forResource: "test_animated_image.gif", withExtension: nil))
        rootFlowCoordinator.handleAppRoute(.share(.mediaFiles(roomID: nil, mediaFiles: [.init(url: image, suggestedName: nil)])), animated: false)
        let roomSelection = try shownRoomSelection()
        roomSelection.sendForTesting(.toggleRoom(roomID: "1"))
        roomSelection.sendForTesting(.confirm)
        let shareStack = try #require(navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        try await eventually { shareStack.sheetCoordinator is MediaUploadPreviewScreenCoordinator }
        return try #require(shareStack.sheetCoordinator as? MediaUploadPreviewScreenCoordinator)
    }
    
    /// An in-app ring comes over the app, closing the share sheet, and is declined.
    private func ringAndDecline(_ ringActions: PassthroughSubject<CallKitServiceAction, Never>) async throws {
        ringActions.send(.startInAppRinging(roomID: callRoomID, callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true,
                                            rtcNotificationID: nil, receiverID: nil))
        try await eventually { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        #expect(navigationRootCoordinator.sheetCoordinator == nil, "the share sheet stayed over the ring")
        ringActions.send(.stopInAppRinging(roomID: callRoomID))
    }
    
    /// A room whose timeline takes a while to send anything.
    private static func roomWithSlowSends(id: String) -> JoinedRoomProxyMock {
        room(id: id, sends: .success(()), after: .seconds(5))
    }
    
    private static func room(id: String, sends result: Result<Void, TimelineProxyError>, after delay: Duration = .zero) -> JoinedRoomProxyMock {
        let send = {
            try? await Task.sleep(for: delay)
            return result
        }
        let roomProxy = JoinedRoomProxyMock(.init(id: id, name: "Room \(id)"))
        let timeline = TimelineProxyMock(.init())
        timeline.sendImageUrlThumbnailURLImageInfoCaptionRequestHandleClosure = { _, _, _, _, _ in await send() }
        timeline.sendFileUrlFileInfoCaptionRequestHandleClosure = { _, _, _, _ in await send() }
        timeline.sendGalleryItemInfosCaptionInReplyToEventIDClosure = { _, _, _ in await send() }
        roomProxy.timeline = timeline
        return roomProxy
    }
    
    private var callRoomID: String {
        "!call:matrix.org"
    }
    
    /// A call answered in CallKit for the shown account, its screen up full screen.
    private func answerCall(joinHangs: Bool = false) async throws -> NativeCallScreenCoordinator {
        callKitService.ongoingCallRoomIDPublisher = .init(.init(callRoomID))
        clientProxy.roomForIdentifierClosure = { .joined(Self.callableRoom(id: $0, joinHangs: joinHangs)) }
        rootFlowCoordinator.handleAppRoute(.call(roomID: callRoomID, isVoiceCall: true), userID: nil, awaitsRoom: false, animated: false)
        try await eventually { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        return try #require(tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)
    }
    
    private static func callableRoom(id: String, joinHangs: Bool = false) -> JoinedRoomProxyMock {
        let roomProxy = JoinedRoomProxyMock(.init(id: id, name: "Room \(id)", hasOngoingCall: true))
        roomProxy.subscribeToCallDeclineEventsRtcNotificationEventIDListenerReturnValue = .success(TaskHandleSDKMock())
        let rtcSession = MatrixRTCSessionMock()
        rtcSession.underlyingOwnIdentity = "@alice:matrix.org:DEVICE"
        rtcSession.underlyingUpdates = Empty().eraseToAnyPublisher()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .success(())
        if joinHangs {
            rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
                try? await Task.sleep(for: .seconds(30)) // Still joining: the call is live, not ended.
                return .success(())
            }
        }
        rtcSession.setMediaReturnValue = .success(())
        rtcSession.transportCredentialsReturnValue = .failure(.roomInvalid)
        rtcSession.leaveReturnValue = .success(())
        rtcSession.membershipsReturnValue = .success([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")])
        roomProxy.matrixRTCSessionReturnValue = .success(rtcSession)
        return roomProxy
    }
}

// AGENT-PLATFORM (1.0.5, Q9): Element X 26.12.3's account choice for a link from outside, on Spiral's root.
extension RootFlowCoordinatorTests {
    // MARK: Links from outside with several accounts
    
    private static let linkRoomID = "!linked:matrix.org"
    
    /// Alice is shown and Bob signed in beside her. Bob has the linked room joined when `bobHasJoined`, Alice when
    /// `aliceHasJoined`; Bob is still restoring when `bobIsRestoring` (`restore()` makes him live). A switch shows the
    /// account selected, as the manager does.
    private func signInBob(hasJoined bobHasJoined: Bool,
                           aliceHasJoined: Bool = false,
                           isRestoring bobIsRestoring: Bool = false) throws -> (bob: UserSessionMock, restore: () -> Void) {
        let bob = makeBob()
        let bobProxy = try #require(bob.clientProxy as? ClientProxyMock)
        bobProxy.hasJoinedRoomClosure = { bobHasJoined && $0 == Self.linkRoomID }
        // The room isn't in Bob's list, so his flow asks for its preview; private, it shows nothing.
        bobProxy.roomPreviewForIdentifierViaReturnValue = .failure(.roomPreviewIsPrivate)
        let aliceRoomID = roomID
        clientProxy.hasJoinedRoomClosure = { $0 == aliceRoomID || (aliceHasJoined && $0 == Self.linkRoomID) }
        
        let sessions = CurrentValueSubject<[UserSessionProtocol], Never>(bobIsRestoring ? [userSession] : [userSession, bob])
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        userSessionManager.sessionsPublisher = sessions.asCurrentValuePublisher()
        let aliceSession = userSession
        userSessionManager.sessionForClosure = { userID in
            switch userID {
            case "@alice:matrix.org": aliceSession
            case "@bob:matrix.org": sessions.value.contains { $0.clientProxy.userID == "@bob:matrix.org" } ? bob : nil
            default: nil
            }
        }
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManager, userSessionManagerCallbacks] userID, _ in
            userSessionManager.activeSession = userID == "@bob:matrix.org" ? bob : aliceSession
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false))
        }
        try showAccountWithNothingOverItsTabs()
        return (bob, { sessions.send([aliceSession, bob]) })
    }
    
    private var permalinkSheet: PermalinkAccountSelectionScreenCoordinator? {
        (navigationRootCoordinator.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator as? PermalinkAccountSelectionScreenCoordinator
    }
    
    private func openLink(_ appRoute: AppRoute? = nil) {
        rootFlowCoordinator.handleAppRoute(appRoute ?? .room(roomID: Self.linkRoomID, via: []), animated: false)
    }
    
    /// A link's lookup that will never answer by itself: Bob is restoring and the bound is far off.
    private func lookUpWhileBobRestores(bobHasJoined: Bool = true) throws -> () -> Void {
        let (_, restoreBob) = try signInBob(hasJoined: bobHasJoined, isRestoring: true)
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(30)) }
        openLink()
        #expect(rootFlowCoordinator.isFindingPermalinkAccount, "the link isn't being looked up")
        return restoreBob
    }
    
    /// Nothing more happens for a while: no switch, no sheet.
    private func expectNothingHappens() async throws {
        try await Task.sleep(for: .milliseconds(300))
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(permalinkSheet == nil)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
    }
    
    private func coverWithACall() throws -> NavigationStackCoordinator {
        let flow = try #require(rootFlowCoordinator.userSessionFlowCoordinator)
        NotificationCenter.default.post(name: .callScreenWillCoverTheApp, object: flow)
        let settingsStack = try #require(settingsStackCoordinator)
        let call = Self.keptModal() // Stands in for the call's screen, which a sheet on the root would close.
        settingsStack.setSheetCoordinator(call)
        return settingsStack
    }
    
    @Test("A link from outside opens in the other account when only it has the room joined")
    func linkOpensInTheAccountThatHasItsRoom() async throws {
        _ = try signInBob(hasJoined: true)
        
        openLink()
        
        try await eventually { rootFlowCoordinator.shownUserID == "@bob:matrix.org" }
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedArguments?.userID == "@bob:matrix.org")
        #expect(permalinkSheet == nil)
        #expect(rootFlowCoordinator.permalinkIndicatorID == nil)
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount)
    }
    
    @Test("A link from outside that the account shown has opens there, with no switch and no sheet")
    func linkTheShownAccountHasOpensThere() async throws {
        _ = try signInBob(hasJoined: true, aliceHasJoined: true)
        
        openLink()
        
        try await eventually { !rootFlowCoordinator.isFindingPermalinkAccount }
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount)
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(permalinkSheet == nil)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
    }
    
    @Test("A link from outside that no account has joined asks which account, over the account shown")
    func linkNoAccountHasAsksWhich() async throws {
        _ = try signInBob(hasJoined: false)
        
        openLink()
        
        try await eventually { permalinkSheet != nil }
        #expect(permalinkSheet != nil, "no «Choose account» sheet")
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(rootFlowCoordinator.permalinkIndicatorID == nil)
    }
    
    @Test("An alias is resolved once, by the account shown, and each account checked against its room on the phone")
    func aliasResolvedOnceByTheShownAccount() async throws {
        let (bob, _) = try signInBob(hasJoined: true)
        let bobProxy = try #require(bob.clientProxy as? ClientProxyMock)
        clientProxy.resolveRoomAliasReturnValue = .success(.init(roomId: Self.linkRoomID, servers: ["matrix.org"]))
        
        openLink(.roomAlias("#linked:matrix.org"))
        
        try await eventually { rootFlowCoordinator.shownUserID == "@bob:matrix.org" }
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(clientProxy.resolveRoomAliasCallsCount == 1)
        #expect(!bobProxy.resolveRoomAliasCalled, "Bob's server learnt of the alias before any tap")
    }
    
    @Test("The account chosen on the sheet opens the link: another one is switched to, and the sheet closes")
    func choosingAnAccountOpensTheLinkThere() async throws {
        _ = try signInBob(hasJoined: false)
        let link = AppRoute.room(roomID: Self.linkRoomID, via: [])
        openLink(link)
        try await eventually { permalinkSheet != nil }
        try #require(permalinkSheet != nil)
        
        rootFlowCoordinator.handlePermalinkAccountSelectionAction(.confirm(userID: "@bob:matrix.org"), appRoute: link, animated: false)
        
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        #expect(rootFlowCoordinator.permalinkAccountSelectionCoordinator == nil)
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
    }
    
    @Test("The sheet presents over the open room, and Cancel leaves it open and the account shown")
    func cancellingTheSheetKeepsTheOpenRoom() async throws {
        _ = try signInBob(hasJoined: false)
        rootFlowCoordinator.handleAppRoute(.childRoom(roomID: roomID, via: []), animated: false)
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let roomOpened = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await roomOpened.fulfill()
        let room = (splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator
        try #require(room is RoomScreenCoordinator)
        
        let link = AppRoute.userProfile(userID: "@carol:matrix.org")
        openLink(link)
        try await eventually { permalinkSheet != nil }
        try #require(permalinkSheet != nil)
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator === room, "the sheet closed the room")
        
        rootFlowCoordinator.handlePermalinkAccountSelectionAction(.cancel, appRoute: link, animated: false)
        
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator === room)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
    }
    
    @Test("A sheet swiped away is forgotten, its link dropped")
    func swipingTheSheetAwayForgetsIt() async throws {
        _ = try signInBob(hasJoined: false)
        openLink()
        try await eventually { permalinkSheet != nil }
        try #require(permalinkSheet != nil)
        
        navigationRootCoordinator.setSheetCoordinator(nil) // As the swipe does.
        
        #expect(rootFlowCoordinator.permalinkAccountSelectionCoordinator == nil)
        try await expectNothingHappens()
    }
    
    @Test("A newer route closes the sheet, its link dropped")
    func aNewerRouteClosesTheSheet() async throws {
        _ = try signInBob(hasJoined: false)
        openLink()
        try await eventually { permalinkSheet != nil }
        try #require(permalinkSheet != nil)
        
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        #expect(rootFlowCoordinator.permalinkAccountSelectionCoordinator == nil)
    }
    
    @Test("A newer route drops a link still waiting for an account to restore")
    func aNewerRouteDropsALinkStillResolving() async throws {
        let restoreBob = try lookUpWhileBobRestores()
        
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount)
        restoreBob()
        
        try await expectNothingHappens()
    }
    
    @Test("A second link replaces one still finding its account, and only the second is acted on")
    func aSecondLinkReplacesOneStillResolving() async throws {
        let restoreBob = try lookUpWhileBobRestores() // The first link's room is Bob's.
        
        openLink(.userProfile(userID: "@carol:matrix.org")) // No account has a chat with Carol.
        restoreBob()
        
        try await eventually { permalinkSheet != nil }
        #expect(permalinkSheet != nil, "the second link didn't ask")
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "the first link switched to Bob")
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
    }
    
    @Test("Switching account while a link finds its account drops it")
    func anAccountSwitchDropsALinkStillResolving() async throws {
        let restoreBob = try lookUpWhileBobRestores()
        
        userSessionManagerCallbacks.send(.didSelectAccount(userID: "@alice:matrix.org", animated: false))
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount)
        restoreBob()
        
        try await expectNothingHappens()
    }
    
    // AGENT-PLATFORM (1.0.5, hardening): an account signing out drops only a link that needs it.
    @Test("An account signing out while a link waits for its restore isn't opened in; the link goes on and asks")
    func aSignOutOfTheAccountAwaitedKeepsTheLink() async throws {
        let restoreBob = try lookUpWhileBobRestores()
        try await eventually { rootFlowCoordinator.permalinkIndicatorID != nil } // Waiting for Bob's restore.
        
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@bob:matrix.org"))
        #expect(rootFlowCoordinator.isFindingPermalinkAccount, "the link was dropped")
        restoreBob()
        
        try await eventually { permalinkSheet != nil }
        #expect(permalinkSheet != nil, "the link didn't ask")
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "the link opened in the account signing out")
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
    }
    
    @Test("Another account signing out leaves a link finding its account, which opens where it was found")
    func aSignOutOfAnotherAccountKeepsTheLink() async throws {
        let restoreBob = try lookUpWhileBobRestores()
        try await eventually { rootFlowCoordinator.permalinkIndicatorID != nil }
        
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@carol:matrix.org"))
        #expect(rootFlowCoordinator.isFindingPermalinkAccount, "the link was dropped")
        restoreBob()
        
        try await eventually { rootFlowCoordinator.shownUserID == "@bob:matrix.org" }
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
    }
    
    @Test("A link found in an account that then signs out is dropped")
    func aSignOutOfTheAccountFoundDropsTheLink() async throws {
        let restoreBob = try lookUpWhileBobRestores() // Bob has the room.
        try await eventually { rootFlowCoordinator.permalinkIndicatorID != nil }
        let settingsStack = try #require(settingsStackCoordinator)
        settingsStack.setSheetCoordinator(Self.keptModal()) // Up as the lookup finds Bob: the link waits for it.
        restoreBob()
        try await Task.sleep(for: .milliseconds(200))
        try #require(rootFlowCoordinator.isFindingPermalinkAccount)
        try #require(!userSessionManager.selectAccountUserIDAnimatedCalled)
        
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@bob:matrix.org"))
        
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount)
        settingsStack.setSheetCoordinator(nil)
        try await expectNothingHappens()
    }
    
    @Test("An account that isn't shown signing out leaves the sheet up, which stops offering it at once")
    func aSignOutOfAnotherAccountLeavesTheSheet() async throws {
        _ = try signInBob(hasJoined: false)
        openLink()
        try await eventually { permalinkSheet != nil }
        let sheet = try #require(permalinkSheet)
        #expect(try offeredAccounts(on: sheet) == ["@alice:matrix.org", "@bob:matrix.org"])
        
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@bob:matrix.org"))
        
        #expect(permalinkSheet === sheet)
        #expect(rootFlowCoordinator.permalinkAccountSelectionCoordinator === sheet)
        #expect(try offeredAccounts(on: sheet) == ["@alice:matrix.org"], "the sheet still offers the account signing out")
    }
    
    /// The account the sheet would open the link in, then the others it offers.
    private func offeredAccounts(on sheet: PermalinkAccountSelectionScreenCoordinator) throws -> [String] {
        let viewModel = try #require(Mirror(reflecting: sheet).descendant("viewModel") as? PermalinkAccountSelectionScreenViewModel)
        let state = viewModel.context.viewState
        return [state.selectedUserSession.userID] + state.otherUserSessions.map(\.userID)
    }
    
    @Test("The shown account signed out remotely closes the sheet, and its notice waits for the sheet's dismissal")
    func aRemoteLogoutOfTheShownAccountClosesTheSheetBeforeTheNotice() async throws {
        let (bob, _) = try signInBob(hasJoined: false)
        Self.settleOnboarding(of: bob)
        openLink()
        try await eventually { permalinkSheet != nil }
        try #require(permalinkSheet != nil)
        
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        #expect(rootFlowCoordinator.permalinkAccountSelectionCoordinator == nil)
        userSessionManager.activeSession = bob
        userSessionManager.userIDs = ["@bob:matrix.org"]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: Self.remoteLogout("@alice:matrix.org")))
        
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(remoteLogoutScreenCoordinator == nil, "the notice presented while the closed sheet was still going")
        #expect(rootFlowCoordinator.remoteLogoutsWaiting.map(\.userID) == ["@alice:matrix.org"])
        try await expectRemoteLogoutScreen(of: "@alice:matrix.org")
    }
    
    @Test("The shown account signed out remotely closes the share sheet, and its notice waits for the sheet's dismissal")
    func aRemoteLogoutOfTheShownAccountClosesTheShareSheetBeforeTheNotice() async throws {
        let bob = makeBob()
        Self.settleOnboarding(of: bob)
        try showAccountWithNothingOverItsTabs()
        rootFlowCoordinator.handleAppRoute(.share(.text(roomID: nil, text: "Important text")), animated: false)
        try #require(rootFlowCoordinator.shareSheetFlowCoordinator != nil, "the share sheet didn't show")
        
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        #expect(navigationRootCoordinator.sheetCoordinator == nil)
        userSessionManager.activeSession = bob
        userSessionManager.userIDs = ["@bob:matrix.org"]
        userSessionManager.sessionsPublisher = .init([bob])
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: Self.remoteLogout("@alice:matrix.org")))
        
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(remoteLogoutScreenCoordinator == nil, "the notice presented while the closed share sheet was still going")
        try await expectRemoteLogoutScreen(of: "@alice:matrix.org")
    }
    
    @Test("An account signing out is neither opened in nor, once chosen, switched to")
    func anAccountSigningOutIsSkipped() async throws {
        _ = try signInBob(hasJoined: true) // Only Bob has the room, and he signs out.
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: "@bob:matrix.org"))
        let link = AppRoute.room(roomID: Self.linkRoomID, via: [])
        
        openLink(link)
        
        try await eventually { permalinkSheet != nil }
        #expect(permalinkSheet != nil, "the link didn't ask")
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "the link opened in the account signing out")
        rootFlowCoordinator.handlePermalinkAccountSelectionAction(.confirm(userID: "@bob:matrix.org"), appRoute: link, animated: false)
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
    }
    
    @Test("A link while a modal is kept over the tabs waits for it, then asks")
    func aLinkWaitsForAKeptModal() async throws {
        _ = try signInBob(hasJoined: false)
        let settingsStack = try #require(settingsStackCoordinator)
        let keptModal = Self.keptModal()
        settingsStack.setSheetCoordinator(keptModal)
        
        openLink()
        
        try await expectNothingHappens()
        #expect(settingsStack.sheetCoordinator === keptModal, "the link closed the kept modal")
        #expect(rootFlowCoordinator.isFindingPermalinkAccount, "the link was dropped")
        
        settingsStack.setSheetCoordinator(nil) // The person finishes, or cancels.
        
        try await eventually { permalinkSheet != nil }
        #expect(permalinkSheet != nil, "the link didn't ask once the modal closed")
    }
    
    @Test("A call covering the app closes the sheet, which comes back once the call steps aside")
    func theSheetWaitsForACall() async throws {
        _ = try signInBob(hasJoined: false)
        openLink()
        try await eventually { permalinkSheet != nil }
        try #require(permalinkSheet != nil)
        
        let settingsStack = try coverWithACall()
        
        #expect(permalinkSheet == nil, "the sheet stayed over the call")
        try await expectNothingHappens()
        
        settingsStack.setSheetCoordinator(nil) // The call goes to its bar.
        
        try await eventually { permalinkSheet != nil }
        #expect(permalinkSheet != nil, "the link was lost to the call")
    }
    
    @Test("A link finding its account while a call covers the app waits for the call before it switches")
    func aLookupWaitsForACall() async throws {
        let restoreBob = try lookUpWhileBobRestores()
        let settingsStack = try coverWithACall()
        
        restoreBob()
        try await expectNothingHappens()
        
        settingsStack.setSheetCoordinator(nil)
        
        try await eventually { rootFlowCoordinator.shownUserID == "@bob:matrix.org" }
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
    }
    
    @Test("A link kept through Add account waits for the new account's onboarding before it switches")
    func aLinkKeptThroughAddAccountWaitsForOnboarding() async throws {
        clientProxy.hasJoinedRoomClosure = { $0 == Self.linkRoomID } // Only Alice has the room.
        startAddingAccount()
        openLink()
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org"))))
        let aliceSession = userSession
        let sessions = CurrentValueSubject<[UserSessionProtocol], Never>([aliceSession])
        userSessionManager.sessionsPublisher = sessions.asCurrentValuePublisher()
        userSessionManager.addNewSessionClosure = { [userSessionManager] session in
            userSessionManager.activeSession = session
            userSessionManager.userIDs = ["@carol:matrix.org", "@alice:matrix.org"]
            sessions.send([session, aliceSession])
        }
        userSessionManager.sessionForClosure = { userID in userID == "@alice:matrix.org" ? aliceSession : carol }
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManager, userSessionManagerCallbacks] userID, _ in
            userSessionManager.activeSession = userID == "@alice:matrix.org" ? aliceSession : carol
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false))
        }
        
        rootFlowCoordinator.handleAuthenticationFlowAction(.signInComplete(userSession: carol))
        
        #expect(rootFlowCoordinator.shownUserID == "@carol:matrix.org")
        let onboarding = try #require(tabCoordinator?.fullScreenCoverCoordinator, "no onboarding over the new account")
        try await Task.sleep(for: .milliseconds(300))
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "the link pulled the person out of onboarding")
        #expect(tabCoordinator?.fullScreenCoverCoordinator === onboarding)
        #expect(rootFlowCoordinator.isFindingPermalinkAccount, "the link was dropped")
        
        tabCoordinator?.setFullScreenCoverCoordinator(nil) // Onboarding ends.
        
        try await eventually { rootFlowCoordinator.shownUserID == "@alice:matrix.org" }
        #expect(rootFlowCoordinator.shownUserID == "@alice:matrix.org")
    }
    
    @Test("A restore that lands after the lookup's limit changes nothing: the link opened in the account shown")
    func aRestoreAfterTheLimitChangesNothing() async throws {
        let (_, restoreBob) = try signInBob(hasJoined: true, isRestoring: true)
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .milliseconds(200)) }
        
        openLink()
        
        try await eventually { !rootFlowCoordinator.isFindingPermalinkAccount }
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount, "the lookup outlived its limit")
        #expect(rootFlowCoordinator.permalinkIndicatorID == nil)
        restoreBob()
        try await expectNothingHappens()
    }
    
    @Test("An account still restoring, first in order, doesn't hold up a live one that has the room")
    func aRestoringAccountDoesntBlockALiveOne() async throws {
        _ = try signInBob(hasJoined: false, isRestoring: true)
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(30)) }
        let carolProxy = ClientProxyMock(.init(userID: "@carol:matrix.org"))
        carolProxy.hasJoinedRoomClosure = { $0 == Self.linkRoomID }
        carolProxy.roomPreviewForIdentifierViaReturnValue = .failure(.roomPreviewIsPrivate)
        let carol = UserSessionMock(.init(clientProxy: carolProxy))
        let aliceSession = userSession
        userSessionManager.userIDs = ["@bob:matrix.org", "@carol:matrix.org", "@alice:matrix.org"]
        userSessionManager.sessionsPublisher = .init([aliceSession, carol]) // Bob is still restoring.
        userSessionManager.sessionForClosure = { userID in
            switch userID {
            case "@alice:matrix.org": aliceSession
            case "@carol:matrix.org": carol
            default: nil
            }
        }
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManager, userSessionManagerCallbacks] userID, _ in
            userSessionManager.activeSession = userID == "@carol:matrix.org" ? carol : aliceSession
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false))
        }
        
        openLink()
        
        try await eventually { rootFlowCoordinator.shownUserID == "@carol:matrix.org" }
        #expect(rootFlowCoordinator.shownUserID == "@carol:matrix.org", "the link waited for Bob before Carol")
    }
    
    @Test("An alias the account shown doesn't resolve within the limit opens there, and nothing happens later")
    func anAliasTimeoutOpensInTheShownAccount() async throws {
        _ = try signInBob(hasJoined: true)
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .milliseconds(200)) }
        let resolution = AsyncStream<Void>.makeStream()
        clientProxy.resolveRoomAliasClosure = { _ in
            for await _ in resolution.stream { }
            return .success(.init(roomId: Self.linkRoomID, servers: []))
        }
        
        openLink(.roomAlias("#linked:matrix.org"))
        
        try await eventually { !rootFlowCoordinator.isFindingPermalinkAccount }
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount, "the lookup outlived its limit")
        resolution.continuation.finish() // The alias answers late.
        try await expectNothingHappens()
    }
    
    @Test("An alias link dropped by a route in the next pass leaves no loading indicator behind")
    func aRouteRightAfterAnAliasLinkLeavesNoIndicator() async throws {
        try await openAliasLinkThenDrop { rootFlowCoordinator.handleAppRoute(.roomList, animated: false) }
    }
    
    @Test("An alias link dropped by an account switch in the next pass leaves no loading indicator behind")
    func anAccountSwitchRightAfterAnAliasLinkLeavesNoIndicator() async throws {
        try await openAliasLinkThenDrop {
            userSessionManagerCallbacks.send(.didSelectAccount(userID: "@alice:matrix.org", animated: false))
        }
    }
    
    /// The drop comes after the lookup has started, before the search it queued has run.
    private func openAliasLinkThenDrop(_ drop: () -> Void) async throws {
        _ = try signInBob(hasJoined: true)
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(30)) }
        clientProxy.resolveRoomAliasClosure = { _ in
            try? await Task.sleep(for: .seconds(1))
            return .success(.init(roomId: Self.linkRoomID, servers: []))
        }
        openLink(.roomAlias("#linked:matrix.org"))
        await Task.yield() // The lookup's task runs and queues its search.
        
        drop()
        
        try await Task.sleep(for: .milliseconds(300))
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount)
        #expect(rootFlowCoordinator.permalinkIndicatorID == nil, "an indicator no one retracts blocks every tap")
    }
    
    @Test("A call's ring takes the lookup's indicator down, and it doesn't come back over the ring")
    func theIndicatorDoesntComeBackOverACall() async throws {
        _ = try signInBob(hasJoined: true, isRestoring: true)
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(30)) }
        clientProxy.resolveRoomAliasClosure = { _ in
            try? await Task.sleep(for: .milliseconds(100))
            return .success(.init(roomId: Self.linkRoomID, servers: []))
        }
        openLink(.roomAlias("#linked:matrix.org"))
        try await eventually { rootFlowCoordinator.permalinkIndicatorID != nil }
        #expect(rootFlowCoordinator.permalinkIndicatorID != nil, "the alias lookup showed no indicator")
        
        _ = try coverWithACall()
        #expect(rootFlowCoordinator.permalinkIndicatorID == nil)
        try await Task.sleep(for: .milliseconds(400)) // The alias resolves; Bob is still restoring.
        
        #expect(rootFlowCoordinator.isFindingPermalinkAccount, "the lookup should go on under the call")
        #expect(rootFlowCoordinator.permalinkIndicatorID == nil, "the indicator came back over the ring")
    }
    
    @Test("A link waits while the remote logout notice is up, and asks once it closes")
    func aLinkWaitsForTheRemoteLogoutNotice() async throws {
        _ = try signInBob(hasJoined: false) // No account has the room: the link asks.
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@carol:matrix.org", error: Self.remoteLogout("@carol:matrix.org")))
        #expect(remoteLogoutScreenCoordinator != nil)
        
        openLink()
        try await expectNothingHappens()
        #expect(remoteLogoutScreenCoordinator != nil, "the link closed the notice")
        
        navigationRootCoordinator.setFullScreenCoverCoordinator(nil) // OK on the notice.
        
        try await eventually { permalinkSheet != nil }
        #expect(permalinkSheet != nil)
    }
    
    @Test("The remote logout notice takes down a lookup's indicator, which would block its buttons")
    func theRemoteLogoutNoticeTakesDownTheIndicator() async throws {
        _ = try lookUpWhileBobRestores()
        try await eventually { rootFlowCoordinator.permalinkIndicatorID != nil }
        
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@carol:matrix.org", error: Self.remoteLogout("@carol:matrix.org")))
        
        #expect(remoteLogoutScreenCoordinator != nil)
        #expect(rootFlowCoordinator.permalinkIndicatorID == nil)
        #expect(rootFlowCoordinator.isFindingPermalinkAccount)
    }
    
    // AGENT-PLATFORM (1.0.5, hardening): a link and the remote logout notice, one after the other.
    @Test("A lookup that finishes under the notice acts once, after the notice closes")
    func aLookupFinishingUnderTheNoticeActsOnceAfterIt() async throws {
        let restoreBob = try lookUpWhileBobRestores()
        try await eventually { rootFlowCoordinator.permalinkIndicatorID != nil } // The lookup runs.
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@carol:matrix.org", error: Self.remoteLogout("@carol:matrix.org")))
        try #require(remoteLogoutScreenCoordinator != nil)
        
        restoreBob() // Bob has the room: the lookup finds him under the notice.
        try await expectNothingHappens()
        #expect(remoteLogoutScreenCoordinator != nil, "the link closed the notice")
        #expect(rootFlowCoordinator.isFindingPermalinkAccount, "the link was dropped")
        
        navigationRootCoordinator.setFullScreenCoverCoordinator(nil) // OK on the notice.
        
        try await eventually { rootFlowCoordinator.shownUserID == "@bob:matrix.org" }
        try await Task.sleep(for: .seconds(1))
        #expect(rootFlowCoordinator.shownUserID == "@bob:matrix.org")
        #expect(userSessionManager.selectAccountUserIDAnimatedCallsCount == 1)
        #expect(permalinkSheet == nil)
    }
    
    @Test("A lookup reaching its limit under the notice opens in the account shown once the notice closes")
    func aLookupLimitUnderTheNoticeOpensInTheShownAccount() async throws {
        let (_, restoreBob) = try signInBob(hasJoined: true, isRestoring: true)
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .milliseconds(200)) }
        openLink()
        try await eventually { rootFlowCoordinator.permalinkIndicatorID != nil } // The lookup runs, its limit counting.
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@carol:matrix.org", error: Self.remoteLogout("@carol:matrix.org")))
        try #require(remoteLogoutScreenCoordinator != nil)
        
        try await Task.sleep(for: .milliseconds(400)) // The limit passes under the notice.
        #expect(rootFlowCoordinator.isFindingPermalinkAccount, "the link didn't wait for the notice")
        #expect(!clientProxy.roomForIdentifierReceivedInvocations.contains(Self.linkRoomID), "the link opened under the notice")
        
        navigationRootCoordinator.setFullScreenCoverCoordinator(nil)
        
        try await eventually { clientProxy.roomForIdentifierReceivedInvocations.contains(Self.linkRoomID) }
        #expect(clientProxy.roomForIdentifierReceivedInvocations.contains(Self.linkRoomID), "the link didn't open in the account shown")
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount)
        restoreBob() // Too late: nothing more happens.
        try await expectNothingHappens()
    }
    
    @Test("A call with the notice up and a link waiting: neither comes over the call, then the notice and the link in turn")
    func aCallWithTheNoticeAndALinkWaiting() async throws {
        _ = try signInBob(hasJoined: false) // No account has the room: the link asks.
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: "@carol:matrix.org", error: Self.remoteLogout("@carol:matrix.org")))
        try #require(remoteLogoutScreenCoordinator != nil)
        openLink()
        
        let settingsStack = try coverWithACall()
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil, "the notice stayed over the call")
        try await Task.sleep(for: .seconds(1))
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil, "the notice came back over the call")
        #expect(permalinkSheet == nil, "the link asked over the call")
        #expect(rootFlowCoordinator.isFindingPermalinkAccount, "the link was lost to the call")
        
        settingsStack.setSheetCoordinator(nil) // The call goes to its bar.
        
        let notice = try await expectRemoteLogoutScreen(of: "@carol:matrix.org")
        try await Task.sleep(for: .seconds(1))
        #expect(permalinkSheet == nil, "the link asked before the notice was dismissed")
        try pressOK(on: notice)
        try await eventually { permalinkSheet != nil }
        #expect(permalinkSheet != nil, "the link didn't ask after the notice")
        #expect(remoteLogoutScreenCoordinator == nil)
    }
    
    @Test("With one account a link from outside opens there, with no lookup and no sheet")
    func aLinkWithOneAccountOpensAtOnce() throws {
        userSessionManager.userIDs = ["@alice:matrix.org"]
        try showAccountWithNothingOverItsTabs()
        
        openLink(.room(roomID: roomID, via: []))
        
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount)
        #expect(permalinkSheet == nil)
    }
    
    @Test("A link the account's own screens opened (a child route) never asks")
    func aChildRouteNeverAsks() throws {
        _ = try signInBob(hasJoined: false)
        
        openLink(.childRoom(roomID: Self.linkRoomID, via: []))
        
        #expect(!rootFlowCoordinator.isFindingPermalinkAccount)
        #expect(permalinkSheet == nil)
    }
}

/// A screen its person can't swipe away, like the recovery key's.
private final class SwipeRefusingScreen: HoldsItsModalAboveACall { }
