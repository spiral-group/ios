//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import SwiftUI

struct ContactsScreenCoordinatorParameters {
    let contacts: SpiralContacts
    let userSession: UserSessionProtocol
    let userIndicatorController: UserIndicatorControllerProtocol
    let analytics: AnalyticsServiceProtocol
}

/// The Calls tab's second half: `CallsScreenCoordinator` shows it under its switch and tells it when it is seen.
final class ContactsScreenCoordinator: CoordinatorProtocol {
    /// Readable for the tab's one search, and for nothing else.
    let viewModel: ContactsScreenViewModelProtocol
    
    var actionsPublisher: AnyPublisher<ContactsScreenViewModelAction, Never> {
        viewModel.actionsPublisher
    }
    
    /// Readable, so a test can tap a row.
    var context: ContactsScreenViewModelType.Context {
        viewModel.context
    }
    
    init(parameters: ContactsScreenCoordinatorParameters) {
        viewModel = ContactsScreenViewModel(contacts: parameters.contacts,
                                            userSession: parameters.userSession,
                                            userIndicatorController: parameters.userIndicatorController,
                                            analytics: parameters.analytics)
    }
    
    /// Its account's flow is gone, another account's is shown: the people go with it.
    func stop() {
        viewModel.stop()
    }
    
    func setTabShown(_ isShown: Bool) {
        viewModel.setTabShown(isShown)
    }
    
    func setAppInFront(_ isInFront: Bool) {
        viewModel.setAppInFront(isInFront)
    }
    
    /// Whose profile is open beside the list, for their row to be marked.
    func setOpenProfile(userID: String?) {
        viewModel.setOpenProfile(userID: userID)
    }
    
    func toPresentable() -> AnyView {
        AnyView(ContactsScreen(context: context, isConnecting: false))
    }
}
