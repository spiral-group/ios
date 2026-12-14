//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

enum AccountSwitcherScreenViewModelAction: Equatable {
    case switchAccount(userID: String)
    case addAccount
    /// The shown account was picked: nothing to switch.
    case dismiss
}

struct AccountSwitcherScreenViewState: BindableState {
    /// Every signed-in account, the shown one included, most recently shown first.
    var accounts: [UserSessionDetails]
    /// The shown account's own profile.
    var shownProfile: UserProfile
}

enum AccountSwitcherScreenViewAction {
    case select(userID: String)
    case addAccount
}
