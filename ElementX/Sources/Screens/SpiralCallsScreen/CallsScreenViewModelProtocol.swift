//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine

protocol CallsScreenViewModelProtocol {
    var actionsPublisher: AnyPublisher<CallsScreenViewModelAction, Never> { get }
    var context: CallsScreenViewModelType.Context { get }
    
    /// The tab's list is in front of the other tabs' screens, with nothing over it.
    func setTabShown(_ isShown: Bool)
    /// The app is in front of the person: not in the background, nor under its lock.
    func setAppInFront(_ isInFront: Bool)
    /// The screen is gone for good: its account isn't shown any more, or was signed out.
    func stop()
}
