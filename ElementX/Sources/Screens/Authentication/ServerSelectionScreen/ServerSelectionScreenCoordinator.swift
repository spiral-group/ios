//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

struct ServerSelectionScreenCoordinatorParameters {
    /// The service used to authenticate the user.
    let authenticationService: AuthenticationServiceProtocol
    let authenticationFlow: AuthenticationFlow
    let appSettings: AppSettings
    let homeserverHistoryManager: HomeserverHistoryManager
    let userIndicatorController: UserIndicatorControllerProtocol
}

enum ServerSelectionScreenCoordinatorAction {
    case continueWithOAuth(data: OAuthAuthorizationDataProxy, window: UIWindow)
    case continueWithPassword
}

/// Note: This code was brought over from Riot, we should move the authentication service logic into the view model.
final class ServerSelectionScreenCoordinator: CoordinatorProtocol {
    private let parameters: ServerSelectionScreenCoordinatorParameters
    private var viewModel: ServerSelectionScreenViewModelProtocol
    
    private let actionsSubject: PassthroughSubject<ServerSelectionScreenCoordinatorAction, Never> = .init()
    private var cancellables = Set<AnyCancellable>()
    
    var actions: AnyPublisher<ServerSelectionScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(parameters: ServerSelectionScreenCoordinatorParameters) {
        self.parameters = parameters
        
        let mode: ServerSelectionScreenMode = if parameters.appSettings.allowOtherAccountProviders {
            .userInput
        } else {
            .picker(parameters.appSettings.accountProviders.map(\.serverNameOrBaseURL))
        }
        
        viewModel = ServerSelectionScreenViewModel(authenticationService: parameters.authenticationService,
                                                   mode: mode,
                                                   authenticationFlow: parameters.authenticationFlow, // AGENT-PLATFORM (Brief 0083 L1b): no appSettings
                                                   homeserverHistoryManager: parameters.homeserverHistoryManager,
                                                   userIndicatorController: parameters.userIndicatorController)
    }
    
    // MARK: - Public
    
    func start() {
        viewModel.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .continueWithOAuth(let oAuthData, let window):
                    actionsSubject.send(.continueWithOAuth(data: oAuthData, window: window))
                case .continueWithPassword:
                    actionsSubject.send(.continueWithPassword)
                }
            }
            .store(in: &cancellables)
    }
    
    func stop() {
        parameters.userIndicatorController.retractAllIndicators()
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5): Add account came back to an account already signed in.
    func showAccountAlreadySignedIn(userID: String) {
        viewModel.showAccountAlreadySignedIn(userID: userID)
    }
    
    /// AGENT-PLATFORM (1.0.4): the alert shown, read by the tests.
    var alertInfo: AlertInfo<ServerSelectionScreenErrorType>? {
        viewModel.context.alertInfo
    }
    
    func toPresentable() -> AnyView {
        AnyView(ServerSelectionScreen(context: viewModel.context))
    }
}

// AGENT-PLATFORM (1.0.4, multi-account iOS-5)
extension ServerSelectionScreenCoordinator: AccountAlreadySignedInPresenting { }
