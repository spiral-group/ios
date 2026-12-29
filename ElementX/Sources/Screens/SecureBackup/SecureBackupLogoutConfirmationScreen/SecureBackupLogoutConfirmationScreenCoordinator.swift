//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

struct SecureBackupLogoutConfirmationScreenCoordinatorParameters {
    let secureBackupController: SecureBackupControllerProtocol
    let homeserverReachabilityPublisher: CurrentValuePublisher<HomeserverReachability, Never>
    let learnMoreURL: URL
    let mode: SecureBackupLogoutConfirmationScreenViewMode
    let accountPublisher: CurrentValuePublisher<UserProfile, Never>? // AGENT-PLATFORM (1.0.5): the account to name
    let mediaProvider: MediaProviderProtocol // AGENT-PLATFORM (1.0.5): its avatar
}

enum SecureBackupLogoutConfirmationScreenCoordinatorAction {
    case cancel
    case checkRecoveryKey(SecureBackupLogoutConfirmationScreenRecoveryKeyContinuation)
    case generateRecoveryKey(SecureBackupLogoutConfirmationScreenRecoveryKeyContinuation)
    case logout
}

final class SecureBackupLogoutConfirmationScreenCoordinator: CoordinatorProtocol {
    private var viewModel: SecureBackupLogoutConfirmationScreenViewModelProtocol
    private let actionsSubject: PassthroughSubject<SecureBackupLogoutConfirmationScreenCoordinatorAction, Never> = .init()
    private var cancellables = Set<AnyCancellable>()
    
    var actions: AnyPublisher<SecureBackupLogoutConfirmationScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(parameters: SecureBackupLogoutConfirmationScreenCoordinatorParameters) {
        viewModel = SecureBackupLogoutConfirmationScreenViewModel(secureBackupController: parameters.secureBackupController,
                                                                  homeserverReachabilityPublisher: parameters.homeserverReachabilityPublisher,
                                                                  learnMoreURL: parameters.learnMoreURL,
                                                                  mode: parameters.mode,
                                                                  accountPublisher: parameters.accountPublisher, // AGENT-PLATFORM (1.0.5)
                                                                  mediaProvider: parameters.mediaProvider) // AGENT-PLATFORM (1.0.5)
    }
    
    func start() {
        viewModel.actions.sink { [weak self] action in
            guard let self else { return }
            
            MXLog.info("Coordinator: received view model action: \(action)")
            
            switch action {
            case .cancel:
                actionsSubject.send(.cancel)
            case .checkRecoveryKey(let continuation):
                actionsSubject.send(.checkRecoveryKey(continuation))
            case .generateRecoveryKey(let continuation):
                actionsSubject.send(.generateRecoveryKey(continuation))
            case .logout:
                actionsSubject.send(.logout)
            }
        }
        .store(in: &cancellables)
    }
    
    func toPresentable() -> AnyView {
        AnyView(SecureBackupLogoutConfirmationScreen(context: viewModel.context))
    }
}
