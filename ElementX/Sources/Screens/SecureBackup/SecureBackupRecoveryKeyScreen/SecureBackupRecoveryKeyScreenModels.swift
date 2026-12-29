//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SwiftUI

enum SecureBackupRecoveryKeyScreenViewModelAction {
    case complete
}

/// Where the screen is being shown, which decides what its final button says.
enum SecureBackupRecoveryKeyScreenPresentationContext {
    case standard
    /// The screen is part of removing the device, after which the removal carries on.
    case deviceRemoval
}

enum SecureBackupRecoveryKeyScreenViewMode {
    case setupRecovery
    case changeRecovery
    case fixRecovery
    /// The user already has a recovery key and wants to make sure that it is correct.
    case checkRecovery
    case unknown
}

/// What is known about the recovery key the user has entered to check it.
nonisolated enum SecureBackupRecoveryKeyValidity: Equatable {
    case unchecked
    case checking
    case invalid
}

struct SecureBackupRecoveryKeyScreenViewState: BindableState {
    /// Whether the screen is presented modally or within a navigation stack.
    var isModallyPresented: Bool
    
    /// AGENT-PLATFORM (1.0.3): a `var`, as an unknown state settles to the real one while the screen is open.
    var mode: SecureBackupRecoveryKeyScreenViewMode
    let presentationContext: SecureBackupRecoveryKeyScreenPresentationContext
    /// Whether the new recovery key is saved and the screen is showing that it is now active.
    var isCompleted = false
    var keyValidity = SecureBackupRecoveryKeyValidity.unchecked
    
    var recoveryKey: String?
    var doneButtonEnabled = false
    
    var bindings: SecureBackupRecoveryKeyScreenViewBindings
    
    /// Setting up or changing the key goes straight to generating it, so the introduction is never seen.
    private var hasKey: Bool {
        recoveryKey != nil
    }
    
    /// The title of the button that closes the screen once the new recovery key is active.
    var completionButtonTitle: String {
        switch presentationContext {
        case .standard:
            L10n.actionDone
        case .deviceRemoval:
            // AGENT-PLATFORM (decision 187): it goes on with the sign-out, «Sign out», not «Continue to remove this device».
            UntranslatedL10n.screenSignoutConfirmationDialogSubmitSpiral
        }
    }
    
    var icon: KeyPath<CompoundIcons, Image> {
        isCompleted ? \.checkCircleSolid : \.keySolid
    }
    
    var iconStyle: BigIcon.Style {
        isCompleted ? .successSolid : .defaultSolid
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy, through `Untranslated.strings`' `*_spiral` keys.
    var title: String {
        guard !isCompleted else { return completedTitle }
        
        switch mode {
        case .setupRecovery:
            return hasKey ? UntranslatedL10n.screenRecoveryKeySaveTitleSpiral : UntranslatedL10n.screenRecoveryKeySetupTitleSpiral
        case .changeRecovery:
            return hasKey ? UntranslatedL10n.screenRecoveryKeySaveTitleSpiral : UntranslatedL10n.screenRecoveryKeyChangeTitleSpiral
        case .fixRecovery:
            return UntranslatedL10n.screenRecoveryKeyConfirmTitleSpiral
        case .checkRecovery:
            return L10n.screenRecoveryKeyCheckTitle
        case .unknown:
            return UntranslatedL10n.screenRecoveryKeyUnknownTitleSpiral
        }
    }
    
    private var completedTitle: String {
        switch mode {
        case .checkRecovery:
            L10n.screenRecoveryKeyCheckSuccessTitle
        case .setupRecovery:
            L10n.screenCustomRecoveryKeySuccessTitle
        default:
            L10n.screenRecoveryKeySuccessTitle
        }
    }
    
    var subtitle: String? {
        guard !isCompleted else { return L10n.screenCustomRecoveryKeySuccessSubtitle }
        
        switch mode {
        case .setupRecovery:
            return hasKey ? UntranslatedL10n.screenRecoveryKeySaveDescriptionSpiral : UntranslatedL10n.screenRecoveryKeySetupDescriptionSpiral
        case .changeRecovery:
            return hasKey ? UntranslatedL10n.screenRecoveryKeySaveDescriptionSpiral : UntranslatedL10n.screenRecoveryKeyChangeDescriptionSpiral
        case .fixRecovery:
            return UntranslatedL10n.screenRecoveryKeyConfirmDescriptionSpiral
        case .checkRecovery:
            return L10n.screenRecoveryKeyCheckSubtitle
        case .unknown:
            return UntranslatedL10n.screenRecoveryKeyUnknownDescriptionSpiral
        }
    }
    
    /// Where to change the recovery key later, shown when the backup has only just been set up.
    // AGENT-PLATFORM (1.0.4): upstream's notice names Element's path (Settings → Encryption → Backup); Spiral's is
    // Settings → Security → Encryption, so the completion screen shows none rather than the wrong one.
    var completionNotice: String? {
        nil
    }
    
    var recoveryKeySubtitle: String? {
        switch mode {
        case .setupRecovery:
            return hasKey ? UntranslatedL10n.screenRecoveryKeySaveKeyDescriptionSpiral : UntranslatedL10n.screenRecoveryKeySetupGenerateKeyDescriptionSpiral
        case .changeRecovery:
            return hasKey ? UntranslatedL10n.screenRecoveryKeySaveKeyDescriptionSpiral : UntranslatedL10n.screenRecoveryKeyChangeGenerateKeyDescriptionSpiral
        case .fixRecovery:
            return UntranslatedL10n.screenRecoveryKeyConfirmKeyDescriptionSpiral
        default:
            return nil
        }
    }
}

struct SecureBackupRecoveryKeyScreenViewBindings {
    var confirmationRecoveryKey = ""
    var alertInfo: AlertInfo<UUID>?
}

enum SecureBackupRecoveryKeyScreenViewAction {
    case copyKey
    case keySaved
    case confirmKey
    /// The user has saved the key and wants to continue, which asks them to confirm that.
    case confirmKeySaved
    /// The user has seen that the new key is active.
    case complete
    /// The text in the field of the key that is being checked has changed.
    case checkedKeyChanged
    /// The user wants the key they have entered to be checked.
    case submitCheckedKey
    case cancel
    /// The recovery state wasn't known when the screen opened: read it again.
    case retry
    // AGENT-PLATFORM (1.0.5): whether an answer that comes late has a screen to be shown on.
    case appeared
    case disappeared
}
