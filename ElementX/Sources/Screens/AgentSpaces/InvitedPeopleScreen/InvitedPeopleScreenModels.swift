//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

enum InvitedPeopleScreenViewModelAction: Equatable {
    case openProfile(userID: String)
}

struct InvitedPeopleScreenViewState: BindableState {
    var everyone: InvitedPeople.State
}

enum InvitedPeopleScreenViewAction {
    case appeared(userID: String)
    case disappeared(userID: String)
    case openProfile(userID: String)
    case retry
}
