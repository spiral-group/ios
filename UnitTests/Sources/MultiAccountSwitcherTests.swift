//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4, multi-account iOS-5, row 19 of DESIGNS/multi-account-ios.md): what the switcher on the own
// avatar in Chats and the list in Settings ask the root for. A switch selects that account and Add account starts the
// add flow; both leave the shown account's flow, which would hang up a live call, so during one they are refused with
// iOS-2's toast. Add account arriving back at an account already signed in says which, not «Unknown error».

import CallKit
import Combine
import PushKit
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct MultiAccountSwitcherTests {
    private static let alice = "@alice:spiral.md"
    private static let bob = "@bob:spiral.md"
    /// Signed in on this phone once, with no live session now.
    private static let carol = "@carol:spiral.md"
    private static let endCallToast = "End the call to switch accounts."

    private let navigationRootCoordinator = NavigationRootCoordinator()
    private let userSessionManager: UserSessionManagerMock
    private let userSessionManagerCallbacks = PassthroughSubject<UserSessionManagerCallback, Never>()
    private let callKitService = CallKitServiceMock(.init())
    private let bobClientProxy = ClientProxyMock(.init(userID: Self.bob))
    private let userIndicatorController = UserIndicatorControllerMock()
    private let rootFlowCoordinator: RootFlowCoordinator

    init() {
        let alice = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: Self.alice))))
        let bob = UserSessionMock(.init(clientProxy: bobClientProxy))
        let sessions = [Self.alice: alice, Self.bob: bob]

        // Alice is shown, Bob is signed in and live behind her.
        let userSessionManager = UserSessionManagerMock(.init(sessions: [alice, bob],
                                                              callbacksPublisher: userSessionManagerCallbacks.eraseToAnyPublisher()))
        userSessionManager.userIDs = [Self.alice, Self.bob]
        userSessionManager.sessionForClosure = { sessions[$0] }
        // As the manager does: the selected account becomes the active one, then the selection is announced.
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManagerCallbacks] userID, _ in
            guard let selected = sessions[userID] else { return }
            userSessionManager.activeSession = selected
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false))
        }
        self.userSessionManager = userSessionManager

        let appMediator = AppMediatorMock(.init())
        (appMediator.windowManager as? WindowManagerMock)?.mainWindow = UIWindow()

        rootFlowCoordinator = RootFlowCoordinator(navigationRootCoordinator: navigationRootCoordinator,
                                                  userSessionManager: userSessionManager,
                                                  callKitService: callKitService,
                                                  appLockService: AppLockServiceMock(),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  appMediator: appMediator,
                                                  appSettings: .volatile(),
                                                  appHooks: AppHooks(),
                                                  analyticsService: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  targetContext: .mock)
    }

    // MARK: - Switching

    @Test("Picking another account selects it, and its flow is the one shown")
    func switchSelectsTheAccount() {
        showAlice()

        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        #expect(rootFlowCoordinator.shownUserID == Self.bob)
        #expect(!toastTitles.contains(Self.endCallToast))
    }

    @Test("Add account starts the add flow on its start screen")
    func addAccountStartsTheFlow() {
        showAlice()

        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)

        let stack = navigationRootCoordinator.rootCoordinator as? NavigationStackCoordinator
        #expect(stack?.rootCoordinator is AuthenticationStartScreenCoordinator)
        #expect(!toastTitles.contains(Self.endCallToast))
    }

    // AGENT-PLATFORM (1.0.4, lane T): the start screen's back button is Add account's only way out.
    @Test("The start screen's back button returns to the same account's flow, signed in")
    func addAccountBackReturnsToTheAccount() throws {
        showAlice()
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        let stack = try #require(navigationRootCoordinator.rootCoordinator as? NavigationStackCoordinator)
        let startScreen = try #require(stack.rootCoordinator as? AuthenticationStartScreenCoordinator)
        #expect(rootFlowCoordinator.shownUserID == nil)
        
        startScreen.context.send(viewAction: .cancelAddingAccount)
        
        #expect(rootFlowCoordinator.shownUserID == Self.alice)
        #expect(navigationRootCoordinator.rootCoordinator !== stack, "the sign-in's stack is gone")
        #expect(!userSessionManager.logoutUserIDCalled)
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
    }

    // MARK: - During a call

    @Test("During a call, picking another account is refused and says to end the call first")
    func switchDuringACallIsRefused() {
        showAlice()
        callKitService.hasCallInProgress = true
        let shownRoot = navigationRootCoordinator.rootCoordinator

        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "a switch would end the call")
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot)
        #expect(toastTitles.filter { $0 == Self.endCallToast }.count == 1)
    }

    @Test("During a call, Add account is refused and says to end the call first")
    func addAccountDuringACallIsRefused() {
        showAlice()
        callKitService.hasCallInProgress = true
        let shownRoot = navigationRootCoordinator.rootCoordinator

        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)

        #expect(navigationRootCoordinator.rootCoordinator === shownRoot, "the add flow would stop the call's account flow")
        #expect(toastTitles.filter { $0 == Self.endCallToast }.count == 1)
    }

    // MARK: - An account without a live session
    
    @Test("Picking an account that is signing out does nothing, without a toast")
    func switchToAnAccountSigningOutIsRefused() {
        showAlice()
        let shownRoot = navigationRootCoordinator.rootCoordinator
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob))
        
        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "the manager traps on an account without a live session")
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot)
        #expect(!toastTitles.contains(Self.endCallToast))
    }
    
    @Test("Picking an account with no live session does nothing, without a toast, even during a call")
    func switchToAnAccountWithoutASessionIsRefused() {
        showAlice()
        callKitService.hasCallInProgress = true
        let shownRoot = navigationRootCoordinator.rootCoordinator
        
        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.carol))
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "the manager traps on an account without a live session")
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot)
        #expect(!toastTitles.contains(Self.endCallToast), "it couldn't be switched to anyway")
    }
    
    // MARK: - Already signed in

    @Test("Add account arriving back at an account already signed in says which, on the start screen")
    func accountAlreadySignedInIsSaid() throws {
        let (flow, stack) = makeAddAccountFlow()
        flow.start()
        let startScreen = try #require(stack.rootCoordinator as? AuthenticationStartScreenCoordinator)

        flow.finishOAuthAuthentication(with: .failure(.accountAlreadyLoggedIn(userID: Self.bob)))

        #expect(startScreen.alertInfo?.id == .accountAlreadySignedIn)
        #expect(startScreen.alertInfo?.title == "You're already signed in as \(Self.bob). Choose another account to add.")
    }

    @Test("When the web sign-in started from server selection, that screen says the account is already signed in")
    func accountAlreadySignedInIsSaidOnServerSelection() throws {
        let (flow, stack) = makeAddAccountFlow()
        flow.start()
        let startScreen = try #require(stack.rootCoordinator as? AuthenticationStartScreenCoordinator)
        let serverSelection = ServerSelectionScreenCoordinator(parameters: .init(authenticationService: AuthenticationService.mock,
                                                                                authenticationFlow: .login,
                                                                                appSettings: .volatile(),
                                                                                homeserverHistoryManager: HomeserverHistoryManager(appSettings: .volatile()),
                                                                                userIndicatorController: UserIndicatorControllerMock()))
        stack.push(serverSelection, animated: false)
        
        flow.finishOAuthAuthentication(with: .failure(.accountAlreadyLoggedIn(userID: Self.bob)))
        
        #expect(serverSelection.alertInfo?.id == .accountAlreadySignedIn)
        #expect(serverSelection.alertInfo?.title == "You're already signed in as \(Self.bob). Choose another account to add.")
        #expect(startScreen.alertInfo == nil, "said once, on the screen on top")
    }
    
    @Test("Another sign-in failure doesn't claim the account is already signed in")
    func otherFailuresSayNothingOfIt() throws {
        let (flow, stack) = makeAddAccountFlow()
        flow.start()
        let startScreen = try #require(stack.rootCoordinator as? AuthenticationStartScreenCoordinator)

        flow.finishOAuthAuthentication(with: .failure(.oAuthError(.unknown)))

        #expect(startScreen.alertInfo?.id != .accountAlreadySignedIn)
    }

    // MARK: - Helpers

    /// Alice's flow is shown.
    private func showAlice() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
    }

    private var toastTitles: [String] {
        userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
    }

    private func makeAddAccountFlow() -> (AuthenticationFlowCoordinator, NavigationStackCoordinator) {
        let appSettings = AppSettings.volatile()
        let service = AuthenticationService(userSessionManager: UserSessionManagerMock(.init()),
                                            encryptionKeyProvider: EncryptionKeyProvider(),
                                            clientFactory: ClientFactoryMock(.init()),
                                            appSettings: appSettings,
                                            appHooks: AppHooks(),
                                            targetContext: .mock)
        let stack = NavigationStackCoordinator()
        let flow = AuthenticationFlowCoordinator(authenticationService: service,
                                                 isAddingAccount: true,
                                                 navigationStackCoordinator: stack,
                                                 bugReportService: BugReportServiceMock(.init()),
                                                 appMediator: AppMediatorMock(.init()),
                                                 appSettings: appSettings,
                                                 appHooks: AppHooks(),
                                                 userIndicatorController: UserIndicatorControllerMock())
        return (flow, stack)
    }
}

// AGENT-PLATFORM (1.0.4, multi-account iOS-5, review): a call that rings, or one accepted in the app whose screen
// hasn't set it up yet, publishes no live room, and a switch would drop it too. The root's one guard reads iOS-3's
// `CallKitService.hasCallInProgress`; these run against the real service. A ring nobody sees refuses nothing.
@MainActor
struct MultiAccountSwitcherRingTests {
    private static let alice = "@alice:spiral.md"
    private static let bob = "@bob:spiral.md"
    private static let roomID = "!ring:spiral.md"
    private static let endCallToast = "End the call to switch accounts."
    
    private let navigationRootCoordinator = NavigationRootCoordinator()
    private let userSessionManager: UserSessionManagerMock
    private let userSessionManagerCallbacks = PassthroughSubject<UserSessionManagerCallback, Never>()
    private let recents = IsolatedRecents()
    private let callProvider = CXProviderMock(.init())
    private let callKitService: CallKitService
    private let userIndicatorController = UserIndicatorControllerMock()
    private let rootFlowCoordinator: RootFlowCoordinator
    
    init() {
        let alice = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: Self.alice))))
        let bob = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: Self.bob))))
        let sessions = [Self.alice: alice, Self.bob: bob]
        let userSessionManager = UserSessionManagerMock(.init(sessions: [alice, bob],
                                                              callbacksPublisher: userSessionManagerCallbacks.eraseToAnyPublisher()))
        userSessionManager.userIDs = [Self.alice, Self.bob]
        userSessionManager.sessionForClosure = { sessions[$0] }
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManagerCallbacks] userID, _ in
            guard let selected = sessions[userID] else { return }
            userSessionManager.activeSession = selected
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false))
        }
        self.userSessionManager = userSessionManager
        callKitService = CallKitService(callProvider: callProvider, callController: RingCallController(), roomRouting: recents.routing)
        // As the app coordinator does: CallKit watches every live account.
        callKitService.observeSessions(userSessionManager.sessionsPublisher) { [Self.alice, Self.bob] }
        
        let appMediator = AppMediatorMock(.init())
        (appMediator.windowManager as? WindowManagerMock)?.mainWindow = UIWindow()
        rootFlowCoordinator = RootFlowCoordinator(navigationRootCoordinator: navigationRootCoordinator,
                                                  userSessionManager: userSessionManager,
                                                  callKitService: callKitService,
                                                  appLockService: AppLockServiceMock(),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  appMediator: appMediator,
                                                  appSettings: .volatile(),
                                                  appHooks: AppHooks(),
                                                  analyticsService: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  targetContext: .mock)
    }
    
    @Test("While a call rings, picking another account is refused and says to end the call first")
    func switchWhileACallRingsIsRefused() async {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        await ring()
        #expect(callKitService.ongoingCallRoomIDPublisher.value == nil, "a ring publishes no live room")
        
        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "a switch would drop the ring")
        #expect(toastTitles.contains(Self.endCallToast))
    }
    
    @Test("While a call rings, Add account is refused and says to end the call first")
    func addAccountWhileACallRingsIsRefused() async {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        await ring()
        #expect(callKitService.ongoingCallRoomIDPublisher.value == nil, "a ring publishes no live room")
        let shownRoot = navigationRootCoordinator.rootCoordinator
        
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot, "the add flow would stop the flow the ring is in")
        #expect(toastTitles.contains(Self.endCallToast))
    }
    
    @Test("After a ring is accepted, before its screen sets the call up, picking another account is refused")
    func switchAfterAcceptingBeforeSetupIsRefused() async {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        await ring()
        callKitService.handleInAppRingDecision(roomID: Self.roomID, accepted: true)
        #expect(callKitService.ongoingCallRoomIDPublisher.value == nil, "set up only once the call's screen registers it")
        
        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "a switch would drop the accepted call")
        #expect(toastTitles.contains(Self.endCallToast))
    }
    
    @Test("A ring nobody sees, CallKit's refused for an account not shown with no in-app ring, doesn't refuse a switch")
    func anUnseenRingDoesNotRefuseASwitch() async {
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        await ring(for: Self.bob)
        #expect(!callKitService.hasCallInProgress, "Bob's in-app ring shows in no flow while Alice is shown")
        
        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        #expect(!toastTitles.contains(Self.endCallToast))
    }
    
    // MARK: - Helpers
    
    private var toastTitles: [String] {
        userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
    }
    
    /// A VoIP push for a room of `userID`'s: CallKit is told, and the ring is the service's until answered, declined or over.
    private func ring(for userID: String = Self.alice) async {
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        push.dict[CallKitNotificationKey.roomID.rawValue] = Self.roomID
        push.dict[CallKitNotificationKey.receiverID.rawValue] = userID
        await waitForConfirmation { confirmation in
            callKitService.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
    }
}

/// CallKit transactions that succeed without reaching the system.
private final class RingCallController: CXCallControllerProtocol {
    func request(_ transaction: CXTransaction) async throws { }
    
    func request(_ transaction: CXTransaction, completion: @escaping @Sendable (Error?) -> Void) {
        completion(nil)
    }
}
