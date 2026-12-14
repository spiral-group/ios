//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

enum AIConsentPromptScreenViewModelAction: Equatable {
    /// The person decided; the onboarding moves on. AGENT-PLATFORM (operator, 2026-12-03): whether they allowed AI, for
    /// a tool's arm that waits on it.
    case done(isAllowed: Bool)
}

enum AIConsentPromptScreenViewAction {
    case allow
    case notNow
}

struct AIConsentPromptScreenViewState: BindableState {
    /// The disclosure and a link to the privacy policy.
    let content: AttributedString
    /// AGENT-PLATFORM (operator, 2026-12-03): over a tool's arm, the line on top naming the tool; nil in the onboarding.
    let toolContext: String?
    var isSaving = false
    var bindings = AIConsentPromptScreenViewStateBindings()
    
    init(privacyURL: URL, toolName: String? = nil) {
        toolContext = toolName.map(UntranslatedL10n.screenAiConsentPromptToolContext)
        var link = AttributedString(UntranslatedL10n.screenAiConsentPromptPrivacyPolicy)
        link.link = privacyURL
        link.bold()
        content = AttributedString(UntranslatedL10n.screenAiConsentPromptContent) + "\n\n" + link
    }
}

struct AIConsentPromptScreenViewStateBindings {
    var alertInfo: AlertInfo<AIConsentPromptScreenAlert>?
}

enum AIConsentPromptScreenAlert {
    case saveFailed
}
