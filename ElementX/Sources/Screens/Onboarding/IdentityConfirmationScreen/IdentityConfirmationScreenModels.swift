//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Foundation

enum IdentityConfirmationScreenViewModelAction: Equatable {
    case otherDevice
    case recoveryKey
    /// Only possible in debug builds.
    case skip
    case reset(hasConfirmationOptions: Bool)
    case logoutWithoutConfirmation
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): closed where it was opened over a room (`canSignOut` false).
    case close
}

struct IdentityConfirmationScreenViewState: BindableState {
    enum AvailableActions {
        case recovery
        case interactiveVerification
    }
    
    var availableActions: [AvailableActions]?
    /// Until then only a loading indicator is shown, so the screen doesn't flash for sessions that turn out to be verified.
    var isUnverified: Bool
    let learnMoreURL: URL
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): «Sign out» in the toolbar, as on the first run; opened over a room to
    /// review a post's paused moves it offers «Close» instead, the room's flow having no sign-out of its own.
    var canSignOut = true
    /// AGENT-PLATFORM (1.0.5, Q9): the account being confirmed, always shown, as Element X 26.12.3's account info card
    /// is (drawn as Spiral's account row).
    var account: UserProfile
    
    var bindings = IdentityConfirmationScreenBindings() // AGENT-PLATFORM (decision 314): the sign-out alert.
}

// AGENT-PLATFORM (decision 314): Sign out asks first, in Spiral's words, where upstream 26.11 signs out at once.
struct IdentityConfirmationScreenBindings {
    var alertInfo: AlertInfo<IdentityConfirmationScreenAlertType>?
}

enum IdentityConfirmationScreenAlertType {
    case logout
}

enum IdentityConfirmationScreenViewAction {
    case otherDevice
    case recoveryKey
    /// Only possible in debug builds.
    case skip
    case reset
    case logout
    case close // AGENT-PLATFORM (1.0.4, SDK spiral.28)
}
