//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

struct DeactivateAccountScreenCoordinatorParameters {
    let clientProxy: ClientProxyProtocol
    let mediaProvider: MediaProviderProtocol // AGENT-PLATFORM (1.0.4): the account's avatar
    let userIndicatorController: UserIndicatorControllerProtocol
    var spiralDeletion: SpiralAccountDeletion? // AGENT-PLATFORM (Brief 0078)
}

enum DeactivateAccountScreenCoordinatorAction {
    case accountDeactivated
}

final class DeactivateAccountScreenCoordinator: CoordinatorProtocol {
    private let viewModel: DeactivateAccountScreenViewModelProtocol
    
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject: PassthroughSubject<DeactivateAccountScreenCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<DeactivateAccountScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(parameters: DeactivateAccountScreenCoordinatorParameters) {
        viewModel = DeactivateAccountScreenViewModel(clientProxy: parameters.clientProxy,
                                                     mediaProvider: parameters.mediaProvider, // AGENT-PLATFORM (1.0.4)
                                                     userIndicatorController: parameters.userIndicatorController,
                                                     spiralDeletion: parameters.spiralDeletion)
    }
    
    func start() {
        viewModel.actionsPublisher.sink { [weak self] action in
            MXLog.info("Coordinator: received view model action: \(action)")
            
            guard let self else { return }
            switch action {
            case .accountDeactivated:
                actionsSubject.send(.accountDeactivated)
            }
        }
        .store(in: &cancellables)
    }
    
    func toPresentable() -> AnyView {
        AnyView(DeactivateAccountScreen(context: viewModel.context))
    }
}
