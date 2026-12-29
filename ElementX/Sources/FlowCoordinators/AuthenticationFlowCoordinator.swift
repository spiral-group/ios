//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftState
import SwiftUI

enum AuthenticationFlowCoordinatorAction {
    case signInComplete(userSession: UserSessionProtocol)
    case cancelAddingAccount
    /// AGENT-PLATFORM (1.0.3): cover the app with the logo while the OAuth callback is exchanged, or take it away.
    case setSignInCover(isShown: Bool)
}

class AuthenticationFlowCoordinator: FlowCoordinatorProtocol {
    private let authenticationService: AuthenticationServiceProtocol
    private let isAddingAccount: Bool
    private let homeserverHistoryManager: HomeserverHistoryManager
    private let navigationStackCoordinator: NavigationStackCoordinator
    private let bugReportService: BugReportServiceProtocol
    private let appMediator: AppMediatorProtocol
    private let appSettings: AppSettings
    private let appHooks: AppHooks
    private let userIndicatorController: UserIndicatorControllerProtocol
    private let ageCheckService: AgeCheckService? // AGENT-PLATFORM (1.0.5)
    
    enum State: StateType {
        /// The state machine hasn't started.
        case initial
        
        /// The initial screen shown when you first launch the app.
        case startScreen
        
        /// The screen used for the whole QR Code flow.
        case qrCodeLoginScreen
        
        /// The screen used to choose a server
        case serverSelectionScreen
        
        /// The screen to login with a password.
        case loginScreen
        
        /// The screen to report an error.
        case bugReportFlow
        /// The screen to toggle feature flags.
        case developerOptions
        
        /// The flow is complete.
        case complete
    }
    
    enum Event: EventType {
        /// The flow is being started.
        case start
        
        // AGENT-PLATFORM (Brief 0083 L1b): no applyProvisioningParameters, Element's provisioning links are gone.
        
        /// The user would like to login with a QR code.
        case loginWithQR
        /// Show the server confirmation screen.
        case selectServer(AuthenticationFlow)
        
        /// The QR login flow was aborted.
        case cancelledLoginWithQR
        /// The user aborted manual login.
        case cancelledServerSelection
        
        /// Show the screen to login with password (with the optional login hint in the `userInfo`).
        case continueWithPassword
        /// The password login was aborted.
        case cancelledPasswordLogin(previousState: State)
        
        /// The user encountered a problem.
        case reportProblem
        /// The user has finished reporting a problem (or viewing the logs).
        case bugReportFlowComplete
        
        /// The user wants to toggle a feature flag.
        case developerOptions
        /// The user finished toggling feature flags.
        case dismissedDeveloperOptions
        
        /// The user has successfully signed in. The new session can be found in the `userInfo`.
        case signedIn
        /// The user cancelled adding another account.
        case cancelledAddingAccount
    }
    
    private let stateMachine: StateMachine<State, Event>
    private var cancellables = Set<AnyCancellable>()
    
    private var oAuthPresenter: OAuthAuthenticationPresenter?
    
    // periphery:ignore - retaining purpose
    private var bugReportFlowCoordinator: BugReportFlowCoordinator?
    
    private let actionsSubject: PassthroughSubject<AuthenticationFlowCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<AuthenticationFlowCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(authenticationService: AuthenticationServiceProtocol,
         isAddingAccount: Bool = false,
         navigationStackCoordinator: NavigationStackCoordinator,
         bugReportService: BugReportServiceProtocol,
         appMediator: AppMediatorProtocol,
         appSettings: AppSettings,
         appHooks: AppHooks,
         userIndicatorController: UserIndicatorControllerProtocol,
         ageCheckService: AgeCheckService? = nil) { // AGENT-PLATFORM (1.0.5)
        self.authenticationService = authenticationService
        self.isAddingAccount = isAddingAccount
        homeserverHistoryManager = HomeserverHistoryManager(appSettings: appSettings)
        self.navigationStackCoordinator = navigationStackCoordinator
        self.bugReportService = bugReportService
        self.appMediator = appMediator
        self.appSettings = appSettings
        self.appHooks = appHooks
        self.userIndicatorController = userIndicatorController
        self.ageCheckService = ageCheckService // AGENT-PLATFORM (1.0.5)
        
        stateMachine = .init(state: .initial)
        configureStateMachine()
    }
    
    func start(animated: Bool) {
        stateMachine.tryEvent(.start)
    }
    
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool) {
        MXLog.info("Handling app route: \(appRoute)")
        
        switch appRoute {
        // AGENT-PLATFORM (Brief 0083 L1b): no .accountProvisioningLink.
        case .inviteLink:
            // AGENT-PLATFORM (Brief 0073 / ADR-0008): the invitation is
            // already in `appSettings.pendingInvite`; the start screen
            // observes it. Only make sure the start screen is what shows.
            if stateMachine.state != .startScreen {
                clearRoute(animated: animated)
            }
        default:
            fatalError()
        }
    }
    
    func clearRoute(animated: Bool) {
        oAuthPresenter?.cancel() // Handle ongoing OAuth authentication first.
        
        switch stateMachine.state {
        case .initial, .startScreen:
            break
        case .qrCodeLoginScreen:
            navigationStackCoordinator.setSheetCoordinator(nil)
            stateMachine.tryEvent(.cancelledLoginWithQR) // Needs to be handled manually.
        case .serverSelectionScreen:
            navigationStackCoordinator.popToRoot(animated: animated)
        case .loginScreen:
            navigationStackCoordinator.popToRoot(animated: animated)
        case .bugReportFlow:
            navigationStackCoordinator.setSheetCoordinator(nil)
        case .developerOptions:
            navigationStackCoordinator.setSheetCoordinator(nil)
        case .complete:
            fatalError()
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, lane U): the root leaves this flow for a route: a web sign-in still up is cancelled, and a
    /// failure of one already exchanging shows nothing over what replaced the flow.
    func abandon() {
        oAuthPresenter?.cancel(silently: true)
        clearRoute(animated: false)
    }
    
    func handleOAuthCallbackURL(_ url: URL) {
        guard let oAuthPresenter else {
            MXLog.error("Failed to find an OAuth request in progress.")
            return
        }
        
        oAuthPresenter.handleUniversalLinkCallback(url)
    }
    
    // MARK: - Setup
    
    private func configureStateMachine() {
        stateMachine.addRoutes(event: .start, transitions: [.initial => .startScreen]) { [weak self] _ in
            self?.showStartScreen(fromState: .initial)
        }
        
        // AGENT-PLATFORM (Brief 0083 L1b): no applyProvisioningParameters route.
        
        // QR Code
        
        stateMachine.addRoutes(event: .loginWithQR, transitions: [.startScreen => .qrCodeLoginScreen]) { [weak self] _ in
            self?.showQRCodeLoginScreen()
        }
        stateMachine.addRoutes(event: .cancelledLoginWithQR, transitions: [.qrCodeLoginScreen => .startScreen])
        
        // Manual Authentication
        
        stateMachine.addRoutes(event: .selectServer(.login), transitions: [.startScreen => .serverSelectionScreen]) { [weak self] _ in
            self?.showServerSelectionScreen(authenticationFlow: .login)
        }
        stateMachine.addRoutes(event: .selectServer(.register), transitions: [.startScreen => .serverSelectionScreen]) { [weak self] _ in
            self?.showServerSelectionScreen(authenticationFlow: .register)
        }
        stateMachine.addRoutes(event: .cancelledServerSelection, transitions: [.serverSelectionScreen => .startScreen])
        
        stateMachine.addRoutes(event: .continueWithPassword, transitions: [.serverSelectionScreen => .loginScreen,
                                                                           .startScreen => .loginScreen]) { [weak self] context in
            let loginHint = context.userInfo as? String
            self?.showLoginScreen(loginHint: loginHint, fromState: context.fromState)
        }
        stateMachine.addRoutes(event: .cancelledPasswordLogin(previousState: .serverSelectionScreen), transitions: [.loginScreen => .serverSelectionScreen])
        stateMachine.addRoutes(event: .cancelledPasswordLogin(previousState: .startScreen), transitions: [.loginScreen => .startScreen])
        
        // Bug Report
        
        stateMachine.addRoutes(event: .reportProblem, transitions: [.startScreen => .bugReportFlow]) { [weak self] _ in
            self?.startBugReportFlow()
        }
        stateMachine.addRoutes(event: .bugReportFlowComplete, transitions: [.bugReportFlow => .startScreen])
        
        // Developer Options
        
        stateMachine.addRoutes(event: .developerOptions, transitions: [.startScreen => .developerOptions]) { [weak self] _ in
            self?.showDeveloperOptionsScreen()
        }
        stateMachine.addRoutes(event: .dismissedDeveloperOptions, transitions: [.developerOptions => .startScreen])
        
        // Completion
        
        stateMachine.addRoutes(event: .signedIn, transitions: [.qrCodeLoginScreen => .complete,
                                                               .serverSelectionScreen => .complete, // OAuth authentication
                                                               .startScreen => .complete, // Direct OAuth authentication
                                                               .loginScreen => .complete]) { [weak self] context in
            guard let userSession = context.userInfo as? UserSessionProtocol else { fatalError("The user session wasn't included in the context") }
            self?.userHasSignedIn(userSession: userSession)
        }
        
        stateMachine.addRoutes(event: .cancelledAddingAccount, transitions: [.startScreen => .complete]) { [weak self] _ in
            self?.actionsSubject.send(.cancelAddingAccount)
        }
        
        // Logging
        
        stateMachine.addAnyHandler(.any => .any) { context in
            MXLog.info("Transitioning from `\(context.fromState)` to `\(context.toState)` with event `\(String(describing: context.event))`.")
        }
        
        // Unhandled
        
        stateMachine.addErrorHandler { context in
            switch (context.fromState, context.toState) {
            case (.complete, .complete):
                break // Ignore all events triggered by
            default:
                fatalError("Unexpected transition: \(context)")
            }
        }
    }
    
    // AGENT-PLATFORM (Brief 0083 L1b): no provisioning parameters, and no media provider
    // for Element Classic's account avatar.
    private func showStartScreen(fromState: State) {
        let parameters = AuthenticationStartScreenParameters(authenticationService: authenticationService,
                                                             isAddingAccount: isAddingAccount,
                                                             appSettings: appSettings,
                                                             userIndicatorController: userIndicatorController,
                                                             ageCheckService: ageCheckService) // AGENT-PLATFORM (1.0.5)
        let coordinator = AuthenticationStartScreenCoordinator(parameters: parameters)
        
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .loginWithQR:
                    stateMachine.tryEvent(.loginWithQR)
                case .login:
                    stateMachine.tryEvent(.selectServer(.login))
                case .register:
                    stateMachine.tryEvent(.selectServer(.register))
                    
                case .loginDirectlyWithOAuth(let oAuthData, let window):
                    showOAuthAuthentication(oAuthData: oAuthData, presentationAnchor: window)
                case .loginDirectlyWithPassword(let loginHint):
                    stateMachine.tryEvent(.continueWithPassword, userInfo: loginHint)
                    
                case .cancelAddingAccount:
                    stateMachine.tryEvent(.cancelledAddingAccount)
                    
                case .reportProblem:
                    stateMachine.tryEvent(.reportProblem)
                case .developerOptions:
                    stateMachine.tryEvent(.developerOptions)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.setRootCoordinator(coordinator)
    }
    
    // MARK: - QR Code
    
    private func showQRCodeLoginScreen() {
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = QRCodeLoginScreenCoordinator(parameters: .init(mode: .login(authenticationService),
                                                                         canSignInManually: appSettings.allowOtherAccountProviders, // AGENT-PLATFORM (Brief 0083 L1b): no provisioning links
                                                                         orientationManager: appMediator.windowManager,
                                                                         appMediator: appMediator))
        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else {
                return
            }
            switch action {
            case .startOver:
                fatalError("QR code login shouldn't request to start over as it's handled within the screen.")
            case .requestOAuthAuthorisation, .linkedDevice:
                fatalError("QR code login shouldn't request an OAuth flow or link a device.")
            case .signInManually:
                navigationStackCoordinator.setSheetCoordinator(nil)
                stateMachine.tryEvent(.cancelledLoginWithQR)
                stateMachine.tryEvent(.selectServer(.login))
            case .signedIn(let userSession):
                navigationStackCoordinator.setSheetCoordinator(nil)
                DispatchQueue.main.async {
                    self.completeSignIn(with: userSession) // AGENT-PLATFORM (1.0.4, lane U)
                }
            case .cancel:
                navigationStackCoordinator.setSheetCoordinator(nil)
                stateMachine.tryEvent(.cancelledLoginWithQR)
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) // Don't use the callback (interactive dismiss disabled), choose the event with the action.
    }
    
    // MARK: - Manual Authentication
    
    private func showServerSelectionScreen(authenticationFlow: AuthenticationFlow) {
        // Reset the service back to the default homeserver before continuing. This ensures
        // we check that registration is supported if it was previously configured for login.
        authenticationService.reset()
        
        let parameters = ServerSelectionScreenCoordinatorParameters(authenticationService: authenticationService,
                                                                    authenticationFlow: authenticationFlow,
                                                                    appSettings: appSettings,
                                                                    homeserverHistoryManager: homeserverHistoryManager,
                                                                    userIndicatorController: userIndicatorController)
        let coordinator = ServerSelectionScreenCoordinator(parameters: parameters)
        
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .continueWithOAuth(let oAuthData, let window):
                    showOAuthAuthentication(oAuthData: oAuthData, presentationAnchor: window)
                case .continueWithPassword:
                    stateMachine.tryEvent(.continueWithPassword)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator) { [weak self] in
            self?.stateMachine.tryEvent(.cancelledServerSelection)
        }
    }
    
    /// **Note:** We have intentionally excluded this presentation from the state machine as it doesn't mutate our navigation stack and there
    /// isn't a robust way to detect why the user returned to the app when the MAS URL directly opens an external app for authentication without
    /// presenting a web authentication session.
    /// AGENT-PLATFORM (1.0.4, lane U): internal, for tests.
    func showOAuthAuthentication(oAuthData: OAuthAuthorizationDataProxy, presentationAnchor: UIWindow) {
        let presenter = OAuthAuthenticationPresenter(authenticationService: authenticationService,
                                                     redirectURL: appSettings.oAuthRedirectURL,
                                                     presentationAnchor: presentationAnchor,
                                                     appMediator: appMediator,
                                                     presenterHook: appHooks.oAuthAuthenticationPresenterHook,
                                                     userIndicatorController: userIndicatorController)
        oAuthPresenter = presenter
        
        Task {
            // AGENT-PLATFORM (1.0.3, operator 2026-11-23): the start screen showed under «Loading…» while the callback was
            // exchanged. The logo onboarding opens on covers it instead and stays until onboarding covers the tabs
            // (`UserSessionFlowCoordinator`), so a new account sees one screen from the web sheet to its first step.
            let result = await presenter.authenticate(using: oAuthData) { [weak self] in
                self?.actionsSubject.send(.setSignInCover(isShown: true))
            }
            finishOAuthAuthentication(with: result)
            // AGENT-PLATFORM (1.0.4, lane U): a cancelled presenter now ends too, maybe after a newer one started.
            if oAuthPresenter === presenter {
                oAuthPresenter = nil
            }
        }
    }
    
    // AGENT-PLATFORM (1.0.3): any end but a sign-in takes the logo away again, back to the screen it covered.
    func finishOAuthAuthentication(with result: Result<UserSessionProtocol, AuthenticationServiceError>) {
        switch result {
        case .success(let userSession):
            if !completeSignIn(with: userSession) { // AGENT-PLATFORM (1.0.4, lane U)
                actionsSubject.send(.setSignInCover(isShown: false))
            }
        case .failure(let error):
            actionsSubject.send(.setSignInCover(isShown: false))
            // AGENT-PLATFORM (1.0.4, multi-account iOS-5): an account already signed in is said on the screen the web
            // sign-in started from, the one on top (the start screen, or server selection); the presenter handles every
            // other alert.
            if case .accountAlreadyLoggedIn(let userID) = error {
                let top = navigationStackCoordinator.stackCoordinators.last ?? navigationStackCoordinator.rootCoordinator
                (top as? AccountAlreadySignedInPresenting)?.showAccountAlreadySignedIn(userID: userID)
            }
        }
    }
    
    private func showLoginScreen(loginHint: String?, fromState: State) {
        let parameters = LoginScreenCoordinatorParameters(authenticationService: authenticationService,
                                                          loginHint: loginHint,
                                                          userIndicatorController: userIndicatorController) // AGENT-PLATFORM (Brief 0083 L1b)
        let coordinator = LoginScreenCoordinator(parameters: parameters)
        
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .signedIn(let userSession):
                    completeSignIn(with: userSession) // AGENT-PLATFORM (1.0.4, lane U)
                case .configuredForOAuth:
                    // Pop back to the confirmation screen for OAuth login to continue.
                    navigationStackCoordinator.pop(animated: false)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator) { [weak self] in
            self?.stateMachine.tryEvent(.cancelledPasswordLogin(previousState: fromState))
        }
    }
    
    // MARK: - Bug Report
    
    private func startBugReportFlow() {
        let coordinator = BugReportFlowCoordinator(parameters: .init(flow: .authentication(appSettings),
                                                                     presentationMode: .sheet(navigationStackCoordinator),
                                                                     bugReportService: bugReportService,
                                                                     bugReportHook: appHooks.bugReportHook,
                                                                     userIndicatorController: userIndicatorController))
        coordinator.actionsPublisher.sink { [weak self] action in
            switch action {
            case .complete:
                self?.stateMachine.tryEvent(.bugReportFlowComplete)
            }
        }
        .store(in: &cancellables)
        
        bugReportFlowCoordinator = coordinator
        coordinator.start()
    }
    
    // MARK: - Developer Options
    
    private func showDeveloperOptionsScreen() {
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = DeveloperOptionsScreenCoordinator(appSettings: appSettings,
                                                            screenHook: appHooks.developerOptionsScreenHook,
                                                            clientProxy: nil)
        coordinator.actions
            .sink { action in
                switch action {
                case .clearCache:
                    break // Not sent when clientProxy == nil
                }
            }
            .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissedDeveloperOptions)
        }
    }
    
    // MARK: - Completion
    
    /// AGENT-PLATFORM (1.0.4, lane U): a completed sign-in in a state that takes none (the flow already complete) would
    /// be dropped with its credentials stored and its account reserved: it is discarded instead. (A sink that would
    /// drop one when its flow is gone can't: it is cancelled with its owner.)
    @discardableResult
    private func completeSignIn(with userSession: UserSessionProtocol) -> Bool {
        guard stateMachine.tryEvent(.signedIn, userInfo: userSession) else {
            MXLog.warning("A sign-in completed with nothing to take it; discarding it.")
            Task { [authenticationService] in await authenticationService.discardSignIn(userSession) }
            return false
        }
        return true
    }
    
    private func userHasSignedIn(userSession: UserSessionProtocol) {
        actionsSubject.send(.signInComplete(userSession: userSession))
        
        let newAccountProvider = authenticationService.homeserver.value.accountProvider
        homeserverHistoryManager.addServerToList(newAccountProvider.serverNameOrBaseURL)
    }
}

/// AGENT-PLATFORM (1.0.4, multi-account iOS-5): a screen a web sign-in starts from, which says when Add account came
/// back to an account already signed in on this phone.
@MainActor
protocol AccountAlreadySignedInPresenting {
    func showAccountAlreadySignedIn(userID: String)
}
