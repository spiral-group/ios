//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0085, backend ADR-0094 D9, A.5, Appendix C row 14): the chat's personal tool "Перевод звонков"
// — in calls here I listen in a language; if nobody translates, my assistant does. Reached from the chat's Tools like
// every Tool, and from the call. The language is concrete: resolved from "my language" when saved, and shown.

import Foundation
import MatrixRustSDK

/// Where the screen reads and stores the tool, bound to one chat (and, from the chat's Tools, one assistant).
@MainActor
protocol CallTranslationToolServiceProtocol: AnyObject {
    /// The voice catalog (ADR-0094 A.8). Nil when it was never read.
    func languages() async -> [SpiralCatalogLanguage]?
    /// `.success(nil)` when the chat has no such tool.
    func translationTool() async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError>
    /// Stores the tool as `tool` says, for what the person changed. `consent` asks them about AI where Rust says they may
    /// be asked; without it nobody can be.
    func storeTranslationTool(_ tool: NativeCallTranslationTool,
                              change: NativeCallTranslationToolChange,
                              consent: CallTranslationAIConsent?) async -> NativeCallTranslationToolWrite
}

struct CallTranslationToolScreenViewState: BindableState {
    /// The assistant it is for, under the title; nil in the call.
    var agentDisplayName: String?
    /// The first read is out: rows hold their place, nothing can be changed yet.
    var isLoading = true
    /// The first read failed: nothing is known to change.
    var isLoadFailed = false
    var tool: NativeCallTranslationTool
    /// Why the person's assistant doesn't translate here, or its tool didn't take the last change: said at its row, which
    /// can be tapped again. The read's own word, and after each store Rust's.
    var blocked: SpiralCallTranslationBlock?
    /// How many stores ended with a reason of their own: VoiceOver says each, the same one again too.
    var reasonsGiven = 0
    var catalog: [SpiralCatalogLanguage] = []
    /// "My language", a catalog code: what the tool's language starts as.
    var myLanguage: String
    var isSaving = false
    /// The last change failed and was put back.
    var isSaveFailed = false
    var bindings = CallTranslationToolScreenViewStateBindings()
}

struct CallTranslationToolScreenViewStateBindings {
    var isLanguagePresented = false
    /// The AI consent sheet, while an arm waits on it (operator, 2026-12-03).
    var aiConsentPrompt: ToolAIConsentPrompt?
}

enum CallTranslationToolScreenViewAction {
    case setEnabled(Bool)
    case setTranslatesIfNobodyDoes(Bool)
    /// Nil: "my language", stored as its concrete code.
    case setLanguage(String?)
    case retry
    /// The AI consent sheet with this id went away.
    case aiConsentPromptDismissed(id: UUID)
}

extension SpiralCallTranslationBlock {
    /// The reason beside the assistant's row (operator, 2026-12-22).
    var reason: String {
        switch self {
        case .aiNotAllowed: UntranslatedL10n.screenAgentActivityReasonAiConsentNeededNotice
        case .noAssistant: UntranslatedL10n.screenNativeCallTranslationToolNoAssistant
        case .capReached: UntranslatedL10n.screenArmToolErrorCapReached
        case .notHere: UntranslatedL10n.screenArmToolErrorDoesNotFireHere
        }
    }
}
