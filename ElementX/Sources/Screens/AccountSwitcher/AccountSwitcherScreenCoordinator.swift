//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import SwiftUI

struct AccountSwitcherScreenCoordinatorParameters {
    let shownProfilePublisher: CurrentValuePublisher<UserProfile, Never>
    let availableSessionsPublisher: CurrentValuePublisher<[UserSessionDetails], Never>
}

enum AccountSwitcherScreenCoordinatorAction: Equatable {
    case switchAccount(userID: String)
    case addAccount
    case dismiss
}

/// The accounts sheet on the Settings tab (1.0.4, multi-account iOS-5).
final class AccountSwitcherScreenCoordinator: CoordinatorProtocol {
    private let viewModel: AccountSwitcherScreenViewModelProtocol
    private var cancellables = Set<AnyCancellable>()

    private let actionsSubject: PassthroughSubject<AccountSwitcherScreenCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<AccountSwitcherScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }

    /// The sheet's context, read by the tests to pick a row.
    var context: AccountSwitcherScreenViewModelType.Context {
        viewModel.context
    }

    init(parameters: AccountSwitcherScreenCoordinatorParameters) {
        viewModel = AccountSwitcherScreenViewModel(shownProfilePublisher: parameters.shownProfilePublisher,
                                                   availableSessionsPublisher: parameters.availableSessionsPublisher)
    }

    func start() {
        viewModel.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .switchAccount(let userID):
                actionsSubject.send(.switchAccount(userID: userID))
            case .addAccount:
                actionsSubject.send(.addAccount)
            case .dismiss:
                actionsSubject.send(.dismiss)
            }
        }
        .store(in: &cancellables)
    }

    func toPresentable() -> AnyView {
        AnyView(AccountSwitcherScreen(context: viewModel.context))
    }
}
