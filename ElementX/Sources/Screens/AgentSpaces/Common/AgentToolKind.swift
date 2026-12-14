//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0083, question 359): the room tools a person can turn on, and one of their own as the screens
// use it. Every chat-tools screen reads a kind's name, line and icon from here; what a kind is and does comes from
// Rust's `spiral-platform::tools`.
//

import Compound
import MatrixRustSDK
import SwiftUI

/// A tool kind this build knows, as Rust has them.
typealias AgentToolKind = SpiralToolKind

nonisolated extension SpiralToolKind: @retroactive Identifiable, @retroactive CaseIterable {
    public var id: String {
        wire
    }

    /// Every kind this build knows, in the order the screens offer them.
    public static var allCases: [SpiralToolKind] {
        spiralToolKinds()
    }
}

nonisolated extension SpiralToolKind {
    /// The kind of a wire tag; `nil` for one newer than this build.
    init?(wire: String) {
        guard let kind = spiralToolKindFromWire(wire: wire) else { return nil }
        self = kind
    }

    /// The backend's `ToolParams.kind`.
    var wire: String {
        spiralToolKindWire(kind: self)
    }

    /// The call tools; the others act on messages.
    var firesOnCalls: Bool {
        spiralToolKindMoment(kind: self) == .calls
    }

    var needsLanguage: Bool {
        spiralToolKindNeedsLanguage(kind: self)
    }

    var needsInstruction: Bool {
        spiralToolKindNeedsInstruction(kind: self)
    }

    var title: String {
        switch self {
        case .translate: UntranslatedL10n.screenArmToolKindTranslate
        case .simplify: UntranslatedL10n.screenArmToolKindSimplify
        case .correct: UntranslatedL10n.screenArmToolKindCorrect
        case .rephrase: UntranslatedL10n.screenArmToolKindRephrase
        case .summarize: UntranslatedL10n.screenArmToolKindSummarize
        case .custom: UntranslatedL10n.screenArmToolKindCustom
        case .liveTranslate: UntranslatedL10n.screenArmToolLiveCallTitle
        case .callSummary: UntranslatedL10n.screenArmToolCallSummaryTitle
        case .callRecording: UntranslatedL10n.screenArmToolCallRecordingTitle
        }
    }

    /// One line on what it does.
    var explanation: String {
        switch self {
        case .translate: UntranslatedL10n.screenAddToolTranslateSubtitle
        case .simplify: UntranslatedL10n.screenAddToolSimplifySubtitle
        case .correct: UntranslatedL10n.screenAddToolCorrectSubtitle
        case .rephrase: UntranslatedL10n.screenAddToolRephraseSubtitle
        case .summarize: UntranslatedL10n.screenAddToolSummarizeSubtitle
        case .custom: UntranslatedL10n.screenAddToolCustomSubtitle
        case .liveTranslate: UntranslatedL10n.screenAgentCapabilitiesLiveCallSubtitle
        case .callSummary: UntranslatedL10n.screenAgentCapabilitiesCallSummarySubtitle
        case .callRecording: UntranslatedL10n.screenAgentCapabilitiesCallRecordingSubtitle
        }
    }

    var icon: KeyPath<CompoundIcons, Image> {
        ToolDisplayName.icon(forKind: wire)
    }
}

/// A tool's name by the backend's `kind`, for the surfaces that show every kind in a few words: the banner and the
/// timeline's state row. Translate kinds give the base name; a caller with a language composes its own line.
nonisolated enum ToolDisplayName {
    static func name(forKind kind: String) -> String {
        switch AgentToolKind(wire: kind) {
        case .translate, .liveTranslate: UntranslatedL10n.screenArmToolKindTranslate
        case .simplify: UntranslatedL10n.screenArmToolKindSimplify
        case .correct: UntranslatedL10n.screenArmToolKindCorrect
        case .rephrase: UntranslatedL10n.screenArmToolKindRephrase
        case .summarize: UntranslatedL10n.screenArmToolKindSummarize
        case .custom: UntranslatedL10n.screenArmToolKindCustom
        case .callSummary: UntranslatedL10n.screenAgentCapabilitiesCallSummaryTitle
        case .callRecording: UntranslatedL10n.screenAgentCapabilitiesCallRecordingTitle
        // A kind newer than this build: a generic word, never the raw tag.
        case nil: UntranslatedL10n.screenAgentToolsListTitleUnknown
        }
    }
}

nonisolated extension SpiralToolLabel {
    /// A tool's name as Rust labels it: «Translate → English», a rephrase's instruction in its owner's list, else the
    /// kind's name.
    var title: String {
        if let language {
            return UntranslatedL10n.screenAgentToolsListTitleTranslate(TranslationLanguageDisplayName.localizedName(for: language))
        }
        if let instruction {
            return UntranslatedL10n.screenAgentToolsListTitleRephrase(instruction)
        }
        return ToolDisplayName.name(forKind: kind)
    }
}

/// One of the person's own tools: what its form opens from. It needs the id, the params and the trigger, which only an
/// owner's read carries, so a tool of the safe slice can't become one. Whether it opens is Rust's (`spiralToolTap`).
struct ActiveToolDetail: Equatable, Identifiable {
    let toolID: String
    /// `nil` for a kind newer than this build: it can only be turned off.
    let kind: AgentToolKind?
    let params: ToolParams
    let trigger: TriggerKind
    /// "Translate → English".
    let title: String

    var id: String {
        toolID
    }

    init?(_ tool: RoomToolView) {
        guard let toolID = tool.toolID, let params = tool.params, let trigger = tool.trigger else { return nil }
        self.toolID = toolID
        kind = AgentToolKind(wire: tool.toolKind)
        self.params = params
        self.trigger = trigger
        title = spiralToolOwnLabel(params: params).title
    }
}
