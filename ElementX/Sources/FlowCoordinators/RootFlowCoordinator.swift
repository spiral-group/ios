//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftState
import SwiftUI

enum RootFlowCoordinatorAction {
    /// The shown account was removed, so any secondary windows showing it should close.
    case closeSecondaryWindows
    /// Logout and disable App Lock without any confirmation. The user forgot their PIN.
    case forceLogout
}

/// Switches the app's root between the authentication flow and the user session flow, and shows calls above both.
/// AGENT-PLATFORM (Brief 0067): not the calls. Spiral's CallKit + native MatrixRTC call is shown by the user session
/// flow over its tab bar (ADR-0079), so upstream's call screen state machine and Element Call presentation are left out.
class RootFlowCoordinator: FlowCoordinatorProtocol {
    private let navigationRootCoordinator: NavigationRootCoordinator
    private let userSessionManager: UserSessionManagerProtocol
    private let callKitService: CallKitServiceProtocol // AGENT-PLATFORM (Brief 0067)
    private let appLockService: AppLockServiceProtocol
    private let bugReportService: BugReportServiceProtocol
    private let appMediator: AppMediatorProtocol
    private let appSettings: AppSettings
    private let appHooks: AppHooks
    private let analyticsService: AnalyticsServiceProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    private let targetContext: Target.Context
    private let authenticationServiceFactory: AuthenticationServiceFactoryProtocol
    private let notificationCenter: NotificationCenter // AGENT-PLATFORM (1.0.4, multi-account iOS-3)
    
    private(set) var authenticationFlowCoordinator: AuthenticationFlowCoordinator? // AGENT-PLATFORM (1.0.4, lane U): readable by tests.
    private(set) var userSessionFlowCoordinator: UserSessionFlowCoordinator? // AGENT-PLATFORM (1.0.4): readable by tests.
    
    enum State: StateType {
        /// The state machine hasn't started.
        case initial
        /// The authentication flow is the root.
        case authenticationFlow(isAddingAccount: Bool)
        /// A user session flow is the root.
        case userSessionFlow(userID: String)
        /// A placeholder is being shown while clearing caches.
        case clearingCache(userID: String)
        /// A placeholder is being shown while the active account logs out.
        case loggingOut(userID: String)
    }
    
    enum Event: EventType {
        /// Request presentation of the authentication flow, either with no account signed in or to sign in another one.
        case startAuthentication(isAddingAccount: Bool)
        /// Request presentation of the given account's user session flow.
        case startUserSession(userID: String)
        /// Return to the given account's settings flow after cancelling adding another account.
        case cancelAddingAccount(userID: String)
        /// Request clearing the active account's caches.
        case clearCache
        /// Request logging out the active account.
        case logout
        /// AGENT-PLATFORM (1.0.4): leave Add account for the placeholder of the account in front, which is signing out,
        /// while the other accounts restore.
        case waitForAccountSigningOut(userID: String)
    }
    
    private let stateMachine: StateMachine<State, Event>
    
    /// Information about an ``AppRoute`` that can be re-played when ready.
    struct PendingAppRoute { // AGENT-PLATFORM (1.0.3): internal, for tests.
        let appRoute: AppRoute
        let userID: String?
        let awaitsRoom: Bool
        /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): set for a call back from Recents or Siri, which the person having
        /// left the app drops when it is placed, unlike an answered call.
        var callBack: CallBackPresence?
    }
    
    /// AGENT-PLATFORM (1.0.3): the account whose logout the manager began itself (a remote or forced one), so the
    /// `loggingOut` transition only stops the flow and doesn't ask the manager to log it out a second time.
    private var logoutStartedByManagerUserID: String?
    
    /// A stored route that was received before the flow was ready.
    private(set) var pendingAppRoute: PendingAppRoute? { // AGENT-PLATFORM (1.0.3): readable by tests.
        didSet {
            // AGENT-PLATFORM (1.0.3): a call answered at launch waits here for the session; a link or a notification
            // tap arriving first replaces it, and nothing would place it or end it, so its CallKit session ends.
            guard let oldValue, case .call(let roomID, _) = oldValue.appRoute,
                  let pendingAppRoute, pendingAppRoute.appRoute != oldValue.appRoute else {
                return
            }
            MXLog.info("A pending call route was replaced by another route, dropping the call.")
            dropCall(roomID: roomID)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-2): a route for an account signed in whose session isn't live yet,
    /// opened in that account once its `didRestoreSession` comes, or dropped once `waitForAccountRestore` ends.
    private var routeAwaitingAccount: RouteAwaitingAccount?
    /// AGENT-PLATFORM (1.0.4): how long a route waits for its account's restore, 10 s. Internal, for tests.
    var waitForAccountRestore: () async -> Void = { try? await Task.sleep(for: .seconds(10)) }
    /// AGENT-PLATFORM (1.0.4): the accounts logging out, from `willRemoveAccount` to `didRemoveAccount`, whose routes
    /// are dropped rather than switched to.
    private var accountsBeingRemoved: Set<String> = []
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the room of the call answered for the account being switched to,
    /// which the stop of the flow left behind must not end. Set only around that switch's `selectAccount`.
    private var callKeptAcrossSwitch: String?
    /// AGENT-PLATFORM (1.0.4, lane U): accounts a left flow's late sign-in added behind (`handleLeftAuthenticationFlowAction`),
    /// not shown yet: the first flow of each starts as a new login, so onboarding and verification open as after any sign-in.
    private var accountsSignedInBehind: Set<String> = []
    /// AGENT-PLATFORM (1.0.4, lane U): whether the shown account's flow started as a new login. Internal, for tests.
    private(set) var isShownFlowANewLogin = false
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a Recents call back to a bare room being resolved to its account
    /// (`handleCallBack(toRoom:isVoiceCall:animated:)`); anything the person does meanwhile drops it.
    private var callBackResolution: Task<Void, Never>?
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call starting drops the call back (leaving the app too, in
    /// `setupSubscriptions`).
    private var callBackInterruption: AnyCancellable?
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the loading indicator of the call back being resolved. Internal,
    /// for tests.
    private(set) var callBackIndicatorID: String?
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): how long one account's room check of a call back may take, 5 s.
    /// Internal, for tests.
    var callBackRoomCheckTimeout = Duration.seconds(5)
    
    /// AGENT-PLATFORM (1.0.4): the account whose flow is shown. Internal, for tests.
    var shownUserID: String? {
        guard case .userSessionFlow(let userID) = stateMachine.state else { return nil }
        return userID
    }
    
    private struct RouteAwaitingAccount {
        let id: UUID
        let route: PendingAppRoute
        let userID: String
        let timeout: Task<Void, Never>
    }
    
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject: PassthroughSubject<RootFlowCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<RootFlowCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(navigationRootCoordinator: NavigationRootCoordinator,
         userSessionManager: UserSessionManagerProtocol,
         callKitService: CallKitServiceProtocol,
         appLockService: AppLockServiceProtocol,
         bugReportService: BugReportServiceProtocol,
         appMediator: AppMediatorProtocol,
         appSettings: AppSettings,
         appHooks: AppHooks,
         analyticsService: AnalyticsServiceProtocol,
         userIndicatorController: UserIndicatorControllerProtocol,
         targetContext: Target.Context,
         authenticationServiceFactory: AuthenticationServiceFactoryProtocol = AuthenticationServiceFactory(),
         notificationCenter: NotificationCenter = .default) { // AGENT-PLATFORM (1.0.4, multi-account iOS-3)
        self.navigationRootCoordinator = navigationRootCoordinator
        self.userSessionManager = userSessionManager
        self.callKitService = callKitService
        self.appLockService = appLockService
        self.bugReportService = bugReportService
        self.appMediator = appMediator
        self.appSettings = appSettings
        self.appHooks = appHooks
        self.analyticsService = analyticsService
        self.userIndicatorController = userIndicatorController
        self.targetContext = targetContext
        self.authenticationServiceFactory = authenticationServiceFactory
        self.notificationCenter = notificationCenter
        
        stateMachine = .init(state: .initial)
        configureStateMachine()
        
        setupSubscriptions()
    }
    
    func start(animated: Bool) {
        fatalError("This flow coordinator expects a route")
    }
    
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool) {
        handleAppRoute(appRoute, userID: nil, awaitsRoom: false, animated: animated)
    }
    
    func handleAppRoute(_ appRoute: AppRoute, userID: String?, awaitsRoom: Bool, animated: Bool) {
        handleAppRoute(appRoute, userID: userID, awaitsRoom: awaitsRoom, animated: animated, callBack: nil)
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): `callBack` marks a call back, however the route is kept.
    private func handleAppRoute(_ appRoute: AppRoute, userID: String?, awaitsRoom: Bool, animated: Bool, callBack: CallBackPresence?) {
        cancelCallBackResolution() // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a newer route wins.
        switch appRoute {
        case .authentication:
            stateMachine.tryEvent(.startAuthentication(isAddingAccount: false))
        case .inviteLink: // AGENT-PLATFORM (Brief 0073): Spiral's invitation, where upstream has `.accountProvisioningLink`
            cancelRouteAwaitingAccount() // AGENT-PLATFORM (1.0.4): the newest route wins.
            switch stateMachine.state {
            case .initial:
                pendingAppRoute = .init(appRoute: appRoute, userID: userID, awaitsRoom: awaitsRoom)
            case .authenticationFlow:
                authenticationFlowCoordinator?.handleAppRoute(appRoute, animated: animated)
            case .userSessionFlow:
                break // Signed in, the app coordinator opens the inviter's profile instead.
            case .clearingCache, .loggingOut:
                // AGENT-PLATFORM (decision 111): kept for the flow that comes next, as the app coordinator did.
                pendingAppRoute = .init(appRoute: appRoute, userID: userID, awaitsRoom: awaitsRoom)
            }
        case .oAuthCallback(let url):
            if case .authenticationFlow = stateMachine.state {
                authenticationFlowCoordinator?.handleOAuthCallbackURL(url)
            } else {
                MXLog.error("Received an OAuth callback without an authentication flow.")
            }
        case .roomList:
            cancelRouteAwaitingAccount() // AGENT-PLATFORM (1.0.4): the newest route wins.
            if case .userSessionFlow = stateMachine.state {
                userSessionFlowCoordinator?.handleAppRoute(appRoute, animated: animated)
            } else if let userID = userSessionManager.activeSession?.clientProxy.userID {
                stateMachine.tryEvent(.startUserSession(userID: userID))
            }
        case .room, .roomAlias, .childRoom, .childRoomAlias,
             .roomDetails, .roomMemberDetails, .userProfile,
             .event, .eventOnRoomAlias, .childEvent, .childEventOnRoomAlias,
             .settings, .chatBackupSettings, .share, .transferOwnership, .thread, .search,
             // AGENT-PLATFORM (Brief 0067): a call is the user session flow's, like any other route.
             .call,
             // AGENT-PLATFORM: Spiral's own routes.
             .approvalDetail, .verificationDetail, .publicProfile, .catalogTemplate, .aiConsentSettings, .feedPost, .feedNotices:
            // AGENT-PLATFORM (1.0.4): the newest route wins over one still waiting for its account, however it is kept.
            cancelRouteAwaitingAccount()
            switch stateMachine.state {
            case .initial:
                pendingAppRoute = .init(appRoute: appRoute, userID: userID, awaitsRoom: awaitsRoom, callBack: callBack)
            case .authenticationFlow(isAddingAccount: true) where isSignedInOnThisPhone(userID):
                // AGENT-PLATFORM (1.0.4, lane U): Add account keeps the other accounts signed in, so a route of one of
                // them (an answered call among them) leaves it for that account rather than wait for the next sign-in.
                leaveAddingAccount(for: .init(appRoute: appRoute, userID: userID, awaitsRoom: awaitsRoom, callBack: callBack))
            case .authenticationFlow:
                // AGENT-PLATFORM (decision 111): signed out, a link is stored and replayed once signed in.
                keepForNextSession(appRoute, userID: userID, awaitsRoom: awaitsRoom)
            case .userSessionFlow:
                handleUserSessionRoute(appRoute, userID: userID, awaitsRoom: awaitsRoom, animated: animated, callBack: callBack)
            case .clearingCache:
                // AGENT-PLATFORM (decision 111): kept for the same account's flow, back once its cache is cleared.
                pendingAppRoute = .init(appRoute: appRoute, userID: userID, awaitsRoom: awaitsRoom, callBack: callBack)
            case .loggingOut(let signingOutUserID):
                if let userID, userID != signingOutUserID, isSignedInOnThisPhone(userID), userSessionManager.session(for: userID) == nil {
                    // AGENT-PLATFORM (1.0.4): the placeholder waits for the other accounts to restore; a route of one
                    // still restoring, an answered call among them, waits for it as it would on Add account.
                    waitForRestore(of: .init(appRoute: appRoute, userID: userID, awaitsRoom: awaitsRoom, callBack: callBack), userID: userID)
                } else {
                    // AGENT-PLATFORM (decision 111): kept for a session's flow once signed in again, where upstream drops it.
                    keepForNextSession(appRoute, userID: userID, awaitsRoom: awaitsRoom)
                }
            }
        }
    }
    
    func clearRoute(animated: Bool) {
        switch stateMachine.state {
        case .initial, .clearingCache, .loggingOut:
            break
        case .authenticationFlow:
            authenticationFlowCoordinator?.clearRoute(animated: animated)
        case .userSessionFlow:
            userSessionFlowCoordinator?.clearRoute(animated: animated)
        }
        
        navigationRootCoordinator.setRootCoordinator(nil, animated: animated)
    }
    
    func isDisplayingRoomScreen(withRoomID roomID: String) -> Bool {
        guard case .userSessionFlow = stateMachine.state else { return false }
        
        return userSessionFlowCoordinator?.isDisplayingRoomScreen(withRoomID: roomID) ?? false
    }
    
    // MARK: - Private
    
    private func configureStateMachine() {
        stateMachine.addRouteMapping { event, fromState, _ in
            switch (fromState, event) {
            case (.initial, .startAuthentication(isAddingAccount: false)):
                .authenticationFlow(isAddingAccount: false)
            case (.initial, .startUserSession(let userID)):
                .userSessionFlow(userID: userID)
                
            case (.authenticationFlow, .startUserSession(let userID)):
                .userSessionFlow(userID: userID)
            case (.authenticationFlow(isAddingAccount: true), .cancelAddingAccount(let userID)):
                .userSessionFlow(userID: userID)
            case (.authenticationFlow(isAddingAccount: true), .startAuthentication(isAddingAccount: false)):
                .authenticationFlow(isAddingAccount: false)
            case (.authenticationFlow(isAddingAccount: true), .waitForAccountSigningOut(let userID)): // AGENT-PLATFORM (1.0.4)
                .loggingOut(userID: userID)
                
            case (.userSessionFlow, .startAuthentication(let isAddingAccount)):
                .authenticationFlow(isAddingAccount: isAddingAccount)
            case (.userSessionFlow(let userID), .clearCache):
                .clearingCache(userID: userID)
            case (.userSessionFlow(let userID), .logout):
                .loggingOut(userID: userID)
            case (.userSessionFlow, .startUserSession(let userID)):
                .userSessionFlow(userID: userID)
                
            case (.clearingCache, .startAuthentication(isAddingAccount: false)):
                .authenticationFlow(isAddingAccount: false)
            case (.clearingCache, .startUserSession(let userID)):
                .userSessionFlow(userID: userID)
                
            case (.loggingOut, .startAuthentication(isAddingAccount: false)):
                .authenticationFlow(isAddingAccount: false)
            case (.loggingOut, .startUserSession(let userID)):
                .userSessionFlow(userID: userID)
                
            default:
                nil
            }
        }
        
        stateMachine.addAnyHandler(.any => .any) { [weak self] context in
            guard let self else { return }
            
            MXLog.info("Transitioning from `\(context.fromState)` to `\(context.toState)` with event `\(String(describing: context.event))`.")
            
            switch (context.fromState, context.event, context.toState) {
            case (.initial, .startAuthentication(let isAddingAccount), .authenticationFlow):
                startAuthenticationFlow(isAddingAccount: isAddingAccount)
            case (.userSessionFlow, .startAuthentication(let isAddingAccount), .authenticationFlow):
                stopUserSessionFlow(isAccountStillSignedIn: true) // AGENT-PLATFORM (1.0.4)
                startAuthenticationFlow(isAddingAccount: isAddingAccount)
            case (.initial, .startUserSession, .userSessionFlow):
                startUserSessionFlow(isAppLaunch: true, isNewLogin: false)
            case (.authenticationFlow, .startUserSession, .userSessionFlow):
                authenticationFlowCoordinator = nil
                targetContext.finishAuthentication()
                startUserSessionFlow(isNewLogin: true)
            case (.authenticationFlow, .cancelAddingAccount, .userSessionFlow):
                authenticationFlowCoordinator = nil
                targetContext.finishAuthentication()
                // AGENT-PLATFORM (1.0.4): a route stored while adding an account isn't replayed later, out of the blue.
                // AGENT-PLATFORM (1.0.4, lane U): but a call answered for an account still restoring keeps waiting for
                // it: its account is signed in, and dropping it would decline it.
                dropPendingAppRoute(reason: "adding an account was cancelled", keepingAWaitingCall: true)
                if let route = context.userInfo as? PendingAppRoute {
                    // AGENT-PLATFORM (1.0.4, lane U): left for a route of an account on this phone, which the flow
                    // replays in its account: here, or after a switch to it (`startUserSessionFlow`).
                    pendingAppRoute = route
                    startUserSessionFlow(isNewLogin: false)
                } else {
                    startUserSessionFlow(isNewLogin: false, showing: .settings)
                }
            case (.authenticationFlow, .waitForAccountSigningOut, .loggingOut(let userID)): // AGENT-PLATFORM (1.0.4)
                authenticationFlowCoordinator = nil
                targetContext.finishAuthentication()
                dropPendingAppRoute(reason: "adding an account was cancelled", keepingAWaitingCall: true)
                logoutStartedByManagerUserID = userID // The manager's teardown is already running.
                logout(userID: userID)
            case (.authenticationFlow, .startAuthentication(isAddingAccount: false), .authenticationFlow):
                authenticationFlowCoordinator = nil
                startAuthenticationFlow(isAddingAccount: false)
            case (.userSessionFlow, .clearCache, .clearingCache(let userID)):
                stopUserSessionFlow()
                clearCache(userID: userID)
            case (.userSessionFlow, .logout, .loggingOut(let userID)):
                stopUserSessionFlow()
                logout(userID: userID)
            case (.userSessionFlow(let shownUserID), .startUserSession, .userSessionFlow):
                // AGENT-PLATFORM (1.0.4): a switch; the account left behind stays signed in unless it was just removed
                // or is signing out. A call answered for the account switched to goes on (multi-account iOS-3).
                stopUserSessionFlow(isAccountStillSignedIn: userSessionManager.session(for: shownUserID) != nil
                    && !accountsBeingRemoved.contains(shownUserID),
                    keepingCallInRoomID: callKeptAcrossSwitch)
                startUserSessionFlow(isNewLogin: false)
            case (.clearingCache, .startAuthentication(let isAddingAccount), .authenticationFlow),
                 (.loggingOut, .startAuthentication(let isAddingAccount), .authenticationFlow):
                hideLoadingIndicator()
                startAuthenticationFlow(isAddingAccount: isAddingAccount)
            case (.clearingCache, .startUserSession, .userSessionFlow),
                 (.loggingOut, .startUserSession, .userSessionFlow):
                hideLoadingIndicator()
                startUserSessionFlow(isNewLogin: false)
            default:
                fatalError("Unhandled transition: \(context)")
            }
        }
        
        stateMachine.addErrorHandler { context in
            fatalError("Unexpected transition: \(context)")
        }
    }
    
    private func setupSubscriptions() {
        userSessionManager.callbacksPublisher
            .sink { [weak self] callback in
                guard let self else { return }
                
                switch callback {
                case .didRestoreSession(let userID):
                    handleRestoredSession(userID: userID)
                case .didSelectAccount(let userID):
                    handleSelectedAccount(userID: userID)
                case .willRemoveAccount(let userID): // AGENT-PLATFORM (1.0.3)
                    handleAccountWillBeRemoved(userID: userID)
                case .didRemoveAccount(let userID, let error):
                    handleRemovedAccount(userID: userID, error: error)
                }
            }
            .store(in: &cancellables)
    }
    
    private func handleRestoredSession(userID: String) {
        // AGENT-PLATFORM (1.0.4, multi-account iOS-2): a tapped push of this account waited for it.
        if let awaiting = routeAwaitingAccount, awaiting.userID == userID {
            routeAwaitingAccount = nil
            awaiting.timeout.cancel()
            if case .userSessionFlow = stateMachine.state {
                handleUserSessionRoute(awaiting.route.appRoute, userID: userID, awaitsRoom: awaiting.route.awaitsRoom, animated: false,
                                       callBack: awaiting.route.callBack)
            } else if case .authenticationFlow(isAddingAccount: true) = stateMachine.state, isSignedInOnThisPhone(userID) {
                // AGENT-PLATFORM (1.0.4, lane U): Add account reopened while it waited is left for it, as any route of
                // an account on this phone; kept, Cancel would drop it (an answered call declined).
                leaveAddingAccount(for: awaiting.route)
            } else if pendingAppRoute == nil {
                pendingAppRoute = awaiting.route
            } else {
                // A second guard, unreachable today: every route stored since has already cancelled this one (the
                // cancels in `handleAppRoute`'s `.inviteLink`, `.roomList` and route branches, and in
                // `handleUserSessionRoute`). Kept so a stored route, an answered call among them, is never replaced and
                // so declined should a new path store one without cancelling.
                MXLog.info("Dropping an app route for \(userID), a newer one is stored.")
            }
        }
        
        switch stateMachine.state {
        case .initial where userID == userSessionManager.activeSession?.clientProxy.userID,
             .clearingCache(userID):
            stateMachine.tryEvent(.startUserSession(userID: userID))
        case .loggingOut(let signingOutUserID) where signingOutUserID != userID
            && (accountsBeingRemoved.contains(signingOutUserID) || !userSessionManager.userIDs.contains(signingOutUserID)):
            // AGENT-PLATFORM (1.0.4): the placeholder of an account signing out, or gone, waited for the other accounts
            // to restore; the first one that does is shown, where upstream kept waiting. Nobody picked it, so a route
            // still waiting for another account (an answered call) keeps waiting across the selection.
            if userID != userSessionManager.activeSession?.clientProxy.userID {
                let stillWaiting = routeAwaitingAccount.take()
                userSessionManager.selectAccount(userID: userID)
                routeAwaitingAccount = stillWaiting
            }
            stateMachine.tryEvent(.startUserSession(userID: userID))
        default:
            break
        }
    }
    
    private func handleSelectedAccount(userID: String) {
        // AGENT-PLATFORM (1.0.4): the account the person picked wins over a tapped push still waiting for its own.
        cancelRouteAwaitingAccount()
        cancelCallBackResolution()
        
        guard case .userSessionFlow = stateMachine.state else {
            return // Wait for the next user session flow, which will show the selected account.
        }
        
        stateMachine.tryEvent(.startUserSession(userID: userID))
    }
    
    // AGENT-PLATFORM (1.0.3): a remote or forced logout stops the shown account's flow before its session is torn
    // down, the way a sign-out from Settings does, as the app coordinator did. The flow's stop ends the call, the
    // platform sync and presence, which would otherwise keep using the revoked token. The manager's teardown is
    // already running, so the `loggingOut` state this starts doesn't ask the manager to log out again.
    private func handleAccountWillBeRemoved(userID: String) {
        // AGENT-PLATFORM (1.0.4): its routes are dropped from now on, a waiting one too.
        accountsBeingRemoved.insert(userID)
        dropRouteAwaitingAccount(userID: userID)
        cancelCallBackResolution()
        
        guard case .userSessionFlow(userID) = stateMachine.state else { return }
        logoutStartedByManagerUserID = userID
        stateMachine.tryEvent(.logout)
    }
    
    private func handleRemovedAccount(userID: String, error: UserSessionManagerError?) {
        targetContext.update()
        // AGENT-PLATFORM (1.0.4): gone, so `userIDs` no longer names it; a route waiting for it goes (a failed restore).
        accountsBeingRemoved.remove(userID)
        accountsSignedInBehind.remove(userID) // AGENT-PLATFORM (1.0.4, lane U)
        dropRouteAwaitingAccount(userID: userID)
        
        switch stateMachine.state {
        case .initial:
            if userSessionManager.userIDs.isEmpty {
                stateMachine.tryEvent(.startAuthentication(isAddingAccount: false))
            } else {
                // Continue waiting while other accounts are restoring.
            }
        case .userSessionFlow(userID), .clearingCache(userID), .loggingOut(userID):
            actionsSubject.send(.closeSecondaryWindows)
            if let activeUserID = userSessionManager.activeSession?.clientProxy.userID {
                stateMachine.tryEvent(.startUserSession(userID: activeUserID))
            } else if userSessionManager.userIDs.isEmpty {
                stateMachine.tryEvent(.startAuthentication(isAddingAccount: false))
            } else {
                // Continue waiting while other accounts are restoring.
                // AGENT-PLATFORM (1.0.4): from `loggingOut`, the first account to restore is shown (`handleRestoredSession`).
            }
        case .loggingOut where userSessionManager.userIDs.isEmpty:
            // AGENT-PLATFORM (1.0.4): the placeholder of an account already gone waited for the others, and the last of
            // them failed to restore: nothing is left to show but the sign-in.
            stateMachine.tryEvent(.startAuthentication(isAddingAccount: false))
        default:
            break
        }
        
        // Shown after the transition, as stopping a user session flow retracts every indicator.
        switch error {
        case .remoteLogout:
            break // Show the Device Removed Remotely screen.
        case .failedRestoringSession:
            showLoginErrorToast()
        case .none:
            break
        }
    }
    
    private func startAuthenticationFlow(isAddingAccount: Bool) {
        targetContext.startAuthentication()
        
        let navigationStackCoordinator = NavigationStackCoordinator()
        // AGENT-PLATFORM (Brief 0083 L1b): no Element Classic app manager or account check.
        let authenticationService = authenticationServiceFactory.makeAuthenticationService(userSessionManager: userSessionManager,
                                                                                           encryptionKeyProvider: EncryptionKeyProvider(),
                                                                                           appSettings: appSettings,
                                                                                           appHooks: appHooks,
                                                                                           targetContext: targetContext)
        
        let coordinator = AuthenticationFlowCoordinator(authenticationService: authenticationService,
                                                        isAddingAccount: isAddingAccount,
                                                        navigationStackCoordinator: navigationStackCoordinator,
                                                        bugReportService: bugReportService,
                                                        appMediator: appMediator,
                                                        appSettings: appSettings,
                                                        appHooks: appHooks,
                                                        userIndicatorController: userIndicatorController)
        coordinator.actionsPublisher
            .sink { [weak self, weak coordinator] action in
                guard let self else { return }
                // AGENT-PLATFORM (1.0.4, lane U): a flow a route left may still finish the sign-in it was completing.
                handleAuthenticationFlowAction(action, isFromCurrentFlow: coordinator != nil && coordinator === authenticationFlowCoordinator)
            }
            .store(in: &cancellables)
        
        authenticationFlowCoordinator = coordinator
        coordinator.start()
        
        navigationRootCoordinator.setRootCoordinator(navigationStackCoordinator)
        
        if let pending = pendingAppRoute {
            if case .call(let roomID, _) = pending.appRoute {
                // AGENT-PLATFORM (1.0.3): a call doesn't wait for a sign-in (see `keepForNextSession`).
                pendingAppRoute = nil
                MXLog.info("Dropping a pending call route, authentication is starting.")
                dropCall(roomID: roomID)
            } else if pending.appRoute.isAuthenticationRoute {
                pendingAppRoute = nil
                coordinator.handleAppRoute(pending.appRoute, animated: false)
            } else {
                // AGENT-PLATFORM (decision 111): a route that needs a session (e.g. a link that cold-launched the
                // app signed out) is kept through authentication and replayed once signed in, where upstream drops it.
                MXLog.info("Keeping a user session app route until signed in.")
            }
        }
    }
    
    private func startUserSessionFlow(isAppLaunch: Bool = false, isNewLogin: Bool, showing appRoute: AppRoute? = nil) {
        guard let userSession = userSessionManager.activeSession else {
            fatalError("User session not setup")
        }
        // AGENT-PLATFORM (1.0.4, lane U): an account a left flow signed in behind is new here the first time it is shown.
        let isNewLogin = accountsSignedInBehind.remove(userSession.clientProxy.userID) != nil || isNewLogin
        isShownFlowANewLogin = isNewLogin
        
        // AGENT-PLATFORM (Brief 0078): the hashed homeserver tag was for Sentry.
        if isAppLaunch {
            analyticsService.signpost.startTransaction(.cachedRoomList)
        }
        
        let flowParameters = CommonFlowParameters(userSession: userSession,
                                                  availableSessionsPublisher: userSessionManager.sessionsPublisher.map { $0.map(UserSessionDetails.init) },
                                                  bugReportService: bugReportService,
                                                  callKitService: callKitService, // AGENT-PLATFORM (Brief 0067)
                                                  timelineControllerFactory: TimelineControllerFactory(userSettings: userSession.userSettings),
                                                  emojiProvider: EmojiProvider(userSettings: userSession.userSettings),
                                                  linkMetadataProvider: LinkMetadataProvider(),
                                                  appMediator: appMediator,
                                                  analytics: analyticsService,
                                                  userIndicatorController: userIndicatorController,
                                                  stateMachineFactory: StateMachineFactory(),
                                                  signOutDeletedAccount: { [weak self] userID in self?.signOutDeletedAccount(userID: userID) }) // AGENT-PLATFORM (1.0.4 R1)
        
        let coordinator = UserSessionFlowCoordinator(isNewLogin: isNewLogin,
                                                     navigationRootCoordinator: navigationRootCoordinator,
                                                     appLockService: appLockService,
                                                     flowParameters: flowParameters)
        coordinator.actionsPublisher
            .sink { [weak self, weak coordinator, userID = userSession.clientProxy.userID] action in
                guard let self else { return }
                // AGENT-PLATFORM (1.0.4): a flow a switch stopped may still finish a prompt or a request of its own
                // account, which the account now shown must not act on, as an authentication flow's (`isFromCurrentFlow`).
                if coordinator != nil, coordinator === userSessionFlowCoordinator {
                    handleUserSessionFlowAction(action)
                } else {
                    handleStoppedUserSessionFlowAction(action, userID: userID)
                }
            }
            .store(in: &cancellables)

        userSessionFlowCoordinator = coordinator
        coordinator.start()
        
        // AGENT-PLATFORM (1.0.4, multi-account iOS-2): a stored route of another account is replayed last, as it may
        // switch to that account, starting its flow from within this one's start.
        var otherAccountsRoute: PendingAppRoute?
        if let appRoute {
            userSessionFlowCoordinator?.handleAppRoute(appRoute, animated: false)
        } else if let pending = pendingAppRoute.take() {
            if pending.appRoute.isAuthenticationRoute {
                // TODO: Start a flow to add a new account?
            } else if let userID = pending.userID, userID != userSession.clientProxy.userID { // AGENT-PLATFORM (1.0.4)
                otherAccountsRoute = pending
            } else {
                handleUserSessionRoute(pending.appRoute, userID: pending.userID, awaitsRoom: pending.awaitsRoom, animated: false, callBack: pending.callBack)
            }
        }
        
        // AGENT-PLATFORM (Brief 0073): after the stored route too, the welcome waits until onboarding has settled, over whatever the route opened.
        offerInviteWelcome()
        
        if let otherAccountsRoute { // AGENT-PLATFORM (1.0.4)
            handleUserSessionRoute(otherAccountsRoute.appRoute, userID: otherAccountsRoute.userID, awaitsRoom: otherAccountsRoute.awaitsRoom, animated: false,
                                   callBack: otherAccountsRoute.callBack)
        }
    }
    
    // AGENT-PLATFORM (1.0.4): out of the authentication flow's sink, internal so the tests can act as that flow
    // (cancelling adding an account) without driving its screens.
    // AGENT-PLATFORM (1.0.4, lane U): `isFromCurrentFlow` is false for a flow a route left (`leaveAddingAccount`).
    func handleAuthenticationFlowAction(_ action: AuthenticationFlowCoordinatorAction, isFromCurrentFlow: Bool = true) {
        guard isFromCurrentFlow else {
            handleLeftAuthenticationFlowAction(action)
            return
        }
        switch action {
        case .signInComplete(let userSession):
            userSessionManager.addNewSession(userSession)
            stateMachine.tryEvent(.startUserSession(userID: userSession.clientProxy.userID))
        case .cancelAddingAccount:
            if let userID = accountToReturnToFromAddingAccount() { // AGENT-PLATFORM (1.0.4)
                if userID != userSessionManager.activeSession?.clientProxy.userID {
                    userSessionManager.selectAccount(userID: userID)
                }
                stateMachine.tryEvent(.cancelAddingAccount(userID: userID))
            } else if !userSessionManager.userIDs.isEmpty, userSessionManager.userIDs.allSatisfy(accountsBeingRemoved.contains) {
                // AGENT-PLATFORM (1.0.4): every account is signing out, so the sign-in their removal ends on comes now.
                MXLog.info("Cancelled adding account while every account signs out.")
                stateMachine.tryEvent(.startAuthentication(isAddingAccount: false))
            } else if let userID = userSessionManager.activeSession?.clientProxy.userID, accountsBeingRemoved.contains(userID) {
                // AGENT-PLATFORM (1.0.4): the account in front signs out while the others restore. Its placeholder is
                // shown, not its flow, until the first of them restores (`handleRestoredSession`); a call waiting for one
                // is placed there then. A Back that switches to a live account instead cancels that waiting call
                // (`handleSelectedAccount`), a known difference.
                MXLog.info("Cancelled adding account while \(userID) signs out and the other accounts restore.")
                stateMachine.tryEvent(.waitForAccountSigningOut(userID: userID))
            } else {
                MXLog.error("Cancelled adding account without a session to return to.")
                stateMachine.tryEvent(.startAuthentication(isAddingAccount: false))
            }
        case .setSignInCover(let isShown): // AGENT-PLATFORM (1.0.3)
            navigationRootCoordinator.setCoverCoordinator(isShown ? PlaceholderScreenCoordinator(hideBrandChrome: false) : nil,
                                                          animated: !isShown)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4 R1, review round 5): the server deleted this account's Spiral account. The manager signs out
    /// that account, by its ID, shown or not; its teardown stops the account's flow when it is the one shown
    /// (`handleAccountWillBeRemoved`). No other account's flow is touched.
    func signOutDeletedAccount(userID: String) {
        MXLog.info("The Spiral account was deleted: signing out its account")
        Task { await userSessionManager.logout(userID: userID) }
    }
    
    // AGENT-PLATFORM (1.0.3): out of `startUserSessionFlow`'s sink, internal so the tests can act as the flow (a sign-out from
    // Settings, clearing the cache) without driving its screens.
    func handleUserSessionFlowAction(_ action: UserSessionFlowCoordinatorAction) {
        cancelCallBackResolution() // AGENT-PLATFORM (1.0.4, multi-account iOS-3): the person did something else.
        switch action {
        case .addAccount:
            // AGENT-PLATFORM (1.0.4, multi-account iOS-3): stopping the flow for the sign-in would end the call.
            guard !refusesToLeaveTheCall() else { return }
            stateMachine.tryEvent(.startAuthentication(isAddingAccount: true))
        case .switchAccount(let userID):
            // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a switch would end the call (row 8). AGENT-PLATFORM (1.0.4,
            // iOS-5): an account signing out, or without a live session, isn't switched to (the manager traps on it),
            // and says nothing of a call it couldn't be switched to anyway.
            guard userID == userSessionManager.activeSession?.clientProxy.userID
                || (canSwitch(toAccount: userID) && !refusesToLeaveTheCall()) else { return }
            userSessionManager.selectAccount(userID: userID)
        case .logout, .accountDeactivated:
            stateMachine.tryEvent(.logout)
        case .clearCache:
            stateMachine.tryEvent(.clearCache)
        case .forceLogout:
            actionsSubject.send(.forceLogout)
        }
    }

    /// AGENT-PLATFORM (1.0.4): an action of the flow of `userID` after a switch stopped it. What it asks of the account
    /// shown is ignored; a deactivation it finished signs out its own account, by ID, as a Spiral account's deletion does.
    /// Internal so the tests can act as that flow.
    func handleStoppedUserSessionFlowAction(_ action: UserSessionFlowCoordinatorAction, userID: String) {
        guard case .accountDeactivated = action else {
            MXLog.info("Ignoring \(action) from the stopped flow of \(userID).")
            return
        }
        MXLog.info("The account of a stopped flow was deactivated: signing it out.")
        Task { await userSessionManager.logout(userID: userID) }
    }

    // AGENT-PLATFORM (Brief 0073): the first session after arriving by
    // invitation opens the welcome screen — who invited you and «Message
    // <name>», the DM made by this client (ADR-0082). The inviter's
    // assistant has meanwhile told them who joined (the referral notice).
    // 1.0.3 (operator 2026-11-21): the platform says whether the welcome is
    // owed (`fetchInviteWelcome`: a fresh seat of a personal link, by its own
    // clock, not yet welcomed), not the link this client carried — so an
    // invitation pasted on the web page counts and a sign-in to an account
    // registered otherwise is never greeted. Asked at every session start until
    // settled, so a failed request is retried; once shown, the platform records
    // it, so no later sign-in, second device or reinstall shows it again.
    private func offerInviteWelcome() {
        appSettings.pendingInvite = nil
        guard let userSession = userSessionManager.activeSession, let service = userSession.agentPlatformService else { return }
        let account = userSession.userSettings.account
        let ownUserID = userSession.clientProxy.userID
        weak var flowCoordinator = userSessionFlowCoordinator
        Task { [weak self] in
            await InviteWelcomeOffer.run(service: service,
                                         account: account,
                                         ownUserID: ownUserID,
                                         // A sign-out and another sign-in meanwhile must not get this account's welcome.
                                         isStillCurrent: { self?.userSessionManager.activeSession?.clientProxy.userID == ownUserID && flowCoordinator != nil },
                                         present: { inviter, onShown in
                                             flowCoordinator?.presentInviteWelcome(inviterUserID: inviter, onShown: onShown)
                                         })
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, lane U): whether `userID` names an account signed in on this phone, live or still
    /// restoring, and not signing out: Add account leaves for its routes.
    private func isSignedInOnThisPhone(_ userID: String?) -> Bool {
        guard let userID else { return false }
        return userSessionManager.userIDs.contains(userID) && !accountsBeingRemoved.contains(userID)
    }

    /// AGENT-PLATFORM (1.0.4): the account Back on Add account goes to: the one in front, or the next live one when it is
    /// signing out, as `leaveAddingAccount` skips it too. `nil` with none in front, or no other live one.
    private func accountToReturnToFromAddingAccount() -> String? {
        guard let activeUserID = userSessionManager.activeSession?.clientProxy.userID else { return nil }
        guard accountsBeingRemoved.contains(activeUserID) else { return activeUserID }
        return userSessionManager.userIDs.first { !accountsBeingRemoved.contains($0) && userSessionManager.session(for: $0) != nil }
    }
    
    /// AGENT-PLATFORM (1.0.4, lane U): Add account is left for a route of an account signed in on this phone, as its
    /// Cancel does, and the route is opened by the flow that comes back: in the shown account, or after a switch to its
    /// own (`handleRouteForAnotherAccount`, which waits for one still restoring and keeps an answered call across
    /// the switch). A web sign-in still up is abandoned (the person can add the account again); one already completing
    /// carries on and its account is added without being shown (`handleLeftAuthenticationFlowAction`).
    private func leaveAddingAccount(for route: PendingAppRoute) {
        if let activeUserID = userSessionManager.activeSession?.clientProxy.userID, !accountsBeingRemoved.contains(activeUserID) {
            abandonAddingAccount(for: route)
            stateMachine.tryEvent(.cancelAddingAccount(userID: activeUserID), userInfo: route)
            return
        }
        // No account in front to come back to, or it is signing out, so its flow isn't started again: the route's own
        // account is shown directly when it is live and nothing stops a switch; one still restoring is waited for, as
        // a route of another account is (`handleRestoredSession` leaves Add account then); otherwise the route goes as
        // the removal path's do.
        guard let userID = route.userID else {
            keepForNextSession(route.appRoute, userID: route.userID, awaitsRoom: route.awaitsRoom)
            return
        }
        if userSessionManager.session(for: userID) == nil {
            waitForRestore(of: route, userID: userID)
            return
        }
        guard canSwitch(toAccount: userID), !isInACall || answeredCallRoomID(openedBy: route.appRoute, userID: userID) != nil else {
            keepForNextSession(route.appRoute, userID: route.userID, awaitsRoom: route.awaitsRoom)
            return
        }
        abandonAddingAccount(for: route)
        userSessionManager.selectAccount(userID: userID)
        stateMachine.tryEvent(.cancelAddingAccount(userID: userID), userInfo: route)
    }
    
    /// AGENT-PLATFORM (1.0.4, lane U): a web sign-in still up is cancelled, and a completing one's logo taken away.
    private func abandonAddingAccount(for route: PendingAppRoute) {
        MXLog.info("Leaving Add account for an app route of \(route.userID ?? "no account").")
        authenticationFlowCoordinator?.abandon() // Cancels a web sign-in that is still up; the flow says nothing more.
        navigationRootCoordinator.setCoverCoordinator(nil) // The logo of a sign-in that was completing.
    }
    
    /// AGENT-PLATFORM (1.0.4, lane U): an action of an authentication flow a route left. Its sign-in, if it completes,
    /// adds the account signed in (its credentials are stored already) and leaves the account shown in front, so nothing
    /// switches under the route, a call among them. Anything else it says covers nothing any more.
    private func handleLeftAuthenticationFlowAction(_ action: AuthenticationFlowCoordinatorAction) {
        guard case .signInComplete(let userSession) = action else { return }
        guard let previousUserID = userSessionManager.activeSession?.clientProxy.userID else {
            handleAuthenticationFlowAction(action) // No account to stay on: shown, as any sign-in is.
            return
        }
        let userID = userSession.clientProxy.userID
        accountsSignedInBehind.insert(userID)
        // Added behind the account in front, which stays the active one; when that one is signing out the new account
        // becomes the active one, which its removal shows next. Either way it reports away before its first sync.
        let keepsInFront = !accountsBeingRemoved.contains(previousUserID) && userSessionManager.session(for: previousUserID) != nil
        MXLog.info("Adding \(userID), signed in after Add account was left for a route; \(previousUserID) \(keepsInFront ? "stays in front" : "is signing out").")
        userSessionManager.addSessionBehind(userSession, keepingInFront: keepsInFront ? previousUserID : nil)
    }
    
    /// AGENT-PLATFORM (decision 111, 1.0.3): stores a route for the session after a sign-in, but never a call. A sign-in
    /// can come much later, and a stored call would then ring the other person out of the blue. A call waits only
    /// for a flow that comes straight back: at launch (`initial`) and while clearing the cache.
    private func keepForNextSession(_ appRoute: AppRoute, userID: String?, awaitsRoom: Bool) {
        if case .call(let roomID, _) = appRoute {
            MXLog.info("Dropping a call route, no session is signed in to place it.")
            dropCall(roomID: roomID)
            return
        }
        
        pendingAppRoute = .init(appRoute: appRoute, userID: userID, awaitsRoom: awaitsRoom)
    }
    
    /// AGENT-PLATFORM (1.0.3): a dropped call may already be answered in CallKit (a VoIP launch whose session didn't
    /// restore, a ring answered while logging out). Nothing will give it a screen or media, so it ends here rather
    /// than stay live in the system UI. AGENT-PLATFORM (1.0.4): it ends as the user's decline, or its caller rang on.
    private func dropCall(roomID: String) {
        callKitService.declineCallSession(forRoomID: roomID)
    }
    
    private func handleUserSessionRoute(_ appRoute: AppRoute, userID: String?, awaitsRoom: Bool, animated: Bool, callBack: CallBackPresence? = nil) {
        guard let userSession = userSessionManager.activeSession else {
            fatalError("User session not setup")
        }
        
        // AGENT-PLATFORM (1.0.4, multi-account iOS-2): the newest route wins over one still waiting for its account.
        cancelRouteAwaitingAccount()
        
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call back is placed here, however long it was kept, unless the
        // person has left the app since it came (`CallBackPresence`). An answered call is never dropped.
        if let callBack, case .call(let roomID, _) = appRoute, callBack.isLeftBehind(appState: appMediator.appState), !callKitHasACall(inRoomID: roomID) {
            MXLog.info("Dropping a call back in \(roomID): the person has left the app since it came")
            dropCall(roomID: roomID)
            return
        }
        
        if let userID, userID != userSession.clientProxy.userID {
            // AGENT-PLATFORM (1.0.4, multi-account iOS-2): opened in its own account, where upstream drops it
            // (element-hq/element-meta#3328); never in the one shown.
            handleRouteForAnotherAccount(PendingAppRoute(appRoute: appRoute, userID: userID, awaitsRoom: awaitsRoom, callBack: callBack), userID: userID)
            return
        }
        
        if awaitsRoom, case .room(let roomID, _) = appRoute {
            userSession.clientProxy.roomsToAwait.insert(roomID)
        }
        
        userSessionFlowCoordinator?.handleAppRoute(appRoute, animated: animated)
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-2): a live account is selected and the route kept for its flow, which
    /// replays it once (`startUserSessionFlow`). One still restoring waits for its restore. One no longer signed in,
    /// or any while a call is live (a switch would end it), is dropped.
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): but for the call answered for that account, which is the live call:
    /// the switch keeps it and the account's flow joins it. A dropped call route ends what CallKit holds for it.
    private func handleRouteForAnotherAccount(_ route: PendingAppRoute, userID: String) {
        if accountsBeingRemoved.contains(userID) {
            MXLog.info("Dropping an app route for \(userID), it is signing out.")
            dropCall(of: route)
        } else if userSessionManager.session(for: userID) != nil {
            // Only a live account would be switched to, so only for one does a call stop it.
            let answeredCallRoomID = answeredCallRoomID(openedBy: route.appRoute, userID: userID)
            guard !isInACall || answeredCallRoomID != nil else {
                MXLog.info("Dropping an app route for \(userID), a call is live in the account shown.")
                showRouteToast(UntranslatedL10n.screenAccountRouteEndCallToSwitch)
                dropCall(of: route)
                return
            }
            MXLog.info("Switching to \(userID) for an app route.")
            pendingAppRoute = route
            callKeptAcrossSwitch = answeredCallRoomID
            userSessionManager.selectAccount(userID: userID)
            callKeptAcrossSwitch = nil
        } else if userSessionManager.userIDs.contains(userID) {
            waitForRestore(of: route, userID: userID)
        } else {
            MXLog.info("Dropping an app route for \(userID), it isn't signed in.")
            // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call back from Recents says why nothing opens; an answered
            // call, which CallKit holds, just ends.
            if case .call(let roomID, _) = route.appRoute, !callKitHasACall(inRoomID: roomID) {
                showRouteToast(UntranslatedL10n.screenCallBackSignInToAccount)
            }
            dropCall(of: route)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-2): a route of an account signed in but still restoring waits for its
    /// `didRestoreSession`, at most `waitForAccountRestore`, then is dropped with a toast.
    private func waitForRestore(of route: PendingAppRoute, userID: String) {
        MXLog.info("Keeping an app route until \(userID) is restored.")
        let id = UUID()
        let wait = waitForAccountRestore
        let timeout = Task { [weak self] in
            await wait()
            guard !Task.isCancelled, let self, routeAwaitingAccount?.id == id else { return }
            MXLog.info("Dropping an app route for \(userID), its session wasn't restored in time.")
            routeAwaitingAccount = nil
            dropCall(of: route) // AGENT-PLATFORM (1.0.4, multi-account iOS-3)
            // The switcher offers only a live account: one still restoring says so rather than promise a switch the
            // switcher can't offer yet.
            showRouteToast(userSessionManager.session(for: userID) != nil
                ? UntranslatedL10n.screenAccountRouteNotOpened
                : UntranslatedL10n.screenAccountRouteStillLoading)
        }
        routeAwaitingAccount = RouteAwaitingAccount(id: id, route: route, userID: userID, timeout: timeout)
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the room of the live call when `appRoute` opens it in `userID`'s
    /// account, the one it was answered for: a switch for it keeps the call. A call of the shown account isn't.
    private func answeredCallRoomID(openedBy appRoute: AppRoute, userID: String) -> String? {
        guard case .call(let roomID, _) = appRoute,
              callKitService.ongoingCallRoomIDPublisher.value == roomID,
              callKitService.ongoingCallUserID.map({ $0 == userID }) ?? true else {
            return nil
        }
        return roomID
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): an answered, held or accepted call in `roomID`, not a redial.
    private func callKitHasACall(inRoomID roomID: String) -> Bool {
        callKitService.ongoingCallRoomIDPublisher.value == roomID
            || callKitService.heldCallPublisher.value?.roomID == roomID
            || callKitService.callKitID(forRoomID: roomID) != nil
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call of ours ringing, connecting, live or held, or a call screen
    /// that CallKit doesn't have yet.
    private var isInACall: Bool {
        callKitService.hasCallInProgress
            || callKitService.ongoingCallRoomIDPublisher.value != nil
            || callKitService.heldCallPublisher.value != nil
            || userSessionFlowCoordinator?.hasCallScreen == true
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call can't switch accounts or start a sign-in, as stopping the
    /// flow ends it; says so with the route's toast.
    private func refusesToLeaveTheCall() -> Bool {
        guard isInACall else { return false }
        MXLog.info("Not leaving the account shown, a call is live.")
        showRouteToast(UntranslatedL10n.screenAccountRouteEndCallToSwitch)
        return true
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call route that isn't opened ends whatever CallKit holds for it,
    /// so an answered call isn't left without a screen.
    private func dropCall(of route: PendingAppRoute) {
        guard case .call(let roomID, _) = route.appRoute else { return }
        // A call of another account live or held in the same room is that account's, not the route's: it goes on.
        if let routeUserID = route.userID {
            let isAnotherAccounts = { (callRoomID: String?, userID: String?) in
                callRoomID == roomID && userID.map { $0 != routeUserID } ?? false
            }
            if isAnotherAccounts(callKitService.ongoingCallRoomIDPublisher.value, callKitService.ongoingCallUserID)
                || isAnotherAccounts(callKitService.heldCallPublisher.value?.roomID, callKitService.heldCallUserID) {
                MXLog.info("Not ending the call in \(roomID) for a dropped route of \(routeUserID): it is another account's")
                return
            }
        }
        dropCall(roomID: roomID)
    }
    
    private func cancelRouteAwaitingAccount() {
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call waiting for its account, replaced, ends as a stored one does.
        if let awaiting = routeAwaitingAccount {
            dropCall(of: awaiting.route)
        }
        routeAwaitingAccount?.timeout.cancel()
        routeAwaitingAccount = nil
    }
    
    /// A route waiting for an account that is signing out, or already gone, is dropped.
    private func dropRouteAwaitingAccount(userID: String) {
        guard routeAwaitingAccount?.userID == userID else { return }
        MXLog.info("Dropping an app route for \(userID), it is signing out.")
        cancelRouteAwaitingAccount()
    }
    
    /// The stored route and a route still waiting for its account go; AGENT-PLATFORM (1.0.4, lane U): but for a waiting
    /// call when `keepingAWaitingCall`.
    private func dropPendingAppRoute(reason: String, keepingAWaitingCall: Bool = false) {
        if let awaiting = routeAwaitingAccount, keepingAWaitingCall, case .call = awaiting.route.appRoute {
            MXLog.info("Keeping a call waiting for \(awaiting.userID), \(reason).")
        } else if routeAwaitingAccount != nil {
            MXLog.info("Dropping an app route waiting for its account, \(reason).")
            cancelRouteAwaitingAccount()
        }
        guard let dropped = pendingAppRoute.take() else { return }
        MXLog.info("Dropping a stored app route, \(reason).")
        if case .call(let roomID, _) = dropped.appRoute {
            dropCall(roomID: roomID)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5, review): an account signing out, or gone, from a list drawn
    /// before it went. Dropped with a log line and no toast, as a route for it is; the lists follow the sessions.
    private func canSwitch(toAccount userID: String) -> Bool {
        if accountsBeingRemoved.contains(userID) {
            MXLog.info("Not switching to \(userID), it is signing out.")
            return false
        }
        guard userSessionManager.session(for: userID) != nil else {
            MXLog.info("Not switching to \(userID), it has no live session.")
            return false
        }
        return true
    }
    
    /// One toast for a route not opened: a repeat replaces it in place instead of queueing behind it.
    private func showRouteToast(_ title: String) {
        userIndicatorController.submitIndicator(UserIndicator(id: routeToastID, title: title))
    }
    
    private var routeToastID: String {
        "\(Self.self)-AccountRoute"
    }
    
    // AGENT-PLATFORM (1.0.4): `isAccountStillSignedIn` when another account or a sign-in is shown instead.
    // AGENT-PLATFORM (1.0.4, multi-account iOS-3): `roomID` is the call answered for the account switched to, which the
    // flow's stop leaves live.
    private func stopUserSessionFlow(isAccountStillSignedIn: Bool = false, keepingCallInRoomID roomID: String? = nil) {
        actionsSubject.send(.closeSecondaryWindows)
        userIndicatorController.retractAllIndicators()
        if isAccountStillSignedIn {
            userSessionFlowCoordinator?.stopShowingAccount(keepingCallInRoomID: roomID)
        } else {
            userSessionFlowCoordinator?.stop(keepingCallInRoomID: roomID)
        }
        userSessionFlowCoordinator = nil
    }
    
    private func logout(userID: String) {
        navigationRootCoordinator.setRootCoordinator(PlaceholderScreenCoordinator(hideBrandChrome: appSettings.hideBrandChrome))
        showLoadingIndicator()
        
        // AGENT-PLATFORM (1.0.3): a logout the manager began is already tearing the session down, and its
        // `didRemoveAccount` moves on; asking again would log an error once that teardown has finished.
        if logoutStartedByManagerUserID.take() == userID {
            return
        }
        
        // The account's removal moves on to the next account or authentication.
        Task { await userSessionManager.logout(userID: userID) }
    }
    
    private func clearCache(userID: String) {
        navigationRootCoordinator.setRootCoordinator(PlaceholderScreenCoordinator(hideBrandChrome: appSettings.hideBrandChrome))
        showLoadingIndicator()
        
        // The account's restoration moves on to its flow again, or its removal to the next account or authentication.
        Task { await userSessionManager.clearCaches(userID: userID) }
    }
    
    // MARK: - User Indicators
    
    private var loadingIndicatorID: String {
        "\(Self.self)-Loading"
    }
    
    private func showLoadingIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorID,
                                                              type: .modal,
                                                              title: L10n.commonLoading,
                                                              persistent: true))
    }
    
    private func hideLoadingIndicator() {
        userIndicatorController.retractIndicatorWithId(loadingIndicatorID)
    }
    
    private func showLoginErrorToast() {
        userIndicatorController.submitIndicator(UserIndicator(title: "Failed logging in"))
    }
}

// MARK: - Call backs to a bare room (1.0.4, multi-account iOS-3)

extension RootFlowCoordinator {
    /// A call back the system delivers (`AppCoordinator.deliverCallBack`), once the client services resume. It is
    /// dropped, and the services pause again, only if the person has left the app since it came: the app is in the
    /// background now and was in the foreground at some point after it came. One delivered to an app in the background
    /// that hasn't come to the foreground since (Siri or CarPlay on a locked phone) is placed, as is one through a
    /// bounce out and back.
    func deliverCallBack(_ callBack: AppCoordinator.CallBack,
                         animated: Bool,
                         resumingServices resume: () async -> Void,
                         pausingServices pause: () -> Void) async {
        let presence = CallBackPresence(appState: appMediator.appState, notificationCenter: notificationCenter)
        await resume()
        guard !presence.isLeftBehind(appState: appMediator.appState) else {
            MXLog.info("Dropping a call back: the person left the app while it was delivered")
            pause()
            return
        }
        handleCallBack(callBack, animated: animated, presence: presence)
    }
    
    /// A call back from Recents or Siri (`AppCoordinator.callBack(for:…)`): a call to place in its account, a bare room
    /// to find the account of, or why there is none. `presence` is since its delivery, now when `nil`.
    func handleCallBack(_ callBack: AppCoordinator.CallBack, animated: Bool, presence: CallBackPresence? = nil) {
        let presence = presence ?? CallBackPresence(appState: appMediator.appState, notificationCenter: notificationCenter)
        switch callBack {
        case .details(let details):
            MXLog.info("Calling back in \(details.roomID)")
            placeCallBack(.call(roomID: details.roomID, isVoiceCall: details.isVoiceCall), userID: details.userID, animated: animated, presence: presence)
        case .room(let roomID, let isVoiceCall):
            handleCallBack(toRoom: roomID, isVoiceCall: isVoiceCall, animated: animated, presence: presence)
        case .accountSignedOut:
            MXLog.info("Not calling back: the Recents entry's account isn't signed in")
            cancelCallBackResolution()
            showRouteToast(UntranslatedL10n.screenCallBackSignInToAccount)
        case .openTheChat:
            MXLog.info("Not calling back: the Recents entry doesn't say which account's chat it is")
            cancelCallBackResolution()
            showRouteToast(UntranslatedL10n.screenCallBackOpenChat)
        }
    }
    
    /// A call back to a room naming no account (one account signed in at the call, or 1.0.3). With one account signed
    /// in it opens there. With several it waits for every account to restore (`waitForAccountRestore`, 10 s), then
    /// checks each for the room, at most `callBackRoomCheckTimeout` each, and calls back in the one that has it joined.
    /// With none, several, an account whose check didn't answer, or a restore that didn't come, it places nothing and
    /// says to open the chat: never a guess. It shows the loading indicator meanwhile, and the person doing anything
    /// else drops it: another tap or route, an account action, or a call ringing or starting. Leaving the app drops it
    /// when it would be placed (`CallBackPresence`).
    private func handleCallBack(toRoom roomID: String, isVoiceCall: Bool, animated: Bool, presence: CallBackPresence) {
        cancelCallBackResolution()
        let route = AppRoute.call(roomID: roomID, isVoiceCall: isVoiceCall)
        guard userSessionManager.userIDs.count > 1 else {
            // AGENT-PLATFORM (1.0.4, lane U): the one account signed in is the call back's, named so that Add account
            // is left for it (`isSignedInOnThisPhone`); elsewhere a route naming the shown account is one naming none.
            placeCallBack(route, userID: userSessionManager.userIDs.first, animated: animated, presence: presence)
            return
        }
        // The newest tap wins over a route still waiting for its account.
        cancelRouteAwaitingAccount()
        let wasInACall = isInACall
        // Its own indicator, after a moment: a fast call back shows nothing, and the one it replaced can't retract it.
        let indicatorID = "\(Self.self)-CallBack-\(UUID().uuidString)"
        callBackIndicatorID = indicatorID
        userIndicatorController.submitIndicator(UserIndicator(id: indicatorID, type: .modal, title: L10n.commonLoading, persistent: true),
                                                delay: Self.callBackIndicatorDelay)
        // A ring that comes, or a call that starts, is never dialled over.
        callBackInterruption = callKitService.ongoingCallRoomIDPublisher
            .dropFirst()
            .filter { $0 != nil }
            .map { _ in () }
            .merge(with: callKitService.actions.filter { if case .receivedIncomingCallRequest = $0 { true } else { false } }.map { _ in () })
            .sink { [weak self] _ in
                MXLog.info("Dropping the call back in \(roomID): a call is ringing or started")
                self?.cancelCallBackResolution()
            }
        callBackResolution = Task { [weak self] in
            let owner = await self?.accountJoined(toRoom: roomID)
            guard !Task.isCancelled, let self else {
                MXLog.info("Dropping the call back in \(roomID): something else happened during its lookup")
                return
            }
            endCallBackResolution()
            guard let owner else {
                MXLog.info("Not calling back in \(roomID): no single signed-in account is known to have it joined")
                showRouteToast(UntranslatedL10n.screenCallBackOpenChat)
                return
            }
            // A call screen opened by hand meanwhile counts too, though CallKit may not have its call yet.
            guard wasInACall || !isInACall else {
                MXLog.info("Dropping the call back in \(roomID): a call started during its lookup")
                return
            }
            placeCallBack(route, userID: owner, animated: animated, presence: presence)
        }
    }
    
    func cancelCallBackResolution() {
        guard callBackResolution != nil else { return }
        callBackResolution?.cancel()
        endCallBackResolution()
    }
    
    private func endCallBackResolution() {
        callBackResolution = nil
        callBackInterruption = nil
        if let callBackIndicatorID {
            userIndicatorController.retractIndicatorWithId(callBackIndicatorID)
        }
        callBackIndicatorID = nil
    }
    
    /// A call back's route, kept as a call back wherever it waits (`handleUserSessionRoute` drops it there).
    private func placeCallBack(_ route: AppRoute, userID: String?, animated: Bool, presence: CallBackPresence) {
        handleAppRoute(route, userID: userID, awaitsRoom: false, animated: animated, callBack: presence)
    }
    
    /// How long a call back resolves before the loading indicator shows.
    static let callBackIndicatorDelay = Duration.milliseconds(500)
    
    /// The one signed-in account that has `roomID` joined, once every account is live; `nil` for none, several, an
    /// account whose check didn't answer, accounts still restoring at the bound, or a cancelled call back.
    private func accountJoined(toRoom roomID: String) async -> String? {
        guard await waitForEveryAccountToRestore(), !Task.isCancelled else { return nil }
        var owners: [String] = []
        for userID in userSessionManager.userIDs {
            guard !Task.isCancelled, let clientProxy = userSessionManager.session(for: userID)?.clientProxy else { return nil }
            switch await hasJoined(roomID, clientProxy: clientProxy) {
            case true?:
                owners.append(userID)
            case false?:
                break
            case nil:
                MXLog.info("Not calling back in \(roomID): \(userID)'s check didn't answer in time")
                return nil
            }
        }
        return owners.count == 1 ? owners.first : nil
    }
    
    private var everyAccountIsLive: Bool {
        userSessionManager.userIDs.allSatisfy { userSessionManager.session(for: $0) != nil }
    }
    
    /// Whether every signed-in account restored within `waitForAccountRestore`. A failed restore removes its account,
    /// and the rest are looked at again.
    private func waitForEveryAccountToRestore() async -> Bool {
        let answer = FirstAnswer()
        let restores = userSessionManager.callbacksPublisher.sink { [weak self] _ in
            if self?.everyAccountIsLive == true { answer.give(true) }
        }
        if everyAccountIsLive { answer.give(true) }
        let wait = waitForAccountRestore
        let bound = Task {
            await wait()
            answer.give(false)
        }
        let restored = await withTaskCancellationHandler { await answer.value() } onCancel: { answer.give(false) }
        bound.cancel()
        restores.cancel()
        return restored == true
    }
    
    /// Whether `clientProxy`'s account has `roomID` joined: its room list's summary when it has the room, else a room
    /// lookup bounded by `callBackRoomCheckTimeout`. `nil` when the lookup doesn't answer in time: unknown, which
    /// blocks the call back. Its late answer is dropped.
    private func hasJoined(_ roomID: String, clientProxy: ClientProxyProtocol) async -> Bool? {
        if let summary = clientProxy.roomSummaryForIdentifier(roomID) {
            return summary.isJoined
        }
        let answer = FirstAnswer()
        let lookup = Task {
            if case .joined = await clientProxy.roomForIdentifier(roomID) {
                answer.give(true)
            } else {
                answer.give(false)
            }
        }
        let timeout = callBackRoomCheckTimeout
        let bound = Task {
            try? await Task.sleep(for: timeout)
            answer.give(nil)
        }
        // Not cut short by a newer route: the call back checks it is still wanted once the checks are done.
        let joined = await answer.value()
        lookup.cancel()
        bound.cancel()
        return joined
    }
}

/// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the first of several answers, to one waiter, also when it came before
/// the wait. An answer may be "unknown" (`nil`).
private final nonisolated class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Bool??
    private var waiter: CheckedContinuation<Bool?, Never>?
    
    func give(_ value: Bool?) {
        let waiter: CheckedContinuation<Bool?, Never>? = lock.withLock {
            guard answer == nil else { return nil }
            answer = .some(value)
            defer { self.waiter = nil }
            return self.waiter
        }
        waiter?.resume(returning: value)
    }
    
    func value() async -> Bool? {
        await withCheckedContinuation { continuation in
            let given: Bool?? = lock.withLock {
                if let answer { return answer }
                waiter = continuation
                return nil
            }
            if let given {
                continuation.resume(returning: given)
            }
        }
    }
}

/// AGENT-PLATFORM (1.0.4, multi-account iOS-3): whether the person has been in the app since a call back came, which
/// decides whether it is still wanted when it is placed: it is dropped only when the app is in the background then
/// and was in the foreground (active or inactive) at some point after it came. A cold launch into the background, as
/// Siri or CarPlay on a locked phone do, never was, and its call back is placed.
final class CallBackPresence {
    private(set) var hasBeenInTheForeground: Bool
    private var cancellables: [AnyCancellable] = []
    
    init(appState: UIApplication.State, notificationCenter: NotificationCenter) {
        hasBeenInTheForeground = appState != .background
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            cancellables.append(notificationCenter.publisher(for: name).sink { [weak self] _ in self?.hasBeenInTheForeground = true })
        }
    }
    
    /// The person left the app after this call back came, so it isn't placed.
    func isLeftBehind(appState: UIApplication.State) -> Bool {
        appState == .background && hasBeenInTheForeground
    }
}
