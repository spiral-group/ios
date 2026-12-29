//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDK // AGENT-PLATFORM (1.0.5)
import SwiftUI

typealias AuthenticationStartScreenViewModelType = StateStoreViewModelV2<AuthenticationStartScreenViewState, AuthenticationStartScreenViewAction>

class AuthenticationStartScreenViewModel: AuthenticationStartScreenViewModelType, AuthenticationStartScreenViewModelProtocol {
    private let authenticationService: AuthenticationServiceProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    // AGENT-PLATFORM (Brief 0073 / ADR-0008).
    private let appSettings: AppSettings
    
    private let canReportProblem: Bool
    private let ageCheckService: AgeCheckService? // AGENT-PLATFORM (1.0.5)
    private var isAgeBeingChecked = false // AGENT-PLATFORM (1.0.5)
    
    private var actionsSubject: PassthroughSubject<AuthenticationStartScreenViewModelAction, Never> = .init()
    
    var actions: AnyPublisher<AuthenticationStartScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    // AGENT-PLATFORM (Brief 0083 L1b): no provisioningParameters (Element's provisioning links), and no
    // appMediator, mediaProvider or notificationCenter: they opened, drew and refreshed the Element Classic account.
    init(authenticationService: AuthenticationServiceProtocol,
         isAddingAccount: Bool,
         appSettings: AppSettings,
         userIndicatorController: UserIndicatorControllerProtocol,
         ageCheckService: AgeCheckService? = nil) { // AGENT-PLATFORM (1.0.5)
        self.authenticationService = authenticationService
        self.userIndicatorController = userIndicatorController
        self.appSettings = appSettings
        self.ageCheckService = ageCheckService // AGENT-PLATFORM (1.0.5)
        canReportProblem = appSettings.bundledBugReportRageshakeConfiguration.isEnabled
        
        let isQRCodeScanningSupported = !ProcessInfo.processInfo.isiOSAppOnMac
        
        // AGENT-PLATFORM (Brief 0083 L1b): no Element Classic account to welcome back.
        let mode: AuthenticationStartScreenViewState.Mode = isAddingAccount ? .addAccount : .welcome
        
        let initialViewState = if !appSettings.allowOtherAccountProviders {
            // AGENT-PLATFORM: closed-deployment branch still honours
            // appSettings.showCreateAccountButton instead of forcing false.
            // Our v1.0 SaaS only offers spiral.md but MAS allows open
            // signup, so the Create Account button must remain available.
            AuthenticationStartScreenViewState(mode: mode,
                                               serverNameOrBaseURL: appSettings.accountProviders.count == 1 ? appSettings.accountProviders[0].serverNameOrBaseURL : nil,
                                               showCreateAccountButton: appSettings.showCreateAccountButton,
                                               showQRCodeLoginButton: isQRCodeScanningSupported && appSettings.qrCodeLoginEnabled,
                                               hideBrandChrome: appSettings.hideBrandChrome)
        } else { // AGENT-PLATFORM (Brief 0083 L1b): no provisioning link branch
            // The default configuration.
            AuthenticationStartScreenViewState(mode: mode,
                                               serverNameOrBaseURL: nil,
                                               showCreateAccountButton: appSettings.showCreateAccountButton,
                                               showQRCodeLoginButton: isQRCodeScanningSupported && appSettings.qrCodeLoginEnabled,
                                               hideBrandChrome: appSettings.hideBrandChrome)
        }
        
        super.init(initialViewState: initialViewState)
        
        if ageCheckService?.isClosed == true { // AGENT-PLATFORM (1.0.5): there to export or delete, not for a new account.
            state.showCreateAccountButton = false
        }
        
        // AGENT-PLATFORM (Brief 0073): the invitation arrives through the
        // app coordinator (a deep link or the App Clip); it lands in
        // AppSettings and the banner follows.
        state.pendingInvite = appSettings.pendingInvite
        appSettings.pendingInvitePublisher
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.pendingInvite, on: self)
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (1.0.5): or the server's word that it can't be used.
        state.deadInvitation = appSettings.deadInvitation
        appSettings.deadInvitationPublisher
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.deadInvitation, on: self)
            .store(in: &cancellables)
    }
    
    override func process(viewAction: AuthenticationStartScreenViewAction) {
        switch viewAction {
        case .updateWindow(let window):
            guard state.window != window else { return }
            state.window = window
        case .reportProblem:
            if canReportProblem {
                actionsSubject.send(.reportProblem)
            }
        case .developerOptions:
            actionsSubject.send(.developerOptions)
            
        case .loginWithQR:
            checkAge(.signIn) { self.actionsSubject.send(.loginWithQR) } // AGENT-PLATFORM (1.0.5)
        case .login:
            checkAge(.signIn) { await self.login() } // AGENT-PLATFORM (1.0.5)
        case .register:
            // AGENT-PLATFORM (ADR-0005 auth v2): a public single-server
            // messenger goes straight into the provider's OIDC flow —
            // never via the server-confirmation screen. Mirrors `.login`;
            // the identity page itself offers the create-account path
            // (MAS's `prompt=create` is broken upstream, element-hq/
            // matrix-authentication-service#3429, so login/register share
            // one authorization URL on this stack).
            //
            // AGENT-PLATFORM (1.0.3, operator 2026-11-21): no invitation screen here. An invitation that came with a link
            // or the App Clip rides along; without one, the web registration's first step asks for it, with the inviter's
            // name and the used-up and expired cases.
            checkAge(.createAccount) { await self.register() } // AGENT-PLATFORM (1.0.5): before the web page.
        case .cancelAddingAccount:
            // AGENT-PLATFORM (1.0.4, lane T): a first sign-in has no account to go back to.
            guard state.mode == .addAccount else { return }
            actionsSubject.send(.cancelAddingAccount)
        }
    }
    
    // MARK: - Private
    
    private func login() async { // AGENT-PLATFORM (Brief 0083 L1b): no Element Classic account
        if let serverNameOrBaseURL = state.serverNameOrBaseURL {
            await loginDirectly(using: serverNameOrBaseURL) // AGENT-PLATFORM (Brief 0083 L1b): no provisioning link's login hint
        } else {
            actionsSubject.send(.login) // No need to configure anything here, continue the flow.
        }
    }
    
    // AGENT-PLATFORM (ADR-0005 auth v2): the register twin of `login()` —
    // with the single fixed provider we configure it and jump straight to
    // OAuth; only a provider-less build falls through to the legacy flow.
    private func register() async {
        if let serverNameOrBaseURL = state.serverNameOrBaseURL {
            await loginDirectly(using: serverNameOrBaseURL, flow: .register)
        } else {
            actionsSubject.send(.register)
        }
    }
    
    // AGENT-PLATFORM (Brief 0083 L1b): no fallback URL, only the Classic account had one.
    private func loginDirectly(using serverNameOrBaseURL: String,
                               loginHint: String? = nil,
                               flow: AuthenticationFlow = .login) async { // AGENT-PLATFORM (ADR-0005): `flow`
        startLoading()
        defer { stopLoading() }
        
        if case .failure = await authenticationService.configure(for: serverNameOrBaseURL, flow: flow) {
            // As the server was provisioned, we don't worry about the specifics and show a generic error to the user.
            displayError()
            return
        }
        
        guard authenticationService.homeserver.value.loginMode.supportsOAuthFlow else {
            actionsSubject.send(.loginDirectlyWithPassword(loginHint: loginHint))
            return
        }
        
        guard let window = state.window else {
            displayError()
            return
        }
        
        switch await authenticationService.urlForOAuthLogin(loginHint: loginHint) {
        case .success(let oAuthData):
            actionsSubject.send(.loginDirectlyWithOAuth(data: oAuthData, window: window))
        case .failure:
            displayError()
        }
    }
    
    /// AGENT-PLATFORM (1.0.5, docs/DESIGNS/age-signal-check.md § 10): an account is created, or signed in to, once the rule
    /// allows it. Refused or not shared, the root shows the closed app instead. Signing in to a closed app, to export or
    /// delete, isn't checked: it opens nothing.
    private func checkAge(_ situation: SpiralAgeSituation, after pause: Duration = .zero, thenContinue next: @escaping () async -> Void) {
        guard let ageCheckService, !ageCheckService.isClosed else {
            Task { await next() }
            return
        }
        guard !isAgeBeingChecked else { return }
        isAgeBeingChecked = true
        state.bindings.alertInfo = nil
        Task {
            startLoading()
            try? await Task.sleep(for: pause)
            let decision = await ageCheckService.check(situation) { [weak self] in self?.stopLoading() }
            stopLoading()
            isAgeBeingChecked = false
            switch decision {
            case .allow, .allowForNow:
                await next()
            case .askToTryAgain:
                state.bindings.alertInfo = AlertInfo(id: .notChecked,
                                                     title: UntranslatedL10n.screenAgeCheckFailed,
                                                     primaryButton: .init(title: UntranslatedL10n.screenAgeCheckTryAgain) { [weak self] in
                                                         self?.checkAge(situation, after: SpiralNoticeScreenViewModel.alertClosingTime, thenContinue: next)
                                                     },
                                                     secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
            case .askToShare, .askToVerify, .refuse:
                break
            }
        }
    }
    
    // MARK: - User Indicators
    
    private let loadingIndicatorID = "\(AuthenticationStartScreenViewModel.self)-Loading"
    
    private func startLoading() {
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorID,
                                                              type: .modal,
                                                              title: L10n.commonLoading,
                                                              persistent: true))
    }
    
    private func stopLoading() {
        userIndicatorController.retractIndicatorWithId(loadingIndicatorID)
    }
    
    private func displayError() {
        state.bindings.alertInfo = AlertInfo(id: .genericError)
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5): the web page remembered the account signed in, and the person
    /// continued as it. Says so in place of «Unknown error»; the way out is the page's other account.
    func showAccountAlreadySignedIn(userID: String) {
        state.bindings.alertInfo = AlertInfo(id: .accountAlreadySignedIn,
                                             title: UntranslatedL10n.screenAddAccountAlreadySignedIn(userID))
    }
}
