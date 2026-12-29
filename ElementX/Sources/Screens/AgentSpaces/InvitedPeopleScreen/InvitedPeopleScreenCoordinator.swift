//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import SwiftUI

final class InvitedPeopleScreenCoordinator: CoordinatorProtocol {
    private let viewModel: InvitedPeopleScreenViewModelProtocol
    
    var actionsPublisher: AnyPublisher<InvitedPeopleScreenViewModelAction, Never> {
        viewModel.actionsPublisher
    }
    
    /// Readable, so a test can tap a row.
    var context: InvitedPeopleScreenViewModelType.Context {
        viewModel.context
    }
    
    init(people: InvitedPeople, mediaProvider: MediaProviderProtocol?) {
        viewModel = InvitedPeopleScreenViewModel(people: people, mediaProvider: mediaProvider)
    }
    
    func toPresentable() -> AnyView {
        AnyView(InvitedPeopleScreen(context: context))
    }
}
