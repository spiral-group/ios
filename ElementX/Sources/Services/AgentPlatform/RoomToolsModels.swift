//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: the room tools as the screens hold them (Brief 0036 / ADR-0048). Every rule about a tool (what the
// read says, what the catalogue offers, how a write's answer reads, what a form may send) is decided once, in Rust's
// `spiral-platform::tools`, and reached over FFI (docs AGENTS.md § «What both apps share is decided once, in Rust»).
// The app keeps the HTTP, the retries, the screens and the words.
//

import Foundation
import MatrixRustSDK

// MARK: - The tool's own types, as Rust has them

typealias ToolParams = SpiralToolParams
typealias TriggerKind = SpiralTriggerKind
typealias AudienceScope = SpiralAudienceScope
typealias ToolAppliesToViewer = SpiralToolAppliesToViewer

nonisolated extension SpiralToolParams {
    /// The kind's tag, a newer one's included.
    var kind: String {
        spiralToolOwnLabel(params: self).kind
    }
}

nonisolated extension SpiralAudienceScope {
    /// The people a scope names; none for a scope that names nobody.
    var members: [String] {
        switch self {
        case .anyone, .ownerOnly, .nonSelfNonOwner: []
        case .specificSenders(let members), .everyoneExcept(let members), .unknown(_, let members): members
        }
    }
}

// MARK: - Read model (`GET /rooms/{room_id}/tools`)

/// Room-wide read: every agent joined to the room with its active Tools, as `spiralRoomToolsParse` reads it. Own
/// Tools carry params, trigger and id; other owners' are the safe slice (Brief 0035).
nonisolated struct RoomToolsView: Equatable {
    // periphery:ignore - documents the read
    let roomID: String
    let agents: [RoomToolAgentEntry]
}

/// One agent joined to the room, with its active Tools.
nonisolated struct RoomToolAgentEntry: Equatable, Identifiable {
    var id: String {
        agentID
    }

    let agentID: String
    let matrixUserID: String
    let displayName: String
    let ownerUserID: String?
    /// True when this agent is owned by the caller (full Tool detail).
    let isMine: Bool
    let tools: [RoomToolView]
}

/// One active Tool as the read has it.
nonisolated struct RoomToolView: Equatable, Identifiable {
    /// What a list keys the row by: the tool's id, else its place in the read (Rust's).
    let id: String
    /// Tool id for the owner's own tools; `nil` in the safe slice.
    let toolID: String?
    /// Tool kind tag (`translate` / `live_translate` / …), a newer one's included.
    let toolKind: String
    /// Trigger tag (`on_message` / `on_voice_call`).
    let triggerKind: String
    /// The language of a translate kind, public for every agent (Brief 0044).
    let targetLanguage: String?
    /// Full typed params; `nil` in the safe slice.
    let params: ToolParams?
    /// Full typed trigger; `nil` in the safe slice.
    let trigger: TriggerKind?
    /// Whether this Tool touches the reader's own messages, on every Tool, own and others'.
    let appliesToViewer: ToolAppliesToViewer

    /// For previews and tests: a read's rows come from Rust with their own `id`.
    init(toolID: String?,
         toolKind: String,
         triggerKind: String,
         targetLanguage: String?,
         params: ToolParams?,
         trigger: TriggerKind?,
         safeSliceSalt: String = "",
         appliesToViewer: ToolAppliesToViewer) {
        id = toolID ?? "\(toolKind).\(triggerKind).\(safeSliceSalt)"
        self.toolID = toolID
        self.toolKind = toolKind
        self.triggerKind = triggerKind
        self.targetLanguage = targetLanguage
        self.params = params
        self.trigger = trigger
        self.appliesToViewer = appliesToViewer
    }
}

nonisolated extension RoomToolsView {
    init(_ rust: SpiralRoomTools) {
        self.init(roomID: rust.roomId, agents: rust.agents.map(RoomToolAgentEntry.init))
    }

    var rustValue: SpiralRoomTools {
        SpiralRoomTools(roomId: roomID, agents: agents.map(\.rustValue))
    }
}

nonisolated extension RoomToolAgentEntry {
    init(_ rust: SpiralRoomToolsAgent) {
        self.init(agentID: rust.agentId,
                  matrixUserID: rust.matrixUserId,
                  displayName: rust.displayName,
                  ownerUserID: rust.ownerUserId,
                  isMine: rust.isMine,
                  tools: rust.tools.map(RoomToolView.init))
    }

    var rustValue: SpiralRoomToolsAgent {
        SpiralRoomToolsAgent(agentId: agentID,
                             matrixUserId: matrixUserID,
                             displayName: displayName,
                             ownerUserId: ownerUserID,
                             isMine: isMine,
                             tools: tools.map(\.rustValue))
    }
}

nonisolated extension RoomToolView {
    init(_ rust: SpiralRoomTool) {
        id = rust.id
        toolID = rust.toolId
        toolKind = rust.toolKind
        triggerKind = rust.triggerKind
        targetLanguage = rust.targetLanguage
        params = rust.params
        trigger = rust.trigger
        appliesToViewer = rust.appliesToViewer
    }

    var rustValue: SpiralRoomTool {
        SpiralRoomTool(id: id,
                       toolId: toolID,
                       toolKind: toolKind,
                       triggerKind: triggerKind,
                       targetLanguage: targetLanguage,
                       params: params,
                       trigger: trigger,
                       appliesToViewer: appliesToViewer)
    }
}

// MARK: - Catalog (`GET /agents/{id}/rooms/{room_id}/tools/catalog`)

/// What the catalogue says for one agent in one room, as `spiralToolsCatalogParse` reads it.
nonisolated struct ToolsCatalogView: Equatable, Sendable { // swiftformat:disable:this redundantSendable
    /// Languages the `translate` (text) Tool may target (Brief 0047 / ADR-0062).
    let textTranslationLanguages: [AgentLanguage]
    /// Languages the `live_translate` (voice) Tool may target; an off-list code crashes the runtime session.
    let voiceTranslationLanguages: [AgentLanguage]
    /// The tool kinds that can fire in this room as the owner sees it, as the wire has them (ADR-0088).
    /// `spiralToolOffer` makes the screens' list.
    let availableToolKinds: [String]
    /// The kinds whose arm asks for the person's AI consent first, while it is off (operator, 2026-12-03). A kind
    /// missing here is decided by the arm's own refusal.
    var aiConsentKinds: [String] = []
}

nonisolated extension ToolsCatalogView {
    init(_ rust: SpiralToolsCatalog) {
        self.init(textTranslationLanguages: rust.textLanguages.map { AgentLanguage(code: $0.code, displayName: $0.displayName) },
                  voiceTranslationLanguages: rust.voiceLanguages.map { AgentLanguage(code: $0.code, displayName: $0.displayName) },
                  availableToolKinds: rust.availableToolKinds,
                  aiConsentKinds: rust.aiConsentKinds)
    }

    /// What the screens offer from this catalogue.
    var offer: SpiralToolOffer {
        spiralToolOffer(availableToolKinds: availableToolKinds)
    }
}

// MARK: - Writes (`POST …/tools`, `DELETE …/tools/{tool}`)

/// Why a write didn't happen, as Rust reads the answer (A3: a refusal is its problem `type` and its status together).
nonisolated extension SpiralToolWriteError: @retroactive Error { }

nonisolated extension SpiralToolWriteError {
    /// What the owner reads. On the model so the arm form, the tools list and the call's translation say the same
    /// words.
    var message: String {
        switch self {
        case .capReached: UntranslatedL10n.screenArmToolErrorCapReached
        case .duplicate: UntranslatedL10n.screenArmToolErrorDuplicate
        case .replacedGone: UntranslatedL10n.screenArmToolErrorReplacedGone
        case .doesNotFireHere: UntranslatedL10n.screenArmToolErrorDoesNotFireHere
        case .agentDoesNotJoinCalls: UntranslatedL10n.screenArmToolErrorAgentDoesNotJoinCalls
        case .forbidden: UntranslatedL10n.screenArmToolErrorForbidden
        case .server: UntranslatedL10n.screenArmToolErrorServer
        // Refused again after the person allowed AI: the generic error, never a second sheet.
        case .aiConsentRequired, .unknown: L10n.errorUnknown
        }
    }
}

/// Why an arm through `ToolArmingConsent` didn't happen.
nonisolated enum RoomToolArmError: Error, Equatable {
    /// The backend's answer.
    case write(SpiralToolWriteError)
    /// The person was asked to allow AI for this arm and answered «Not now»: nothing was armed, and nothing is said.
    case aiConsentNotGiven
}
