//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0083, question 383, the operator's pick B of `DESIGNS/0083-call-motion/pill-audit.md`): what the
// agent pill says. At rest it says only whose agent is in the call; when the agent does something for the people in it
// (listens, translates, takes notes, failed to deliver, leaves) it says that instead, in one line, with at most one
// glyph chip. It never says what the screen already shows: speaking is the Halo's, recording is the header's REC, and
// connecting or on hold is the header's status.

import Foundation
import MatrixRustSDK

struct NativeCallAgentPillContent: Equatable {
    /// What the round slot at the leading end holds: the agent's avatar, its Halo bending with its voice, dimmed while it
    /// leaves; or a glyph.
    let slot: SpiralPillSlot
    let line: String
    /// The one glyph beside the line, never a second surface.
    let chip: SpiralPillChip?
    /// The name always, then what it does in words, then how many other agents are here.
    let accessibilityLabel: String

    init(_ state: NativeCallAgentBlockState) {
        let identity = state.isOwn ? UntranslatedL10n.screenNativeCallAgentPillYourAssistant : NativeCallAssistantTitle(displayName: state.name).name
        // What it says, in Rust's priority, one for both apps: on its way while the call rings, leaving, failure,
        // translation, listening, notes, then who it is.
        let pill = spiralCallAgentPill(facts: .init(event: state.event,
                                                    isLeaving: state.isLeaving,
                                                    isTakingNotes: state.isTakingNotes,
                                                    failedDelivery: state.failedDelivery,
                                                    joinsWhenAnswered: state.joinsWhenAnswered))
        let words = Self.words(pill.line)

        slot = pill.slot
        line = words ?? identity
        chip = pill.chip

        let spoken = if let languages = pill.spokenLanguages {
            UntranslatedL10n.a11yNativeCallAgentBlockAiring(identity, NativeCallAgentStatusCopy.spokenLanguages(languages))
        } else if let words {
            UntranslatedL10n.a11yNativeCallAgentBlockRole(identity, words)
        } else {
            UntranslatedL10n.a11yNativeCallAgentPillInCall(identity)
        }
        accessibilityLabel = state.otherAgentCount > 0
            ? UntranslatedL10n.a11yNativeCallAgentPillOtherAgents(spoken, state.otherAgentCount)
            : spoken
    }

    /// Nil: the line is who the agent is.
    private static func words(_ line: SpiralPillLine) -> String? {
        switch line {
        case .joinsWhenAnswered: UntranslatedL10n.screenNativeCallAssistantsJoinsWhenAnswered
        case .leaving: UntranslatedL10n.screenNativeCallAgentCenterLeaving
        case .summaryNotSent: UntranslatedL10n.screenNativeCallAgentPillSummaryNotSent
        case .recordingNotSaved: UntranslatedL10n.screenNativeCallAgentPillRecordingNotSaved
        case .translating: UntranslatedL10n.screenNativeCallAgentPillTranslating
        case .translationPaused: UntranslatedL10n.screenNativeCallAgentPillTranslationPaused
        case .originalVoice: UntranslatedL10n.screenNativeCallAgentPillOriginalVoice
        case .listening: UntranslatedL10n.screenNativeCallAgentPillListening
        case .takingNotes: UntranslatedL10n.screenNativeCallAgentPillTakingNotes
        case .identity: nil
        }
    }
}
