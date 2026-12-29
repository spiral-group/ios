//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

struct IdentityConfirmationScreenCoordinatorParameters {
    let userSession: UserSessionProtocol
    let userSettings: UserSettings
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): false over a room, where it offers «Close» instead of «Sign out».
    var canSignOut = true
    /// AGENT-PLATFORM (1.0.5): asked when the person signs out: with several accounts on the phone the alert names this one.
    var hasSeveralAccounts: @MainActor () -> Bool = { false }
}

enum IdentityConfirmationScreenCoordinatorAction {
    case otherDevice
    case recoveryKey
    /// Only possible in debug builds.
    case skip
    case reset(hasConfirmationOptions: Bool)
    case logoutWithoutConfirmation
    case close // AGENT-PLATFORM (1.0.4, SDK spiral.28)
}

final class IdentityConfirmationScreenCoordinator: CoordinatorProtocol {
    private let viewModel: IdentityConfirmationScreenViewModelProtocol
    
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject: PassthroughSubject<IdentityConfirmationScreenCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<IdentityConfirmationScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(parameters: IdentityConfirmationScreenCoordinatorParameters) {
        viewModel = IdentityConfirmationScreenViewModel(userSession: parameters.userSession, userSettings: parameters.userSettings,
                                                        canSignOut: parameters.canSignOut, // AGENT-PLATFORM (spiral.28)
                                                        hasSeveralAccounts: parameters.hasSeveralAccounts) // AGENT-PLATFORM (1.0.5)
    }
    
    func start() {
        viewModel.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            
            MXLog.info("Coordinator: received view model action: \(action)")
            switch action {
            case .otherDevice:
                actionsSubject.send(.otherDevice)
            case .recoveryKey:
                actionsSubject.send(.recoveryKey)
            case .skip:
                actionsSubject.send(.skip)
            case .reset(let hasConfirmationOptions):
                actionsSubject.send(.reset(hasConfirmationOptions: hasConfirmationOptions))
            case .logoutWithoutConfirmation:
                actionsSubject.send(.logoutWithoutConfirmation)
            case .close: // AGENT-PLATFORM (1.0.4, SDK spiral.28)
                actionsSubject.send(.close)
            }
        }
        .store(in: &cancellables)
    }
    
    func toPresentable() -> AnyView {
        AnyView(IdentityConfirmationScreen(context: viewModel.context))
    }
    
    // AGENT-PLATFORM (1.0.4, SDK spiral.28): what the chooser shows, so a test can wait until its methods are known;
    // the screen offers «Reset» only then.
    var contextForTesting: IdentityConfirmationScreenViewModelType.Context {
        viewModel.context
    }
    
    // AGENT-PLATFORM (1.0.4, SDK spiral.28): «Reset» chosen.
    func resetForTesting() {
        viewModel.context.send(viewAction: .reset)
    }
}
