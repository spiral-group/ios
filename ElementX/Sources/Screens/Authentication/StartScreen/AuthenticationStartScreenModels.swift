//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import SwiftUI

enum AuthenticationStartScreenViewModelAction: Equatable {
    case loginWithQR
    case login
    case register
    
    case loginDirectlyWithOAuth(data: OAuthAuthorizationDataProxy, window: UIWindow)
    case loginDirectlyWithPassword(loginHint: String?)
    
    case cancelAddingAccount
    
    case reportProblem
    case developerOptions
}

struct AuthenticationStartScreenViewState: BindableState {
    enum Mode: Equatable {
        case welcome
        case addAccount
        // AGENT-PLATFORM (Brief 0083 L1b): no Element Classic modes, its import is gone.
    }
    
    var mode: Mode
    
    let serverNameOrBaseURL: String?
    var showCreateAccountButton: Bool // AGENT-PLATFORM (1.0.5): not in a closed app.
    let showQRCodeLoginButton: Bool
    let hideBrandChrome: Bool
    
    // AGENT-PLATFORM (Brief 0073 / ADR-0008): the invitation the person
    // arrived with, if any — drives the "invited by" banner.
    var pendingInvite: PendingInvite?
    var deadInvitation: DeadInvitation? // AGENT-PLATFORM (1.0.5): one that can't be used, said in the banner's place.
    
    /// The presentation anchor used for OAuth authentication.
    var window: UIWindow?
    
    var bindings = AuthenticationStartScreenViewStateBindings()
    
    // AGENT-PLATFORM (1.0.4, lane T): no navigationTitle or navigationBarHidden, the blue screen has no bar since L1b.
    
    /// AGENT-PLATFORM (1.0.4, lane T): whether there's an account to go back to, Add account's way out. The bar is
    /// hidden on the blue, so the screen draws the button itself.
    var showsBackButton: Bool {
        mode == .addAccount
    }
    
    /// AGENT-PLATFORM (Brief 0073; 1.0.5): whoever came by an invitation has no account, whether it can be used or not.
    var leadsWithCreateAccount: Bool {
        (pendingInvite != nil || deadInvitation != nil) && showCreateAccountButton
    }
    
    var loginButtonTitle: String {
        if serverNameOrBaseURL != nil {
            // AGENT-PLATFORM (ADR-0005 auth v2): a public single-server
            // messenger never surfaces the homeserver domain — plain
            // "Sign in" instead of upstream's "Sign in to <server>".
            UntranslatedL10n.screenStartSignIn
        } else if showQRCodeLoginButton {
            L10n.screenOnboardingSignInManually
        } else {
            L10n.actionContinue
        }
    }
}

struct AuthenticationStartScreenViewStateBindings {
    var alertInfo: AlertInfo<AuthenticationStartScreenAlertType>?
    // AGENT-PLATFORM (Brief 0083 L1b): no showClassicAppBackupInstructions.
    // AGENT-PLATFORM (1.0.3): no «Have an invitation?» sheet — the web registration's first step asks for one.
}

enum AuthenticationStartScreenAlertType {
    case genericError
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5): Add account came back to an account already signed in.
    case accountAlreadySignedIn
    /// AGENT-PLATFORM (1.0.5): an account can't be created before the store answers.
    case notChecked
}

enum AuthenticationStartScreenViewAction {
    /// Updates the window used as the OAuth presentation anchor.
    case updateWindow(UIWindow)
    case developerOptions
    case reportProblem
    
    case loginWithQR
    case login
    case register
    
    // AGENT-PLATFORM (Brief 0083 L1b): no Element Classic actions.
    
    case cancelAddingAccount
}
