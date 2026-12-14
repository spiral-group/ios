//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation

enum EncryptionResetScreenViewModelAction {
    case requestPassword(passwordPublisher: PassthroughSubject<String, Never>)
    case requestOAuthAuthorisation(url: URL)
    case resetFinished
    case cancel
    case logoutWithoutConfirmation
}

/// How the reset is presented, depending on what else the user could do to confirm their identity.
enum EncryptionResetScreenMode {
    /// The user has another verified device or a recovery key, so resetting is a last resort.
    case hasConfirmationOptions
    /// The user can only reset, and has encrypted rooms whose history will be lost.
    case noOptionsWithEncryptedRooms
    /// The user can only reset, and has no encrypted rooms to lose.
    case noOptionsWithoutEncryptedRooms
    
    /// - Parameter hasEncryptedRooms: Only evaluated when the user has no confirmation options, as it just chooses between the no options modes.
    init(hasConfirmationOptions: Bool, hasEncryptedRooms: @MainActor () async -> Bool) async {
        self = if hasConfirmationOptions {
            .hasConfirmationOptions
        } else if await hasEncryptedRooms() {
            .noOptionsWithEncryptedRooms
        } else {
            .noOptionsWithoutEncryptedRooms
        }
    }
    
    var isResetTheOnlyOption: Bool {
        self != .hasConfirmationOptions
    }
}

struct EncryptionResetScreenViewState: BindableState {
    let mode: EncryptionResetScreenMode
    var bindings: EncryptionResetScreenViewStateBindings
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): «Sign out» beside a reset that is the only option, as on the first run;
    /// opened over a room it offers «Cancel» instead, the room's flow having no sign-out of its own.
    var canSignOut = true
    
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): «Sign out» under the reset button.
    var showsSignOut: Bool { mode.isResetTheOnlyOption && canSignOut }
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): «Cancel» in the toolbar.
    var showsCancel: Bool { !mode.isResetTheOnlyOption || !canSignOut }
}

struct EncryptionResetScreenViewStateBindings {
    var alertInfo: AlertInfo<UUID>?
}

enum EncryptionResetScreenViewAction {
    case reset
    case cancel
    case signOut
}
