//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine

protocol PhoneNumberScreenViewModelProtocol {
    var actionsPublisher: AnyPublisher<PhoneNumberScreenViewModelAction, Never> { get }
    var context: PhoneNumberScreenViewModelType.Context { get }
    
    /// The page that confirms a number is closed. What came back from it is on its way by then (`PhoneLinkReturns`).
    func pageClosed(_ outcome: PhoneLinkPresenter.Outcome)
}
