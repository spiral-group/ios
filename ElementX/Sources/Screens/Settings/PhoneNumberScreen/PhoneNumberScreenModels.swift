//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100): Settings → Phone number: adding a number, the one there is, whether people find
// the person by it, its change and its removal.
//

import Foundation

enum PhoneNumberScreenViewModelAction: Equatable {
    /// The page that confirms a number, for the first one and for another alike.
    case confirmNumber
    /// The server has no phone numbers now: there is nothing to show.
    case close
}

struct PhoneNumberScreenViewState: BindableState {
    nonisolated enum Content: Equatable {
        case loading
        /// The number couldn't be read, which isn't «no number».
        case failed
        case missing
        case added(OwnPhoneNumber)
        case unavailable
    }
    
    var content: Content
    /// The switch as the person left it, until the server has said how it is.
    var askedFindable: Bool?
    var isRemoving = false
    /// The page that confirms a number is asked for, or open.
    var isConfirming = false
    /// A page left before it was over is taken up again.
    var hasPageToContinue = false
    /// It confirmed one, which is on its way to the account.
    var isFinishing = false
    var bindings = PhoneNumberScreenViewStateBindings()
    
    var isFindable: Bool {
        if let askedFindable { return askedFindable }
        return if case .added(let number) = content { number.isFindable } else { false }
    }
    
    /// Shown where the page was asked for: the way to the number is one, whoever is working on it.
    var isAddingNumber: Bool {
        isConfirming || isFinishing
    }
    
    /// One change at a time.
    var isBusy: Bool {
        askedFindable != nil || isRemoving || isAddingNumber
    }
}

struct PhoneNumberScreenViewStateBindings {
    var alertInfo: AlertInfo<PhoneNumberScreenAlertType>?
}

enum PhoneNumberScreenAlertType: Hashable {
    case removal
    case notSaved
    case pageNotOpened
    case notConfirmed(PhoneLinkEnd)
}

enum PhoneNumberScreenViewAction {
    /// Each time it comes into view: another account or another device may have taken the number.
    case appeared
    case retry
    case setFindable(Bool)
    case confirmNumber
    case remove
}
