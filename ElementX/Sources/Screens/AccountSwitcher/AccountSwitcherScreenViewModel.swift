//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import SwiftUI

typealias AccountSwitcherScreenViewModelType = StateStoreViewModelV2<AccountSwitcherScreenViewState, AccountSwitcherScreenViewAction>

@MainActor
protocol AccountSwitcherScreenViewModelProtocol {
    var actionsPublisher: AnyPublisher<AccountSwitcherScreenViewModelAction, Never> { get }
    var context: AccountSwitcherScreenViewModelType.Context { get }
}

/// The accounts sheet the Settings tab's long press opens (1.0.4, multi-account iOS-5). It follows the signed-in accounts
/// and the shown account's profile from the first frame, and asks to switch only to another account.
class AccountSwitcherScreenViewModel: AccountSwitcherScreenViewModelType, AccountSwitcherScreenViewModelProtocol {
    private let actionsSubject: PassthroughSubject<AccountSwitcherScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<AccountSwitcherScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }

    init(shownProfilePublisher: CurrentValuePublisher<UserProfile, Never>,
         availableSessionsPublisher: CurrentValuePublisher<[UserSessionDetails], Never>) {
        // Each row loads its avatar through its own account's media provider.
        super.init(initialViewState: .init(accounts: availableSessionsPublisher.value,
                                           shownProfile: shownProfilePublisher.value))

        availableSessionsPublisher
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.accounts, on: self)
            .store(in: &cancellables)

        shownProfilePublisher
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.shownProfile, on: self)
            .store(in: &cancellables)
    }

    // MARK: - Public

    override func process(viewAction: AccountSwitcherScreenViewAction) {
        switch viewAction {
        case .select(let userID):
            actionsSubject.send(userID == state.shownProfile.id ? .dismiss : .switchAccount(userID: userID))
        case .addAccount:
            actionsSubject.send(.addAccount)
        }
    }
}
