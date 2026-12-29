//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import SwiftUI

struct PhoneNumberScreenCoordinatorParameters {
    let number: OwnPhoneNumberServiceProtocol
    let links: PhoneLinkServiceProtocol
}

final class PhoneNumberScreenCoordinator: CoordinatorProtocol {
    private let viewModel: PhoneNumberScreenViewModelProtocol
    
    var actionsPublisher: AnyPublisher<PhoneNumberScreenViewModelAction, Never> {
        viewModel.actionsPublisher
    }
    
    init(parameters: PhoneNumberScreenCoordinatorParameters) {
        viewModel = PhoneNumberScreenViewModel(number: parameters.number, links: parameters.links)
    }
    
    func pageClosed(_ outcome: PhoneLinkPresenter.Outcome) {
        viewModel.pageClosed(outcome)
    }
    
    func toPresentable() -> AnyView {
        AnyView(PhoneNumberScreen(context: viewModel.context))
    }
}
