//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDK
import SwiftUI

enum SessionVerificationScreenCoordinatorAction {
    case done
}

enum SessionVerificationScreenFlow {
    case deviceInitiator
    case deviceResponder(requestDetails: SessionVerificationRequestDetails)
    case userInitiator(userID: String)
    case userResponder(requestDetails: SessionVerificationRequestDetails)
    
    var isResponder: Bool {
        switch self {
        case .deviceInitiator, .userInitiator:
            false
        case .deviceResponder, .userResponder:
            true
        }
    }
}

struct SessionVerificationScreenCoordinatorParameters {
    let sessionVerificationControllerProxy: SessionVerificationControllerProxyProtocol
    let flow: SessionVerificationScreenFlow
    let userSession: UserSessionProtocol
    /// AGENT-PLATFORM (1.0.5): opens «Devices & sessions» over this screen. Only a verification of somebody else is stopped by
    /// one's own unconfirmed device, so only its flow gives it.
    var showDevices: () -> Void = { }
}

final class SessionVerificationScreenCoordinator: CoordinatorProtocol {
    private var viewModel: SessionVerificationScreenViewModelProtocol
    
    private let actionsSubject: PassthroughSubject<SessionVerificationScreenCoordinatorAction, Never> = .init()
    private var cancellables = Set<AnyCancellable>()
    
    var actions: AnyPublisher<SessionVerificationScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    private let showDevices: () -> Void // AGENT-PLATFORM (1.0.5)
    
    init(parameters: SessionVerificationScreenCoordinatorParameters) {
        showDevices = parameters.showDevices // AGENT-PLATFORM (1.0.5)
        viewModel = SessionVerificationScreenViewModel(sessionVerificationControllerProxy: parameters.sessionVerificationControllerProxy,
                                                       flow: parameters.flow,
                                                       userSession: parameters.userSession)
    }
    
    // MARK: - Public
    
    func start() {
        viewModel.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .finished:
                    actionsSubject.send(.done)
                case .showDevices: // AGENT-PLATFORM (1.0.5)
                    showDevices()
                }
            }
            .store(in: &cancellables)
    }
    
    func stop() {
        viewModel.stop()
    }
    
    func toPresentable() -> AnyView {
        AnyView(SessionVerificationScreen(context: viewModel.context))
    }
}
