//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0085, question 403; 1.0.5, SDK spiral.10): the call's translation for this person — the languages
// they can listen to (free when someone else's assistant produces them, "2 of 3" when it covers only some speakers),
// what their own assistant would add, the 文A button and its menu, the badges — is Rust's, one answer for both apps
// (`spiral_call_translation_state`), so none of these can disagree. Here is only how the app names its parts.

import Foundation
import MatrixRustSDK

extension SpiralTranslationOption: @retroactive Identifiable {
    public var id: String {
        language
    }
}

nonisolated extension SpiralTranslationState {
    /// What your own assistant is asked for (ADR-0094 D3): "produce for my language". The server picks the speakers it
    /// can still claim, so "Translate the others" is the same write; the production's speakers are for display only.
    var productionParams: SpiralVoiceTranslationParams? {
        production.map { .forLanguage(language: $0.language) }
    }

    func option(for language: String) -> SpiralTranslationOption? {
        options.first { $0.language == language }
    }
}

nonisolated extension SpiralListeningFollowMemory {
    /// The original voices, with nothing held or awaited.
    static var fresh: SpiralListeningFollowMemory {
        SpiralListeningFollowMemory(nowMs: 0, choice: nil, takeoverLanguage: nil, takeoverUntilMs: nil, pendingListen: nil, droppedLanguage: nil)
    }
}

nonisolated extension SpiralTranslationStopMemory {
    static var fresh: SpiralTranslationStopMemory {
        SpiralTranslationStopMemory(serial: 0, producing: [])
    }
}

nonisolated extension SpiralRecordingCoverMemory {
    static var fresh: SpiralRecordingCoverMemory {
        SpiralRecordingCoverMemory(nowMs: 0, cover: nil, isConfirmed: false, settledRefusalAtMs: nil, recorders: [])
    }
}
