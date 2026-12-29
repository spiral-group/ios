//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine

@MainActor
protocol InvitedPeopleScreenViewModelProtocol {
    var actionsPublisher: AnyPublisher<InvitedPeopleScreenViewModelAction, Never> { get }
    var context: InvitedPeopleScreenViewModelType.Context { get }
}
