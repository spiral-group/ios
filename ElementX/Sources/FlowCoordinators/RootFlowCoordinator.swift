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
    let userSessionManager: UserSessionManagerProtocol // AGENT-PLATFORM (1.0.5): not private, for `RootFlowCoordinator+PhoneBook`.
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
    private let ageCheckService: AgeCheckService? // AGENT-PLATFORM (1.0.5)
    
    private(set) var authenticationFlowCoordinator: AuthenticationFlowCoordinator? // AGENT-PLATFORM (1.0.4, lane U): readable by tests.
    private(set) var userSessionFlowCoordinator: UserSessionFlowCoordinator? // AGENT-PLATFORM (1.0.4): readable by tests.
    /// The share sheet picking the rooms a share without one goes to, above the shown account. Readable by tests.
    private(set) var shareSheetFlowCoordinator: ShareSheetFlowCoordinator?
    /// AGENT-PLATFORM (1.0.5): the newest share without a room, waiting for a modal the route leaves up (a recovery
    /// key, a PIN being set) to close: the share sheet on the root would close it.
    private var shareWaitingForKeptModal: ShareExtensionPayload?
    private var keptModalWatch: UUID? // AGENT-PLATFORM (1.0.5): the one watch that may show it; older ones do nothing.
    private(set) var noticeFlowCoordinator: SpiralNoticeFlowCoordinator? // AGENT-PLATFORM (1.0.5): readable by tests.
    /// AGENT-PLATFORM (1.0.5, Q9): upstream's screen for the accounts the server signed out, in a cover over the root.
    /// Readable by tests.
    private(set) var remoteLogoutFlowCoordinator: RemoteLogoutFlowCoordinator?
    /// AGENT-PLATFORM (1.0.5, Q9 review): accounts the server signed out, not told yet: they wait while anything is
    /// presented above the root (`isAnythingPresentedAboveTheRoot`). Readable by tests.
    private(set) var remoteLogoutsWaiting: [UserSessionDetails] = []
    private var remoteLogoutWatch: UUID? // AGENT-PLATFORM (1.0.5, Q9 review): the one watch that may show them.
    /// AGENT-PLATFORM (1.0.5, hardening): holds the notice while the root's own sheet that a sign-out closed is still
    /// going (`holdRemoteLogoutsForTheDismissal`).
    private var remoteLogoutDismissalHold: UUID?
    private var remoteLogoutCancellable: AnyCancellable? // AGENT-PLATFORM (1.0.5, Q9 review): the shown flow's actions.
    
    /// AGENT-PLATFORM (1.0.5, Q9): a link from outside finding its account, or asking which (`PermalinkChoice`).
    fileprivate var permalinkChoice = PermalinkChoice()
    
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
        /// AGENT-PLATFORM (1.0.5): the closed app's screen is the root, with no account's flow behind it.
        case notice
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
        /// AGENT-PLATFORM (1.0.5): leave whatever is shown for the closed app's screen.
        case showNotice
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
    
    /// AGENT-PLATFORM (1.0.5): the account the sign-out question is up for.
    private var signOutQuestionUserID: String?
    /// AGENT-PLATFORM (1.0.5): the shown account's sign-out is asked about or running.
    private var isSignOutOnItsWay = false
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
    private(set) var accountsBeingRemoved: Set<String> = []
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
    
    /// AGENT-PLATFORM (1.0.5): see `isOnlyDevice(_:)`. Internal, for tests.
    var recoveryStateWait = Duration.seconds(5)
    
    /// AGENT-PLATFORM (1.0.5): how long a dismissal over the tabs is given to end before the root presents. Internal, for
    /// tests.
    var keptModalDismissalDelay = Duration.milliseconds(500)
    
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
    
    /// AGENT-PLATFORM (1.0.5): whether to sign out although the server can't be told, for this flow and the notice's.
    private let signOutQuestion: SignOutQuestionProtocol
    
    /// AGENT-PLATFORM (1.0.5, Brief 0088): the way back from the page that confirms a phone number, a link's from outside too.
    private(set) lazy var phoneLinkReturns = PhoneLinkReturns(userSessionManager: userSessionManager,
                                                              isAppLockEnabled: { [appLockService] in appLockService.isEnabled },
                                                              isAppClosed: { [weak self] in self?.isClosed ?? false },
                                                              showNumber: { [weak self] in self?.showPhoneNumber(userID: $0) },
                                                              sayRefusal: { [weak self] in self?.showPhoneLinkRefusal($0) })
    private var phoneLinkRefusal: Task<Void, Never>?
    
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
         notificationCenter: NotificationCenter = .default, // AGENT-PLATFORM (1.0.4, multi-account iOS-3)
         ageCheckService: AgeCheckService? = nil, // AGENT-PLATFORM (1.0.5)
         signOutQuestion: SignOutQuestionProtocol? = nil) { // AGENT-PLATFORM (1.0.5)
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
        self.ageCheckService = ageCheckService // AGENT-PLATFORM (1.0.5)
        self.signOutQuestion = signOutQuestion ?? SignOutQuestion { appMediator.windowManager.mainWindow } // AGENT-PLATFORM (1.0.5)
        
        stateMachine = .init(state: .initial)
        configureStateMachine()
        
        setupSubscriptions()
        observeClosedApp() // AGENT-PLATFORM (1.0.5): last, so a launch that finds the app closed shows nothing else first.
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
        guard !isDropped(appRoute) else { return } // AGENT-PLATFORM (1.0.5)
        cancelCallBackResolution() // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a newer route wins.
        dropPermalink() // AGENT-PLATFORM (1.0.5, Q9): over a link still finding its account, or asking which, too.
        switch appRoute {
        case .authentication:
            // AGENT-PLATFORM (1.0.5): an app that opened again before its start has shown the sign-in already.
            if case .authenticationFlow(isAddingAccount: false) = stateMachine.state { break }
            stateMachine.tryEvent(.startAuthentication(isAddingAccount: false))
        case .inviteLink: // AGENT-PLATFORM (Brief 0073): Spiral's invitation, where upstream has `.accountProvisioningLink`
            cancelRouteAwaitingAccount() // AGENT-PLATFORM (1.0.4): the newest route wins.
            switch stateMachine.state {
            case .initial, .notice: // AGENT-PLATFORM (1.0.5): open again, the notice waits for an account to restore.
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
            dropShareWaitingForKeptModal() // AGENT-PLATFORM (1.0.5): as every route does.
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
             .approvalDetail, .publicProfile, .catalogTemplate, .aiConsentSettings, .phoneNumberSettings, .refusedCall, .feedPost, .feedNotices:
            if case .share(let payload) = appRoute, let userID, !userSessionManager.userIDs.contains(userID) {
                // The suggested room can't be used, so ask where to share with an account that's signed in.
                MXLog.info("Received a share suggested for an unknown user: \(userID), asking where to share instead.")
                handleAppRoute(.share(payload.withoutDestination()), userID: nil, awaitsRoom: false, animated: animated, callBack: callBack)
                return
            }
            // AGENT-PLATFORM (1.0.4): the newest route wins over one still waiting for its account, however it is kept.
            cancelRouteAwaitingAccount()
            switch stateMachine.state {
            case .initial, .notice: // AGENT-PLATFORM (1.0.5)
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
        case .initial, .clearingCache, .loggingOut, .notice: // AGENT-PLATFORM (1.0.5)
            break
        case .authenticationFlow:
            authenticationFlowCoordinator?.clearRoute(animated: animated)
        case .userSessionFlow:
            userSessionFlowCoordinator?.clearRoute(animated: animated)
        }
        
        navigationRootCoordinator.setRootCoordinator(nil, animated: animated)
    }
    
    /// AGENT-PLATFORM (1.0.5): `threadRootEventID` is the thread the message is in, if it is in one.
    func isDisplayingRoomScreen(withRoomID roomID: String, threadRootEventID: String?) -> Bool {
        guard case .userSessionFlow = stateMachine.state else { return false }
        
        return userSessionFlowCoordinator?.isDisplayingRoomScreen(withRoomID: roomID, threadRootEventID: threadRootEventID) ?? false
    }
    
    // MARK: - Private
    
    // swiftlint:disable:next function_body_length - AGENT-PLATFORM (1.0.5): the notice's transitions.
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
                
            case (_, .showNotice): // AGENT-PLATFORM (1.0.5)
                .notice
            case (.notice, .startAuthentication(let isAddingAccount)): // AGENT-PLATFORM (1.0.5)
                .authenticationFlow(isAddingAccount: isAddingAccount)
            case (.notice, .startUserSession(let userID)): // AGENT-PLATFORM (1.0.5)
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
                closeShareSheet() // AGENT-PLATFORM (Element X 26.12.3 sync)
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
            case (let fromState, .showNotice, .notice): // AGENT-PLATFORM (1.0.5)
                leave(fromState)
                startNoticeFlow()
            case (.notice, .startAuthentication(let isAddingAccount), .authenticationFlow): // AGENT-PLATFORM (1.0.5)
                noticeFlowCoordinator = nil
                startAuthenticationFlow(isAddingAccount: isAddingAccount)
            case (.notice, .startUserSession, .userSessionFlow): // AGENT-PLATFORM (1.0.5)
                noticeFlowCoordinator = nil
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
                case .didSelectAccount(let userID, _): // AGENT-PLATFORM (1.0.4): each account's flow starts as Spiral's root does.
                    handleSelectedAccount(userID: userID)
                case .willRemoveAccount(let userID): // AGENT-PLATFORM (1.0.3)
                    handleAccountWillBeRemoved(userID: userID)
                case .didRemoveAccount(let userID, let error):
                    handleRemovedAccount(userID: userID, error: error)
                }
            }
            .store(in: &cancellables)
        observeCallsCoveringTheApp() // AGENT-PLATFORM (1.0.5)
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
            // AGENT-PLATFORM (1.0.5): so does a call back to a bare room still being resolved, which goes on waiting for
            // every account to restore; the selection's `handleSelectedAccount` dropped it silently.
            if userID != userSessionManager.activeSession?.clientProxy.userID {
                let stillWaiting = routeAwaitingAccount.take()
                let stillResolving = callBackResolution.take()
                userSessionManager.selectAccount(userID: userID, animated: true)
                routeAwaitingAccount = stillWaiting
                callBackResolution = stillResolving
            }
            stateMachine.tryEvent(.startUserSession(userID: userID))
        case .notice: // AGENT-PLATFORM (1.0.5)
            leaveNoticeIfOpen()
        default:
            break
        }
    }
    
    private func handleSelectedAccount(userID: String) {
        // AGENT-PLATFORM (1.0.4): the account the person picked wins over a tapped push still waiting for its own.
        cancelRouteAwaitingAccount()
        cancelCallBackResolution()
        dropPermalink() // AGENT-PLATFORM (1.0.5, Q9)
        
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
        // AGENT-PLATFORM (1.0.5): going some other way than by its answer (the server ended the session, a forgotten PIN).
        if signOutQuestionUserID == userID {
            signOutQuestion.withdraw()
        }
        // AGENT-PLATFORM (1.0.5, hardening): the root's sheet this closes, unanimated (the link's «Choose account», the
        // share sheet), is still going when `didRemoveAccount` comes, maybe at once: the notice waits for it, as for any.
        let rootSheet = navigationRootCoordinator.sheetCoordinator
        defer {
            if rootSheet != nil, navigationRootCoordinator.sheetCoordinator == nil {
                holdRemoteLogoutsForTheDismissal()
            }
        }
        // AGENT-PLATFORM (1.0.4): its routes are dropped from now on, a waiting one too.
        accountsBeingRemoved.insert(userID)
        dropRouteAwaitingAccount(userID: userID)
        cancelCallBackResolution()
        dropPermalink(boundTo: userID) // AGENT-PLATFORM (1.0.5, Q9; hardening: only a link that needs that account)
        refreshPermalinkSheetSessions() // AGENT-PLATFORM (1.0.5, hardening): a sheet kept stops offering it.
        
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
        case .notice: // AGENT-PLATFORM (1.0.5)
            leaveNoticeIfOpen()
        default:
            break
        }
        
        // Shown after the transition, as stopping a user session flow retracts every indicator.
        switch error {
        case .remoteLogout(let userSessionDetails):
            showRemoteLogout(userSessionDetails) // AGENT-PLATFORM (1.0.5, Q9): upstream 26.12.3's screen, wired.
        case .failedRestoringSession:
            showLoginErrorToast()
        case .none:
            break
        }
    }
    
    private func startAuthenticationFlow(isAddingAccount: Bool) {
        targetContext.startAuthentication()
        appHooks.rootFlowHook.configure(for: .authentication)
        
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
                                                        userIndicatorController: userIndicatorController,
                                                        ageCheckService: ageCheckService) // AGENT-PLATFORM (1.0.5)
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
        appHooks.rootFlowHook.configure(for: .userSession(userSession))
        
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
                                                  linkMetadataProvider: LinkMetadataProvider(userSession: userSession),
                                                  appMediator: appMediator,
                                                  analytics: analyticsService,
                                                  userIndicatorController: userIndicatorController,
                                                  stateMachineFactory: StateMachineFactory(),
                                                  signOutDeletedAccount: { [weak self] userID in self?.signOutDeletedAccount(userID: userID) }, // AGENT-PLATFORM (1.0.4 R1)
                                                  setRemovalExpected: { [weak self] expected, userID in // AGENT-PLATFORM (1.0.5, Q9 review)
                                                      self?.userSessionManager.setRemovalExpected(expected, userID: userID)
                                                  },
                                                  hasSeveralAccounts: { [weak self] in (self?.userSessionManager.userIDs.count ?? 0) > 1 }, // AGENT-PLATFORM (1.0.5)
                                                  phoneLinkReturned: { [weak self] in self?.phoneLinkReturns.receive($0, isPageShown: true) }) // AGENT-PLATFORM (1.0.5)
        
        let tabsStep = Signposter.beginLaunchStep(.tabs) // AGENT-PLATFORM (1.0.5)
        let coordinator = UserSessionFlowCoordinator(isNewLogin: isNewLogin,
                                                     startsChatsFirst: isAppLaunch, // AGENT-PLATFORM (1.0.5)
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
        tabsStep.end() // AGENT-PLATFORM (1.0.5)
        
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
            if isClosed { // AGENT-PLATFORM (1.0.5): signed in to export or delete: back to the card, never to the chats.
                accountsSignedInBehind.insert(userSession.clientProxy.userID) // A new login once the app opens.
                authenticationFlowCoordinator = nil
                showNotice()
                return
            }
            stateMachine.tryEvent(.startUserSession(userID: userSession.clientProxy.userID))
        case .cancelAddingAccount where isClosed: // AGENT-PLATFORM (1.0.5)
            authenticationFlowCoordinator = nil
            showNotice()
        case .cancelAddingAccount:
            if let userID = accountToReturnToFromAddingAccount() { // AGENT-PLATFORM (1.0.4)
                if userID != userSessionManager.activeSession?.clientProxy.userID {
                    // AGENT-PLATFORM (1.0.5): Back skipping the account signing out picks the next one for the person, not
                    // over a call answered for an account still restoring: the waiting route outlives the selection's
                    // `handleSelectedAccount`, and the Cancel below keeps it if it is a call, as a plain Back does.
                    let stillWaiting = routeAwaitingAccount.take()
                    userSessionManager.selectAccount(userID: userID, animated: true)
                    routeAwaitingAccount = stillWaiting
                }
                stateMachine.tryEvent(.cancelAddingAccount(userID: userID))
            } else if !userSessionManager.userIDs.isEmpty, userSessionManager.userIDs.allSatisfy(accountsBeingRemoved.contains) {
                // AGENT-PLATFORM (1.0.4): every account is signing out, so the sign-in their removal ends on comes now.
                MXLog.info("Cancelled adding account while every account signs out.")
                stateMachine.tryEvent(.startAuthentication(isAddingAccount: false))
            } else if let userID = userSessionManager.activeSession?.clientProxy.userID, accountsBeingRemoved.contains(userID) {
                // AGENT-PLATFORM (1.0.4): the account in front signs out while the others restore. Its placeholder is
                // shown, not its flow, until the first of them restores (`handleRestoredSession`); a call waiting for one
                // is placed there then. AGENT-PLATFORM (1.0.5): a Back that switches to a live account keeps it waiting
                // too (above).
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
            userSessionManager.selectAccount(userID: userID, animated: true)
        case .logout:
            signOutShownAccount() // AGENT-PLATFORM (1.0.5): the person asked, so they hear when the server can't be told.
        case .logoutWithNoServer: // AGENT-PLATFORM (1.0.5)
            signOutShownAccountWithNoServer()
        case .accountDeactivated:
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
        (appSettings.pendingInvite, appSettings.deadInvitation) = (nil, nil)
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
        userSessionManager.selectAccount(userID: userID, animated: true)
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
        dropPermalink() // AGENT-PLATFORM (1.0.5, Q9): and over a link still finding its account, or asking which.
        
        // AGENT-PLATFORM (1.0.5, Q9, Element X 26.12.3): a link from outside that names no account, with several signed
        // in, opens in the most recently shown one that has its room (or a chat with its person), or asks which.
        if userID == nil, needsAccountChoice(appRoute) {
            chooseAccount(forPermalink: appRoute, animated: animated)
            return
        }
        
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
        
        // Element X 26.12.3: a share without a room picks its rooms (and account) in the root's share sheet.
        if case .share(let payload) = appRoute, payload.roomID == nil {
            startShareSheetFlow(for: payload, animated: animated)
            return
        }

        if case .call(let roomID, _) = appRoute {
            // AGENT-PLATFORM (1.0.5): a call doesn't replace a share, which waits for it. One that asks first comes later or
            // never: its screen closes the share then (`observeCallsCoveringTheApp`).
            if userSessionFlowCoordinator?.asksBeforeCalling(in: roomID) != true { yieldShareSheetToCall() }
        } else {
            if shareSheetFlowCoordinator != nil {
                navigationRootCoordinator.setSheetCoordinator(nil) // The route replaces it.
            }
            dropShareWaitingForKeptModal() // AGENT-PLATFORM (1.0.5): so does a share still waiting.
        }

        userSessionFlowCoordinator?.handleAppRoute(appRoute, animated: animated)
    }
    
    // MARK: - Sharing
    
    /// Shows the share sheet above the shown account's screens, to pick the rooms the payload is shared to.
    private func startShareSheetFlow(for payload: ShareExtensionPayload, animated: Bool) {
        // AGENT-PLATFORM (1.0.5): a modal the route leaves up stays, and the share waits for it, as before the sync.
        // AGENT-PLATFORM (1.0.5, Q9 review): and for the remote logout notice, the root's own cover.
        if let userSessionFlowCoordinator, userSessionFlowCoordinator.keepsAModalAboveTheTabs || isRemoteLogoutShown {
            MXLog.info("A share waits for the modal over the tabs to close.")
            shareWaitingForKeptModal = payload
            watchKeptModal(of: userSessionFlowCoordinator)
            return
        }
        dropShareWaitingForKeptModal() // AGENT-PLATFORM (1.0.5): this newer share shows instead.
        
        userSessionFlowCoordinator?.clearRoute(animated: animated)
        
        guard let userSession = userSessionManager.activeSession else {
            MXLog.error("Cannot present the share sheet without an active session.")
            return
        }
        
        forgetPermalinkSheet() // AGENT-PLATFORM (1.0.5, Q9): the share sheet takes its place.
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = ShareSheetFlowCoordinator(payload: payload,
                                                    userSession: userSession,
                                                    sessionsPublisher: userSessionManager.sessionsPublisher,
                                                    navigationStackCoordinator: stackCoordinator,
                                                    appMediator: appMediator,
                                                    userIndicatorController: userIndicatorController)
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .finished(let result):
                    navigationRootCoordinator.setSheetCoordinator(nil)
                    
                    switch result {
                    case .dismissed:
                        break
                    case .roomWithPayload(let roomID, let userID):
                        handleUserSessionRoute(.share(payload.withRoomID(roomID)), userID: userID, awaitsRoom: false, animated: animated)
                    case .room(let roomID, let userID):
                        handleUserSessionRoute(.room(roomID: roomID, via: []), userID: userID, awaitsRoom: false, animated: animated)
                    case .roomList(let userID):
                        handleUserSessionRoute(.roomList, userID: userID, awaitsRoom: false, animated: animated)
                    }
                }
            }
            .store(in: &cancellables)
        
        shareSheetFlowCoordinator = coordinator
        coordinator.start(animated: animated)
        
        navigationRootCoordinator.setSheetCoordinator(stackCoordinator, animated: animated) { [weak self, weak coordinator] in
            // AGENT-PLATFORM (Element X 26.12.3 sync): only this sheet's own end forgets it, not a newer share's.
            guard let self, shareSheetFlowCoordinator === coordinator else { return }
            shareSheetFlowCoordinator = nil
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): watches `flow`'s modals while a share waits for them. A newer watch, or a drop, ends
    /// this one. Returns the watch, which stays the current one until something it reads changes.
    @discardableResult
    private func watchKeptModal(of flow: UserSessionFlowCoordinator) -> UUID {
        let watch = UUID()
        keptModalWatch = watch
        withObservationTracking {
            _ = flow.keepsAModalAboveTheTabs
            _ = isRemoteLogoutShown // AGENT-PLATFORM (1.0.5, Q9 review)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.keptModalWatch == watch else { return }
                self.keptModalWatch = nil
                await self.showShareWaitingForKeptModal()
            }
        }
        return watch
    }
    
    /// AGENT-PLATFORM (1.0.5): the waiting share's sheet, once no modal is kept over the shown account's tabs. It comes
    /// a moment after the last one goes, so that one's dismissal is over before the root presents. The delay runs
    /// under a fresh watch: a modal that opens (and closes) meanwhile starts it again from its own close.
    private func showShareWaitingForKeptModal() async {
        guard shareWaitingForKeptModal != nil else { return }
        guard let flow = userSessionFlowCoordinator else {
            dropShareWaitingForKeptModal()
            return
        }
        let watch = watchKeptModal(of: flow)
        guard !flow.keepsAModalAboveTheTabs, !isRemoteLogoutShown else { return } // The watch calls back when it closes.
        try? await Task.sleep(for: keptModalDismissalDelay)
        // Something changed meanwhile (that watch's call takes over), the share was dropped, or a newer one came.
        guard keptModalWatch == watch else { return }
        keptModalWatch = nil
        guard let payload = shareWaitingForKeptModal else { return }
        shareWaitingForKeptModal = nil
        MXLog.info("The modal over the tabs closed, showing the share that waited for it.")
        startShareSheetFlow(for: payload, animated: true) // Waits again if the shown account keeps a modal up now.
    }
    
    /// AGENT-PLATFORM (1.0.5, Q9 review): the remote logout notice is up in the root's cover, which the share sheet
    /// can't present over. Observable.
    private var isRemoteLogoutShown: Bool {
        navigationRootCoordinator.fullScreenCoverCoordinator != nil
    }
    
    /// AGENT-PLATFORM (1.0.5): what ends the share sheet ends a share waiting for it too, and the watch with it.
    private func dropShareWaitingForKeptModal() {
        keptModalWatch = nil
        guard shareWaitingForKeptModal != nil else { return }
        MXLog.info("Dropping the share that waited for a modal over the tabs.")
        shareWaitingForKeptModal = nil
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
            userSessionManager.selectAccount(userID: userID, animated: true)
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
    var isInACall: Bool {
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
    func showRouteToast(_ title: String) {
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
        // AGENT-PLATFORM (Element X 26.12.3 sync): the share sheet shares with the shown account's session, so it goes
        // when that account is removed. The stop of a switch leaves it to the route the switch carries (a push or a
        // call for the other account), whose replay closes it in `handleUserSessionRoute`, as upstream's does.
        if !isAccountStillSignedIn {
            closeShareSheet()
        }
        dropShareWaitingForKeptModal() // AGENT-PLATFORM (1.0.5): it waits for this flow's modal, gone with the flow.
        dropPermalink() // AGENT-PLATFORM (1.0.5, Q9): only a route or its own choice switch with it up.
        if isAccountStillSignedIn {
            userSessionFlowCoordinator?.stopShowingAccount(keepingCallInRoomID: roomID)
        } else {
            userSessionFlowCoordinator?.stop(keepingCallInRoomID: roomID)
        }
        userSessionFlowCoordinator = nil
    }
    
    /// AGENT-PLATFORM (Element X 26.12.3 sync): no share continues once its account is removed or a sign-in is shown.
    private func closeShareSheet() {
        dropShareWaitingForKeptModal() // AGENT-PLATFORM (1.0.5)
        guard shareSheetFlowCoordinator != nil else { return }
        shareSheetFlowCoordinator = nil
        navigationRootCoordinator.setSheetCoordinator(nil, animated: false)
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

// MARK: - A call wins over the share sheet (1.0.5)

// AGENT-PLATFORM (1.0.5): the share sheet is the root's, above everything the account's flow shows, the call's ring and
// screen included. A call needing the screen closes it, and its share waits for the call as for a kept modal.
private extension RootFlowCoordinator {
    /// Yields the share sheet whenever the shown account's call is about to cover the app: its in-app ring presenting,
    /// its screen coming up or brought back full screen (a picture-in-picture restore). Posted before the ring's cover
    /// is set, so the sheet goes in the same pass and the cover can present.
    func observeCallsCoveringTheApp() {
        NotificationCenter.default.publisher(for: .callScreenWillCoverTheApp)
            .sink { [weak self] notification in
                guard let self, let flow = userSessionFlowCoordinator, notification.object as? UserSessionFlowCoordinator === flow else { return }
                yieldShareSheetToCall()
                yieldPermalinkSheetToCall() // AGENT-PLATFORM (1.0.5, Q9): it waits for the call, as a share does.
                yieldRemoteLogoutToCall()
            }
            .store(in: &cancellables)
    }
    
    /// Closes the share sheet at once, unanimated, and keeps its payload as the share waiting for a kept modal: it shows
    /// again, fresh, once the call goes to its bar or floating window, or ends. The picked rooms aren't kept. A share
    /// already going out isn't kept: its send goes on, and offering it again would send it twice.
    func yieldShareSheetToCall() {
        guard let coordinator = shareSheetFlowCoordinator else { return }
        let isSending = coordinator.isSending // Read before the close, which stops a preview's preparation.
        shareSheetFlowCoordinator = nil
        navigationRootCoordinator.setSheetCoordinator(nil, animated: false)
        guard !isSending else {
            MXLog.info("A call needs the screen, closing the share sheet; its send goes on.")
            return
        }
        MXLog.info("A call needs the screen, the share sheet waits for it.")
        shareWaitingForKeptModal = coordinator.payload
        // Watched from the next pass, when the ring, the screen or its open is set; if none comes, the share shows again.
        Task { await showShareWaitingForKeptModal() }
    }
}

// MARK: - The way back from the page that confirms a phone number (1.0.5)

// AGENT-PLATFORM (1.0.5, Brief 0088)
private extension RootFlowCoordinator {
    func showPhoneNumber(userID: String) {
        handleAppRoute(.phoneNumberSettings, userID: userID, awaitsRoom: false, animated: true)
    }
    
    /// Over whatever is on screen, a call and a sheet too, and long enough to be read: the
    /// other toasts' 2.5 seconds are for a few words.
    func showPhoneLinkRefusal(_ end: PhoneLinkEnd) {
        let id = "\(Self.self)-PhoneLinkRefusal"
        userIndicatorController.submitIndicator(UserIndicator(id: id, title: end.words, persistent: true))
        phoneLinkRefusal?.cancel()
        phoneLinkRefusal = Task { [userIndicatorController] in
            try? await Task.sleep(for: .seconds(7))
            guard !Task.isCancelled else { return }
            userIndicatorController.retractIndicatorWithId(id)
        }
    }
}

// MARK: - A sign-out the server can't be told of (1.0.5)

private extension RootFlowCoordinator {
    /// AGENT-PLATFORM (1.0.5): the account's flow stays as it is until the manager begins to remove it
    /// (`handleAccountWillBeRemoved`), so a person who stays loses nothing.
    func signOutShownAccount() {
        guard case .userSessionFlow(let userID) = stateMachine.state else {
            MXLog.error("Not signing out, no account is shown.")
            return
        }
        // A second one would take away the first one's indicator.
        guard !isSignOutOnItsWay else { return }
        isSignOutOnItsWay = true
        showLoadingIndicator()
        Task { [userSessionManager, weak self] in
            await userSessionManager.signOut(userID: userID) { await self?.asksToLeaveAnyway(userID: userID) ?? false }
            self?.signOutEnded()
        }
    }
    
    /// Whatever is shown by now, the closed app's notice too. Only the placeholder keeps the indicator, while the other
    /// accounts restore: leaving it takes it away.
    func signOutEnded() {
        isSignOutOnItsWay = false
        if case .loggingOut = stateMachine.state { return }
        hideLoadingIndicator()
    }
    
    func signOutShownAccountWithNoServer() {
        guard case .userSessionFlow(let userID) = stateMachine.state else { return }
        Task { [weak self] in
            await self?.signOutWithNoServer(userID: userID) { [weak self] in
                guard let self, shownUserID == userID else { return } // Another account's screen is no place to ask.
                await userSessionFlowCoordinator?.runLogoutFlow(isOnlyDevice: true)
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): without a connection nobody could sign out while it isn't known whether
    /// this is the account's only device. The person is asked here, once: the sign-out they choose doesn't ask again.
    /// With the server back by the time they answer, the only device's own warning isn't skipped: `warnOfTheOnlyDevice`
    /// shows it without checking again, so a server gone once more doesn't bring this question back.
    func signOutWithNoServer(userID: String, warnOfTheOnlyDevice: @escaping () async -> Void) async {
        guard !isSignOutOnItsWay else { return }
        isSignOutOnItsWay = true
        guard await askSignOutQuestion(userID: userID, isOnlyDeviceUnknown: true),
              let clientProxy = userSessionManager.session(for: userID)?.clientProxy else {
            signOutEnded()
            return
        }
        showLoadingIndicator()
        userSessionManager.setRemovalExpected(true, userID: userID) // They chose to leave, whoever ends the session now.
        if await isOnlyDevice(clientProxy) {
            userSessionManager.setRemovalExpected(false, userID: userID)
            signOutEnded()
            await warnOfTheOnlyDevice()
            return
        }
        await userSessionManager.logout(userID: userID)
        signOutEnded()
    }
    
    /// Whether this is known now to be the only device. It then waits a little for the recovery key's state, unknown just
    /// after a connection comes back, so that the warning speaks of the key there is. Still unknown, the warning comes all
    /// the same, as if there were none: warning too much costs less than chats lost.
    private func isOnlyDevice(_ clientProxy: ClientProxyProtocol) async -> Bool {
        guard await clientProxy.checkForOtherDevices() == .known(hasOtherVerifiedDevice: false) else { return false }
        let recoveryState = clientProxy.secureBackupController.recoveryState
        let end = ContinuousClock.now + recoveryStateWait
        while recoveryState.value == .unknown, ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
    
    /// AGENT-PLATFORM (1.0.5): the question, over the account's flow.
    func asksToLeaveAnyway(userID: String) async -> Bool {
        hideLoadingIndicator()
        let leavesAnyway = await askSignOutQuestion(userID: userID)
        if leavesAnyway {
            showLoadingIndicator()
        } else if shownUserID == userID {
            userSessionFlowCoordinator?.signOutWasCancelled()
        }
        return leavesAnyway
    }
    
    func askSignOutQuestion(userID: String, isOnlyDeviceUnknown: Bool = false) async -> Bool {
        signOutQuestionUserID = userID
        defer { signOutQuestionUserID = nil }
        return await signOutQuestion.leavesAnyway(userSessionManager.session(for: userID)?.clientProxy.userProfilePublisher.value,
                                                  namesAccount: userSessionManager.userIDs.count > 1,
                                                  isOnlyDeviceUnknown: isOnlyDeviceUnknown)
    }
}

// MARK: - Signed out by the server (1.0.5, Q9)

// AGENT-PLATFORM (1.0.5, Q9 «b», operator 2026-12-20): upstream 26.12.3 tells the person which account the server signed
// out (another device removed this one, the session expired, an admin), where Spiral went quietly to the next account
// or the sign-in. Upstream's flow and screen, shown as upstream does: a full screen cover over the root, after the
// root's transition, one account after another. Spiral's root has no presented-state machine, so the cover is kept here.
extension RootFlowCoordinator {
    /// Shows the account the server signed out, queues it behind the one already shown, or keeps it until nothing is
    /// presented above the root.
    func showRemoteLogout(_ userSessionDetails: UserSessionDetails) {
        if let remoteLogoutFlowCoordinator {
            remoteLogoutFlowCoordinator.appendAdditionalSession(userSessionDetails)
            return
        }
        remoteLogoutsWaiting.append(userSessionDetails)
        showRemoteLogoutsWaiting()
    }
    
    /// AGENT-PLATFORM (1.0.5, Q9 review): one rule. The notice waits while anything is presented above the root: a
    /// sheet, a cover or a call screen of the shown account (at any depth, a call in its bar or floating window and one
    /// still opening included), or the root's own share sheet. SwiftUI presents one modal at a time, so the root's cover
    /// can't come over them, and it would hide a call's controls. Observable: it is the one thing the waiting watches.
    var isAnythingPresentedAboveTheRoot: Bool {
        navigationRootCoordinator.sheetCoordinator != nil
            || navigationRootCoordinator.fullScreenCoverCoordinator != nil
            || navigationRootCoordinator.overlayCoordinator != nil
            || userSessionFlowCoordinator?.isOpeningACallScreen == true
            || navigationRootCoordinator.rootCoordinator.map { coordinatorPresentsAnything($0) } ?? false
    }
    
    /// AGENT-PLATFORM (1.0.5, Q9 review): the accounts waiting, in one cover, when nothing is presented above the root;
    /// otherwise a watch tries again once that changes. The watch reads what the root shows too, so a flow replaced, a
    /// sign-in or the closed app's notice shown, or a share sheet closed by any path all try again: the one retry.
    func showRemoteLogoutsWaiting() {
        guard remoteLogoutFlowCoordinator == nil, !remoteLogoutsWaiting.isEmpty else { return }
        guard remoteLogoutDismissalHold == nil else { return } // AGENT-PLATFORM (1.0.5, hardening): its end tries again.
        guard !isAnythingPresentedAboveTheRoot else {
            MXLog.info("The remote logout screen waits for what is presented above the root.")
            watchPresentationsForRemoteLogouts()
            return
        }
        remoteLogoutWatch = nil
        var waiting = remoteLogoutsWaiting
        remoteLogoutsWaiting = []
        
        let rootCoordinator = NavigationRootCoordinator()
        let coordinator = RemoteLogoutFlowCoordinator(userSessionDetails: waiting.removeFirst(), navigationRootCoordinator: rootCoordinator)
        waiting.forEach(coordinator.appendAdditionalSession)
        remoteLogoutCancellable = coordinator.actionsPublisher
            .sink { [weak self] action in
                switch action {
                case .complete:
                    self?.navigationRootCoordinator.setFullScreenCoverCoordinator(nil)
                }
            }
        
        remoteLogoutFlowCoordinator = coordinator
        coordinator.start(animated: true)
        retractPermalinkIndicator() // AGENT-PLATFORM (1.0.5, Q9): a link's lookup goes on, but never blocks the notice.
        navigationRootCoordinator.setFullScreenCoverCoordinator(rootCoordinator) { [weak self, weak coordinator] in
            guard let self, remoteLogoutFlowCoordinator === coordinator else { return }
            remoteLogoutFlowCoordinator = nil
            remoteLogoutCancellable = nil
        }
    }
    
    /// AGENT-PLATFORM (1.0.5, Q9 review): a call needing the screen closes the notice at once, unanimated, as it does
    /// the share sheet: the ring's cover couldn't present under it. The accounts not told yet wait, the one on screen
    /// first, and show once the call (and anything else) is gone.
    func yieldRemoteLogoutToCall() {
        guard let coordinator = remoteLogoutFlowCoordinator else { return }
        MXLog.info("A call needs the screen, the remote logout screen waits for it.")
        remoteLogoutsWaiting = coordinator.untoldUserSessionDetails + remoteLogoutsWaiting
        remoteLogoutFlowCoordinator = nil
        remoteLogoutCancellable = nil
        navigationRootCoordinator.setFullScreenCoverCoordinator(nil, animated: false)
        // The ring or the call screen is set in this pass; once it is, the watch holds the notice. Tried after the
        // delay, so that it is.
        retryRemoteLogoutsAfterTheDelay(watch: startRemoteLogoutWatch())
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening; review 2026-12-20): a sign-out closed the root's own sheet, unanimated,
    /// and its `didRemoveAccount` can come before that dismissal is over, when a cover presented would be lost. The
    /// notice waits the same moment as after any dismissal, then shows if nothing else is up.
    func holdRemoteLogoutsForTheDismissal() {
        let hold = UUID()
        remoteLogoutDismissalHold = hold
        Task { @MainActor [weak self, keptModalDismissalDelay] in
            try? await Task.sleep(for: keptModalDismissalDelay)
            guard let self, remoteLogoutDismissalHold == hold else { return }
            remoteLogoutDismissalHold = nil
            showRemoteLogoutsWaiting()
        }
    }
    
    /// Tries again a moment after anything presented above the root changes, so a dismissal is over before the root
    /// presents. A newer watch ends this one.
    private func watchPresentationsForRemoteLogouts() {
        let watch = startRemoteLogoutWatch()
        withObservationTracking {
            _ = isAnythingPresentedAboveTheRoot
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.retryRemoteLogoutsAfterTheDelay(watch: watch)
            }
        }
    }
    
    private func startRemoteLogoutWatch() -> UUID {
        let watch = UUID()
        remoteLogoutWatch = watch
        return watch
    }
    
    private func retryRemoteLogoutsAfterTheDelay(watch: UUID) {
        Task { @MainActor [weak self, keptModalDismissalDelay] in
            try? await Task.sleep(for: keptModalDismissalDelay)
            guard let self, remoteLogoutWatch == watch else { return }
            remoteLogoutWatch = nil
            showRemoteLogoutsWaiting()
        }
    }
}

// MARK: - The closed app (1.0.5)

// AGENT-PLATFORM (1.0.5, docs/DESIGNS/age-signal-check.md §§ 5, 12, 13): while the app is closed the root is the notice, and
// nothing else opens. What closes and opens it is `AgeCheckService`. Nothing here is logged but the neutral state names.
private extension RootFlowCoordinator {
    var isClosed: Bool {
        ageCheckService?.isClosed ?? false
    }
    
    func observeClosedApp() {
        ageCheckService?.closedReasonPublisher
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] isClosed in
                if isClosed {
                    self?.showNotice()
                } else {
                    self?.leaveNoticeIfOpen()
                }
            }
            .store(in: &cancellables)
    }
    
    /// The one guard: in a closed app every route is dropped, a link's, a notification's and a share's, and an answered
    /// call ends. Only a web sign-in's answer goes on, as a person signs in there to export or delete.
    func isDropped(_ appRoute: AppRoute) -> Bool {
        guard isClosed else { return false }
        switch appRoute {
        case .oAuthCallback:
            return false
        case .call(let roomID, _):
            dropCall(roomID: roomID)
            return true
        default:
            return true
        }
    }
    
    func showNotice() {
        guard stateMachine.state != .notice else { return }
        stateMachine.tryEvent(.showNotice)
    }
    
    /// Open again, the account in front is shown, or the sign-in with none. Accounts still restoring are waited for.
    func leaveNoticeIfOpen() {
        guard !isClosed, stateMachine.state == .notice else { return }
        if let userID = userSessionManager.activeSession?.clientProxy.userID, !accountsBeingRemoved.contains(userID) {
            stateMachine.tryEvent(.startUserSession(userID: userID))
        } else if userSessionManager.userIDs.isEmpty {
            stateMachine.tryEvent(.startAuthentication(isAddingAccount: false))
        }
    }
    
    func leave(_ state: State) {
        cancelCallBackResolution()
        dropPermalink() // AGENT-PLATFORM (1.0.5, Q9)
        dropPendingAppRoute(reason: "another screen took the root")
        switch state {
        case .userSessionFlow(let userID):
            stopUserSessionFlow(isAccountStillSignedIn: !accountsBeingRemoved.contains(userID))
        case .authenticationFlow:
            authenticationFlowCoordinator?.abandon() // Gone already when it finished by itself.
            authenticationFlowCoordinator = nil
            navigationRootCoordinator.setCoverCoordinator(nil)
            targetContext.finishAuthentication()
        case .clearingCache, .loggingOut:
            hideLoadingIndicator()
        case .initial, .notice:
            break
        }
    }
    
    func startNoticeFlow() {
        guard let ageCheckService else { return }
        let coordinator = SpiralNoticeFlowCoordinator(ageCheckService: ageCheckService,
                                                      userSessionManager: userSessionManager,
                                                      navigationRootCoordinator: navigationRootCoordinator,
                                                      userIndicatorController: userIndicatorController,
                                                      appSettings: appSettings,
                                                      appHooks: appHooks,
                                                      leavesAnyway: { [weak self] userID in
                                                          await self?.askSignOutQuestion(userID: userID) ?? false
                                                      },
                                                      signOutWithNoServer: { [weak self] userID, warnOfTheOnlyDevice in
                                                          await self?.signOutWithNoServer(userID: userID, warnOfTheOnlyDevice: warnOfTheOnlyDevice)
                                                      })
        coordinator.actionsPublisher
            .sink { [weak self] action in
                switch action {
                case .signIn:
                    self?.stateMachine.tryEvent(.startAuthentication(isAddingAccount: true)) // With a way back to the notice.
                }
            }
            .store(in: &cancellables)
        noticeFlowCoordinator = coordinator
        coordinator.start()
    }
}

// MARK: - A link from outside with several accounts (1.0.5, Q9)

/// AGENT-PLATFORM (1.0.5, Q9): one link from outside finding its account, or asking which. One at a time: any route,
/// an account switch or sign-out, or the account's flow ending drops it (`dropPermalink`).
struct PermalinkChoice {
    /// Holds the link while a modal is kept over the tabs, finds its account, then opens it there or asks.
    var task: Task<Void, Never>?
    /// AGENT-PLATFORM (1.0.5, hardening): the account the lookup found, which the link waits to open in.
    var foundUserID: String?
    /// The loading indicator of a lookup that waits (an alias, an account restoring), which no tap gets through.
    var indicatorID: String?
    /// Upstream's «Choose account» sheet, the link it asks about, and its one subscription.
    var sheet: PermalinkAccountSelectionScreenCoordinator?
    var sheetRoute: AppRoute?
    var sheetActions: AnyCancellable?
    /// AGENT-PLATFORM (1.0.5, hardening): the accounts the sheet offers, live: an account stops being offered as soon as
    /// it starts signing out, not only once it is gone. Fed from the sessions by `sheetSessionsWatch`.
    var sheetSessions: CurrentValueSubject<[UserSessionDetails], Never>?
    var sheetSessionsWatch: AnyCancellable?
}

// AGENT-PLATFORM (1.0.5, Q9, operator 2026-12-20 «b»): Element X 26.12.3's account choice for a link, on Spiral's root.
// Upstream reaches it through its root's presented-screens states (`.presentPermalink`) and `PendingAppRouteService`,
// which Spiral's root doesn't have. The sheet (`PermalinkAccountSelectionScreen`) is upstream's; the lookup is Spiral's
// (review of `3f5bfe1e85`): it skips an account signing out, stores nothing a cancelled lookup could leave behind, and
// asks no other account's server about an alias.
extension RootFlowCoordinator {
    /// Readable by tests.
    var permalinkIndicatorID: String? {
        permalinkChoice.indicatorID
    }

    var permalinkAccountSelectionCoordinator: PermalinkAccountSelectionScreenCoordinator? {
        permalinkChoice.sheet
    }

    var isFindingPermalinkAccount: Bool {
        permalinkChoice.task != nil
    }

    /// Upstream's rule (`PendingAppRouteService.shouldResolveUserSession`): a link from outside, with several accounts.
    /// Links tapped in the app are child routes of their own account and never ask.
    func needsAccountChoice(_ appRoute: AppRoute) -> Bool {
        guard userSessionManager.userIDs.count > 1 else { return false }
        return switch appRoute {
        case .room, .roomAlias, .event, .eventOnRoomAlias, .userProfile: true
        default: false
        }
    }

    /// The account a link opens in, `none` when no account has its room or a chat with its person.
    private enum PermalinkAccount {
        case account(userID: String, appRoute: AppRoute)
        case none
    }

    /// A link from outside that names no account. It waits while the shown account keeps a modal over its tabs
    /// (onboarding, the invite welcome, a recovery key, a call full screen): the link neither closes it nor switches
    /// away from it, the new account of Add account included. Then it looks its account up, for `waitForAccountRestore`
    /// at most (`lookUpAccount`), and opens it there or asks which. A modal kept up by then holds it again.
    func chooseAccount(forPermalink appRoute: AppRoute, animated: Bool) {
        dropPermalink()
        permalinkChoice.task = Task { [weak self] in
            guard let self, await holdWhileAModalIsKept(), let found = await lookUpAccount(for: appRoute) else { return }
            if case .account(let userID, _) = found {
                permalinkChoice.foundUserID = userID // Its sign-out drops the link (`dropPermalink(boundTo:)`).
            }
            retractPermalinkIndicator() // Never over a modal that opened meanwhile, which it would block.
            guard await holdWhileAModalIsKept() else { return }
            endPermalinkLookup()
            switch found {
            case .account(let userID, let route):
                MXLog.info("Opening a link in \(userID)")
                handleUserSessionRoute(route, userID: userID, awaitsRoom: false, animated: animated)
            case .none:
                presentPermalinkAccountSelection(for: appRoute, animated: animated)
            }
        }
    }
    
    /// Waits until the shown account keeps no modal over its tabs, then a moment for that modal's dismissal (as a
    /// share does). `false` when cancelled, or when no account's screens are shown any more.
    private func holdWhileAModalIsKept() async -> Bool {
        var waited = false
        while true {
            guard !Task.isCancelled, case .userSessionFlow = stateMachine.state, let flow = userSessionFlowCoordinator else { return false }
            // AGENT-PLATFORM (1.0.5, hardening): a notice about to show (waiting with nothing above the root, so its
            // retry is due) comes first, as it came first. After the same moment for a dismissal to end, the link asks for
            // it itself, so a retry the notice missed can't hold the link for ever; then it checks again.
            if !remoteLogoutsWaiting.isEmpty, remoteLogoutFlowCoordinator == nil, !isAnythingPresentedAboveTheRoot {
                waited = true
                try? await Task.sleep(for: keptModalDismissalDelay)
                showRemoteLogoutsWaiting()
                continue
            }
            // The remote logout notice, the root's own cover, holds it too: the root's sheet can't present over it.
            guard flow.keepsAModalAboveTheTabs || isRemoteLogoutShown else {
                guard waited else { return true }
                waited = false
                try? await Task.sleep(for: keptModalDismissalDelay)
                continue // A modal that opened meanwhile holds it again.
            }
            if !waited {
                MXLog.info("A link waits for the modal over the tabs to close.")
            }
            waited = true
            let changed = FirstAnswer<Bool>()
            withObservationTracking {
                _ = flow.keepsAModalAboveTheTabs
                _ = isRemoteLogoutShown
            } onChange: {
                changed.give(true)
            }
            guard await withTaskCancellationHandler(operation: { await changed.value() }, onCancel: { changed.give(false) }) else {
                return false
            }
        }
    }
    
    /// The account a link opens in, looked up for `waitForAccountRestore` at most, counted from here. A live account
    /// answers at once, on the phone. A lookup that has to wait (an alias to resolve, an account still restoring) shows
    /// the modal loading indicator, so the person can't move in the app under it, and at the limit the link opens in the
    /// shown account, as before 1.0.5: a room it hasn't joined shows its preview, a profile waits for a tap. Nothing
    /// happens later. `nil` when cancelled.
    private func lookUpAccount(for appRoute: AppRoute) async -> PermalinkAccount? {
        guard !Task.isCancelled, let shownClient = userSessionManager.activeSession?.clientProxy else { return nil }
        switch appRoute {
        case .roomAlias, .eventOnRoomAlias:
            break
        default:
            if let found = liveAccount(having: appRoute) { return found }
            guard !restoringAccounts().isEmpty else { return PermalinkAccount.none }
        }
        // Shown here only, in the pass the lookup's own task checked it is still wanted: a drop either came first (the
        // task is cancelled, nothing shows) or comes later and retracts it. Nothing else shows it, so none outlives its
        // lookup, and none comes back over a call's ring that took it down.
        showPermalinkIndicator()
        
        let atTheLimit = PermalinkAccount.account(userID: shownClient.userID, appRoute: appRoute)
        let answer = FirstAnswer<PermalinkAccount?>()
        let wait = waitForAccountRestore
        let limit = Task {
            await wait()
            guard !Task.isCancelled else { return }
            MXLog.info("A link's account wasn't found in time, opening it in the account shown.")
            answer.give(atTheLimit)
        }
        let search = Task { [weak self] in
            answer.give(await self?.searchAccount(for: appRoute, shownClient: shownClient))
        }
        let found = await withTaskCancellationHandler { await answer.value() } onCancel: { answer.give(nil) }
        limit.cancel()
        search.cancel()
        guard !Task.isCancelled else { return nil }
        return found
    }
    
    /// The first account that has the link's room joined or a chat with its person: the live ones first, in the
    /// manager's order (the most recently shown first), then the ones still restoring, as each restores; an account
    /// signing out is skipped. An alias is resolved once, by the shown account's server as before 1.0.5, so the
    /// alias's server doesn't learn the phone's other servers; the other accounts are checked against the room it names
    /// on the phone. One the shown account can't resolve opens there, which says so, as before. `nil` when cancelled.
    private func searchAccount(for appRoute: AppRoute, shownClient: ClientProxyProtocol) async -> PermalinkAccount? {
        let target: AppRoute
        switch appRoute {
        case .roomAlias(let alias):
            guard case .success(let resolved) = await shownClient.resolveRoomAlias(alias) else {
                return Task.isCancelled ? nil : .account(userID: shownClient.userID, appRoute: appRoute)
            }
            target = .room(roomID: resolved.roomId, via: resolved.servers)
        case .eventOnRoomAlias(let eventID, let alias):
            guard case .success(let resolved) = await shownClient.resolveRoomAlias(alias) else {
                return Task.isCancelled ? nil : .account(userID: shownClient.userID, appRoute: appRoute)
            }
            target = .event(eventID: eventID, roomID: resolved.roomId, via: resolved.servers)
        default:
            target = appRoute
        }
        guard !Task.isCancelled else { return nil }
        
        if let found = liveAccount(having: target) { return found }
        for userID in restoringAccounts() {
            let session = await restoredSession(of: userID)
            guard !Task.isCancelled else { return nil }
            guard let session, !accountsBeingRemoved.contains(userID) else { continue }
            if Self.client(session.clientProxy, has: target) {
                return .account(userID: userID, appRoute: target)
            }
        }
        return Task.isCancelled ? nil : PermalinkAccount.none
    }
    
    /// The first live account, not signing out, in the manager's order, that has the route's room or person.
    private func liveAccount(having target: AppRoute) -> PermalinkAccount? {
        let live = userSessionManager.sessionsPublisher.value
        for userID in userSessionManager.userIDs where !accountsBeingRemoved.contains(userID) {
            if let session = live.first(where: { $0.clientProxy.userID == userID }), Self.client(session.clientProxy, has: target) {
                return .account(userID: userID, appRoute: target)
            }
        }
        return nil
    }
    
    /// The accounts signed in but not restored yet, not signing out, in the manager's order.
    private func restoringAccounts() -> [String] {
        let live = userSessionManager.sessionsPublisher.value
        return userSessionManager.userIDs.filter { userID in
            !accountsBeingRemoved.contains(userID) && !live.contains { $0.clientProxy.userID == userID }
        }
    }
    
    /// The account's session once it has restored; `nil` when it goes first, or on cancellation.
    private func restoredSession(of userID: String) async -> UserSessionProtocol? {
        // Mapped to Void, as the sessions aren't sendable: read from the publisher's current value instead.
        for await _ in userSessionManager.sessionsPublisher.map({ _ in () }).values {
            if let session = userSessionManager.sessionsPublisher.value.first(where: { $0.clientProxy.userID == userID }) {
                return session
            }
            if !userSessionManager.userIDs.contains(userID) || accountsBeingRemoved.contains(userID) {
                return nil
            }
        }
        return nil // Cancelled.
    }
    
    /// Whether the account has the room joined, or a chat with the person, as stored on the phone.
    private static func client(_ client: ClientProxyProtocol, has appRoute: AppRoute) -> Bool {
        switch appRoute {
        case .room(let roomID, _), .event(_, let roomID, _):
            return client.hasJoinedRoom(roomID)
        case .userProfile(let userID):
            guard case .success(.some) = client.directRoomForUserID(userID) else { return false }
            return true
        default:
            return false
        }
    }

    /// The modal loading indicator, at once: a lookup that shows it waits, and no tap reaches the app under it. Only
    /// `lookUpAccount` shows it, from its own task while that is still the link's.
    private func showPermalinkIndicator() {
        guard !Task.isCancelled, permalinkChoice.indicatorID == nil else { return }
        let indicatorID = "\(Self.self)-Permalink-\(UUID().uuidString)"
        permalinkChoice.indicatorID = indicatorID
        userIndicatorController.submitIndicator(UserIndicator(id: indicatorID, type: .modal, title: L10n.commonLoading, persistent: true),
                                                delay: nil)
    }
    
    private func retractPermalinkIndicator() {
        if let indicatorID = permalinkChoice.indicatorID {
            userIndicatorController.retractIndicatorWithId(indicatorID)
        }
        permalinkChoice.indicatorID = nil
    }
    
    private func endPermalinkLookup() {
        permalinkChoice.task = nil
        permalinkChoice.foundUserID = nil // AGENT-PLATFORM (1.0.5, hardening)
        retractPermalinkIndicator()
    }

    /// AGENT-PLATFORM (1.0.5, hardening; review 2026-12-20): an account signing out drops only a link that needs
    /// it: one looked up from, or asked over, its screens (the account shown: the lookup resolves an alias and opens at
    /// its limit there), or found in it. Any other goes on, the remote logout notice coming first: the lookup skips an
    /// account signing out, and the sheet stops offering it once it goes, as upstream's does.
    func dropPermalink(boundTo userID: String) {
        let isBound = userID == shownUserID
            || userID == userSessionManager.activeSession?.clientProxy.userID
            || userID == permalinkChoice.foundUserID
        guard isBound else {
            if isFindingPermalinkAccount || permalinkChoice.sheet != nil {
                MXLog.info("Keeping a link while \(userID) signs out: it doesn't need that account.")
            }
            return
        }
        dropPermalink()
    }
    
    /// Drops the link, still finding its account or asking which.
    func dropPermalink() {
        if let task = permalinkChoice.task {
            MXLog.info("Dropping a link still finding its account")
            task.cancel()
        }
        endPermalinkLookup()
        closePermalinkAccountSelection()
    }

    /// Upstream's «Choose account» sheet above the shown account's screens, its open room included: nothing is closed
    /// unless something is presented that the root's sheet can't present over, which goes as a share's route makes it
    /// go. The switch to another account replaces those screens; Cancel leaves them as they were. An account signing
    /// out isn't offered (a sign-out closes the sheet: `handleAccountWillBeRemoved`).
    private func presentPermalinkAccountSelection(for appRoute: AppRoute, animated: Bool) {
        guard case .userSessionFlow = stateMachine.state, let flow = userSessionFlowCoordinator else {
            MXLog.info("Dropping a link, no account's screens are shown to choose an account over.")
            return
        }
        let offered = offeredPermalinkSessions(userSessionManager.sessionsPublisher.value)
        guard !offered.isEmpty else {
            MXLog.error("Dropping a link, no account is live to choose.")
            return
        }

        closeShareSheet() // The link replaces it, as any route does.
        if Self.presentsAModal(navigationRootCoordinator.rootCoordinator) {
            MXLog.info("Closing what is presented over the account's screens, which the sheet can't present over.")
            flow.clearRoute(animated: animated)
        }

        // AGENT-PLATFORM (1.0.5, hardening): live, see `PermalinkChoice.sheetSessions`.
        let sheetSessions = CurrentValueSubject<[UserSessionDetails], Never>(offered)
        permalinkChoice.sheetSessions = sheetSessions
        permalinkChoice.sheetSessionsWatch = userSessionManager.sessionsPublisher
            .dropFirst()
            .sink { [weak self] sessions in
                guard let self else { return }
                sheetSessions.send(offeredPermalinkSessions(sessions))
            }
        
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = PermalinkAccountSelectionScreenCoordinator(parameters: .init(appRoute: appRoute,
                                                                                       availableSessionsPublisher: sheetSessions.asCurrentValuePublisher()))
        permalinkChoice.sheetActions = coordinator.actionsPublisher
            .sink { [weak self, weak coordinator] action in
                guard let self, let coordinator, permalinkChoice.sheet === coordinator else { return }
                handlePermalinkAccountSelectionAction(action, appRoute: appRoute, animated: animated)
            }
        coordinator.start()

        permalinkChoice.sheet = coordinator
        permalinkChoice.sheetRoute = appRoute
        stackCoordinator.setRootCoordinator(coordinator)
        navigationRootCoordinator.setSheetCoordinator(stackCoordinator, animated: animated) { [weak self, weak coordinator] in
            // Swiped away; a newer sheet's end isn't this one's.
            guard let self, permalinkChoice.sheet === coordinator else { return }
            forgetPermalinkSheet()
        }
    }

    /// Whether a sheet or a cover is presented anywhere in the account's screens.
    private static func presentsAModal(_ coordinator: (any CoordinatorProtocol)?) -> Bool {
        switch coordinator {
        case let tabs as NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>:
            tabs.sheetCoordinator != nil || tabs.fullScreenCoverCoordinator != nil || tabs.tabCoordinators.contains { presentsAModal($0) }
        case let split as NavigationSplitCoordinator:
            split.sheetCoordinator != nil || split.fullScreenCoverCoordinator != nil
                || presentsAModal(split.sidebarCoordinator) || presentsAModal(split.detailCoordinator)
        case let stack as NavigationStackCoordinator:
            stack.sheetCoordinator != nil || stack.fullScreenCoverCoordinator != nil
                || presentsAModal(stack.rootCoordinator) || stack.stackCoordinators.contains { presentsAModal($0) }
        default:
            false
        }
    }

    /// The person's answer on the «Choose account» sheet, which closes. Internal, so the tests can answer for the sheet.
    func handlePermalinkAccountSelectionAction(_ action: PermalinkAccountSelectionScreenCoordinatorAction, appRoute: AppRoute, animated: Bool) {
        closePermalinkAccountSelection(animated: true)
        switch action {
        case .confirm(let userID):
            MXLog.info("Opening a link in the account chosen, \(userID)")
            handleUserSessionRoute(appRoute, userID: userID, awaitsRoom: false, animated: animated)
        case .cancel:
            break
        }
    }

    /// A call covers the app: the sheet closes, in the same pass, and its link waits for the call to step aside, as a
    /// share does. A lookup still running holds itself at its end. Its indicator goes, the call is what's on screen.
    func yieldPermalinkSheetToCall() {
        retractPermalinkIndicator()
        guard let appRoute = permalinkChoice.sheetRoute else { return }
        closePermalinkAccountSelection()
        MXLog.info("A call needs the screen, the link waits for it.")
        permalinkChoice.task = Task { [weak self] in
            await Task.yield() // Held from the next pass, when the ring, the screen or its open is set.
            guard let self, await holdWhileAModalIsKept() else { return }
            permalinkChoice.task = nil
            presentPermalinkAccountSelection(for: appRoute, animated: true)
        }
    }

    /// Closes the «Choose account» sheet, its link dropped.
    func closePermalinkAccountSelection(animated: Bool = false) {
        guard permalinkChoice.sheet != nil else { return }
        forgetPermalinkSheet()
        navigationRootCoordinator.setSheetCoordinator(nil, animated: animated)
    }

    /// Forgets the sheet, gone or replaced (by the share sheet).
    func forgetPermalinkSheet() {
        permalinkChoice.sheet = nil
        permalinkChoice.sheetRoute = nil
        permalinkChoice.sheetActions = nil
        permalinkChoice.sheetSessions = nil // AGENT-PLATFORM (1.0.5, hardening)
        permalinkChoice.sheetSessionsWatch = nil
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening): the live accounts the sheet may offer, none signing out.
    private func offeredPermalinkSessions(_ sessions: [UserSessionProtocol]) -> [UserSessionDetails] {
        sessions.filter { !accountsBeingRemoved.contains($0.clientProxy.userID) }.map(UserSessionDetails.init)
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening): an account starting to sign out leaves the sheet's choices at once. A sheet left
    /// with one account stays, as upstream's does.
    func refreshPermalinkSheetSessions() {
        permalinkChoice.sheetSessions?.send(offeredPermalinkSessions(userSessionManager.sessionsPublisher.value))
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
    ///
    /// `asksForContactsAccess` says that there is no access to the contacts, and whether the person wants Settings; `nil` for the app's own.
    func handleCallBack(_ callBack: AppCoordinator.CallBack, animated: Bool, presence: CallBackPresence? = nil, asksForContactsAccess: (() async -> Bool)? = nil) {
        guard !isClosed else { return } // AGENT-PLATFORM (1.0.5): as any route.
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
        case .person(let personID, let accountID, let isVoiceCall): // AGENT-PLATFORM (1.0.5)
            handleCallBack(toPerson: personID, accountID: accountID, isVoiceCall: isVoiceCall, animated: animated, presence: presence)
        case .nobodyFound: // AGENT-PLATFORM (1.0.5)
            MXLog.info("Not calling back: the phone book found nobody with that number")
            cancelCallBackResolution()
            showRouteToast(UntranslatedL10n.screenCallBackPersonNotFoundIos)
        case .noContactsAccess(let isRefused): // AGENT-PLATFORM (1.0.5)
            MXLog.info("Not calling back: the phone book can't be read")
            cancelCallBackResolution()
            guard isRefused else {
                // Not asked for yet: Settings has no switch until the system's own question, which Calls → Contacts brings.
                showRouteToast(UntranslatedL10n.screenContactsDeniedTitle)
                return
            }
            let asks = asksForContactsAccess ?? { [appMediator] in await ContactsAccessQuestion.ask { appMediator.windowManager.mainWindow } }
            Task { [appMediator] in
                if await asks() { appMediator.openAppSettings() }
            }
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
        if !userSessionManager.userIDs.isEmpty, callBackAccountIDs.isEmpty {
            // AGENT-PLATFORM (1.0.5): every account signed in is signing out, so none will place it: said as for a Recents
            // entry of an account signed out, where it used to be dropped with no word (`handleRouteForAnotherAccount`).
            MXLog.info("Not calling back in \(roomID): every account signed in is signing out")
            showRouteToast(UntranslatedL10n.screenCallBackSignInToAccount)
            return
        }
        guard userSessionManager.userIDs.count > 1 else {
            // AGENT-PLATFORM (1.0.4, lane U): the one account signed in is the call back's, named so that Add account
            // is left for it (`isSignedInOnThisPhone`); elsewhere a route naming the shown account is one naming none.
            placeCallBack(route, userID: userSessionManager.userIDs.first, animated: animated, presence: presence)
            return
        }
        let wasInACall = isInACall
        let signingOutHasTheRoom = isJoinedInAnAccountSigningOut(roomID) // AGENT-PLATFORM (1.0.5)
        resolveCallBack { [weak self] in
            await self?.accountJoined(toRoom: roomID, isJoinedInAnAccountSigningOut: signingOutHasTheRoom)
        } then: { [weak self] lookup in
            guard let self else { return }
            let owner: String
            switch lookup {
            case .account(let userID):
                owner = userID
            case .onlyAnAccountSigningOut:
                // AGENT-PLATFORM (1.0.5): its account is going, as a Recents entry of an account signed out says.
                MXLog.info("Not calling back in \(roomID): only an account signing out has it joined")
                showRouteToast(UntranslatedL10n.screenCallBackSignInToAccount)
                return
            case nil:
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
    
    /// Looks up what a call back needs, with the loading indicator after a moment, then goes on unless something dropped it
    /// meanwhile (`cancelCallBackResolution`): the newest tap wins, and a ring or a call that starts is never dialled over.
    func resolveCallBack<Found: Sendable>(_ lookUp: @escaping () async -> Found, then goOn: @escaping (Found) -> Void) {
        // The newest tap wins over a route still waiting for its account.
        cancelRouteAwaitingAccount()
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
                MXLog.info("Dropping a call back: a call is ringing or started")
                self?.cancelCallBackResolution()
            }
        callBackResolution = Task { [weak self] in
            let found = await lookUp()
            guard !Task.isCancelled, let self else {
                MXLog.info("Dropping a call back: something else happened during its lookup")
                return
            }
            endCallBackResolution()
            goOn(found)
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
    func placeCallBack(_ route: AppRoute, userID: String?, animated: Bool, presence: CallBackPresence) {
        handleAppRoute(route, userID: userID, awaitsRoom: false, animated: animated, callBack: presence)
    }
    
    /// How long a call back resolves before the loading indicator shows.
    static let callBackIndicatorDelay = Duration.milliseconds(500)
    
    /// What a call back's room lookup found (AGENT-PLATFORM, 1.0.5).
    private enum CallBackLookup {
        /// The one account staying signed in that has the room joined.
        case account(String)
        /// None of them, but an account signing out has it joined.
        case onlyAnAccountSigningOut
    }
    
    /// The accounts a call back may be placed in: signed in and not signing out (AGENT-PLATFORM, 1.0.5). An account
    /// stays in `userIDs` from `willRemoveAccount` to `didRemoveAccount`, and a call back placed in it was dropped silently.
    private var callBackAccountIDs: [String] {
        userSessionManager.userIDs.filter { !accountsBeingRemoved.contains($0) }
    }
    
    /// The one signed-in account that has `roomID` joined, once every account is live; `nil` for none, several, an
    /// account whose check didn't answer, accounts still restoring at the bound, or a cancelled call back.
    /// AGENT-PLATFORM (1.0.5): accounts signing out aren't looked at, but for saying so when only one of them has it.
    /// `isJoinedInAnAccountSigningOut` is read when the call back comes (`isJoinedInAnAccountSigningOut(_:)`).
    private func accountJoined(toRoom roomID: String, isJoinedInAnAccountSigningOut: Bool) async -> CallBackLookup? {
        guard await waitForEveryAccountToRestore(), !Task.isCancelled else { return nil }
        var owners: [String] = []
        for userID in callBackAccountIDs {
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
        if owners.count == 1, let owner = owners.first {
            return .account(owner)
        }
        guard owners.isEmpty else { return nil }
        return isJoinedInAnAccountSigningOut ? .onlyAnAccountSigningOut : nil
    }
    
    /// AGENT-PLATFORM (1.0.5): whether an account signing out has `roomID` joined, read when the call back comes from its
    /// room list already at hand: a lookup on a session being torn down may never answer, and its removal may end during
    /// the checks. An account that starts signing out later cancels the call back (`handleAccountWillBeRemoved`).
    private func isJoinedInAnAccountSigningOut(_ roomID: String) -> Bool {
        userSessionManager.userIDs.contains { userID in
            accountsBeingRemoved.contains(userID)
                && userSessionManager.session(for: userID)?.clientProxy.roomSummaryForIdentifier(roomID)?.isJoined == true
        }
    }
    
    private var everyAccountIsLive: Bool {
        callBackAccountIDs.allSatisfy { userSessionManager.session(for: $0) != nil } // AGENT-PLATFORM (1.0.5)
    }
    
    /// Whether every signed-in account restored within `waitForAccountRestore`. A failed restore removes its account,
    /// and the rest are looked at again.
    private func waitForEveryAccountToRestore() async -> Bool {
        await waitForRestores { [weak self] in self?.everyAccountIsLive == true }
    }
    
    func waitForRestores(until areRestored: @escaping () -> Bool) async -> Bool {
        let answer = FirstAnswer<Bool?>()
        let restores = userSessionManager.callbacksPublisher.sink { _ in
            if areRestored() { answer.give(true) }
        }
        if areRestored() { answer.give(true) }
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
        return await answer(within: callBackRoomCheckTimeout) {
            if case .joined = await clientProxy.roomForIdentifier(roomID) { true } else { false }
        }
    }
    
    /// The check's answer, or `nil` when it doesn't come in time.
    func answer(within timeout: Duration, to check: @escaping () async -> Bool) async -> Bool? {
        let answer = FirstAnswer<Bool?>()
        let lookup = Task {
            await answer.give(check())
        }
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
/// the wait. An answer may be "unknown" (`nil`, for `Bool?`). AGENT-PLATFORM (1.0.5, Q9): of any type, for a link's lookup.
private final nonisolated class FirstAnswer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Value?
    private var waiter: CheckedContinuation<Value, Never>?
    
    func give(_ value: Value) {
        let waiter: CheckedContinuation<Value, Never>? = lock.withLock {
            guard answer == nil else { return nil }
            answer = .some(value)
            defer { self.waiter = nil }
            return self.waiter
        }
        waiter?.resume(returning: value)
    }
    
    func value() async -> Value {
        await withCheckedContinuation { continuation in
            let given: Value? = lock.withLock {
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
