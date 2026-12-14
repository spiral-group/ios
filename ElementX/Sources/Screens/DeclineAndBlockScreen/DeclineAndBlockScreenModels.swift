//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

enum DeclineAndBlockScreenViewModelAction: Equatable {
    case dismiss(hasDeclined: Bool)
}

struct DeclineAndBlockScreenViewState: BindableState {
    var bindings = DeclineAndBlockScreenViewStateBindings()
    /// AGENT-PLATFORM (1.0.4, AD63): whether blocking the inviter is offered; not an agent whose owner isn't known.
    var offersBlock = true
    
    var isDeclineDisabled: Bool {
        if bindings.shouldReport {
            return bindings.reportReason.isEmpty
        }
        // AGENT-PLATFORM (1.0.4): with no block offered, plain Decline stays possible.
        return offersBlock && !bindings.shouldBlockUser && !bindings.shouldReport
    }
}

struct DeclineAndBlockScreenViewStateBindings {
    var shouldBlockUser = true
    var shouldReport = false
    var reportReason = ""
    
    var alert: AlertInfo<DeclineAndBlockAlertType>?
}

enum DeclineAndBlockScreenViewAction {
    case decline
    case dismiss
}

enum DeclineAndBlockAlertType {
    case declineFailed
}
