//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

struct AuthenticationStartScreenParameters {
    let authenticationService: AuthenticationServiceProtocol
    // AGENT-PLATFORM (Brief 0083 L1b): no provisioningParameters, Element's provisioning links are gone.
    let isAddingAccount: Bool
    // AGENT-PLATFORM (Brief 0083 L1b): no appMediator or mediaProvider, only Element Classic's account used them.
    let appSettings: AppSettings
    let userIndicatorController: UserIndicatorControllerProtocol
    var ageCheckService: AgeCheckService? // AGENT-PLATFORM (1.0.5)
}

enum AuthenticationStartScreenCoordinatorAction {
    case loginWithQR
    case login
    case register
    
    case loginDirectlyWithOAuth(data: OAuthAuthorizationDataProxy, window: UIWindow)
    case loginDirectlyWithPassword(loginHint: String?)
    
    case cancelAddingAccount
    
    case reportProblem
    case developerOptions
}

final class AuthenticationStartScreenCoordinator: CoordinatorProtocol {
    private var viewModel: AuthenticationStartScreenViewModelProtocol
    private let actionsSubject: PassthroughSubject<AuthenticationStartScreenCoordinatorAction, Never> = .init()
    private var cancellables = Set<AnyCancellable>()
    
    var actions: AnyPublisher<AuthenticationStartScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(parameters: AuthenticationStartScreenParameters) {
        viewModel = AuthenticationStartScreenViewModel(authenticationService: parameters.authenticationService,
                                                       isAddingAccount: parameters.isAddingAccount,
                                                       appSettings: parameters.appSettings,
                                                       userIndicatorController: parameters.userIndicatorController,
                                                       ageCheckService: parameters.ageCheckService) // AGENT-PLATFORM (Brief 0083 L1b)
    }
    
    // MARK: - Public
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5): Add account came back to an account already signed in.
    func showAccountAlreadySignedIn(userID: String) {
        viewModel.showAccountAlreadySignedIn(userID: userID)
    }
    
    /// AGENT-PLATFORM (1.0.4): the alert shown, read by the tests.
    var alertInfo: AlertInfo<AuthenticationStartScreenAlertType>? {
        viewModel.context.alertInfo
    }
    
    /// AGENT-PLATFORM (1.0.4, lane T): the screen's context, for the tests to press its buttons.
    var context: AuthenticationStartScreenViewModelType.Context {
        viewModel.context
    }
    
    func start() {
        viewModel.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .loginWithQR:
                    actionsSubject.send(.loginWithQR)
                case .login:
                    actionsSubject.send(.login)
                case .register:
                    actionsSubject.send(.register)
                    
                case .loginDirectlyWithOAuth(let data, let window):
                    actionsSubject.send(.loginDirectlyWithOAuth(data: data, window: window))
                case .loginDirectlyWithPassword(let loginHint):
                    actionsSubject.send(.loginDirectlyWithPassword(loginHint: loginHint))
                    
                case .cancelAddingAccount:
                    actionsSubject.send(.cancelAddingAccount)
                    
                case .reportProblem:
                    actionsSubject.send(.reportProblem)
                case .developerOptions:
                    actionsSubject.send(.developerOptions)
                }
            }
            .store(in: &cancellables)
    }
    
    func toPresentable() -> AnyView {
        AnyView(AuthenticationStartScreen(context: viewModel.context))
    }
}

// AGENT-PLATFORM (1.0.4, multi-account iOS-5)
extension AuthenticationStartScreenCoordinator: AccountAlreadySignedInPresenting { }
