//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: Agent Platform feature (Brief 0036 / ADR-0048).
// The Spiral feature is built on Element's `TemplateScreenModels.swift`.
// One tool's form (question 359): an example of what the kind does, its
// settings and whose messages it takes. It composes a typed Tool (the WHAT,
// `ToolParams`) with a typed Trigger (the WHEN, `TriggerKind`) and arms it
// through the three-layer gate via `POST …/tools` (`tool.arm`), or turns the
// edited tool off via `DELETE …/tools/:id` (`tool.disable`).
//

import Foundation
import MatrixRustSDK

// MARK: - ViewModel → Coordinator actions

enum ArmToolScreenViewModelAction {
    /// The arm (or disable) applied through the gate — the coordinator goes
    /// back to the list of tools, which reads them again.
    case finished
    /// User asked to pick specific room members for a member-carrying
    /// scope — the flow coordinator presents the room-member picker and
    /// feeds the selection, with the names it knows, back via `applyMemberSelection`.
    case selectMembers(current: [String])
    /// User asked to pick the target language — the flow coordinator
    /// presents the shared language picker (populated with `languages`, the
    /// transport-specific catalog set) and feeds the chosen code back via
    /// `applyLanguageSelection`.
    case selectLanguage(languages: [AgentLanguage], current: String)
}

// MARK: - Domain

/// The audience-scope options the picker offers, as Rust's form has them: `spiralToolFormOfferedScopes` says which, in
/// display order.
typealias ArmToolScope = SpiralToolFormScope

nonisolated extension SpiralToolFormScope: @retroactive Identifiable {
    public var id: Self {
        self
    }
}

// MARK: - View ↔ ViewModel state

struct ArmToolScreenViewState: BindableState {
    let kind: AgentToolKind
    /// True when editing an existing tool: "Save" and "Turn off", and submit is one arm that replaces it.
    let isEditing: Bool
    /// The agent the tool is for, under the title.
    let agentDisplayName: String
    /// The catalogue's languages are on their way, so the language row can't open yet.
    var isLoadingLanguages = false
    var isSubmitting = false
    /// 1.0.4 low defect #25: the names of the people a tool can be scoped to, by MXID, from the picker and the room's
    /// members. Only what the row shows; the arm carries the MXIDs.
    var memberDisplayNames: [String: String] = [:]
    var bindings: ArmToolScreenViewStateBindings

    var example: ToolExample {
        ToolExample(kind: kind, language: bindings.language)
    }

    /// The form as Rust reads it (A5).
    var form: SpiralToolForm {
        SpiralToolForm(kind: kind,
                       language: bindings.language,
                       instruction: bindings.instruction,
                       scope: bindings.scope,
                       members: bindings.members)
    }

    var canSubmit: Bool {
        spiralToolFormCanSubmit(form: form, isSubmitting: isSubmitting)
    }

    /// The call tools take every call, so they have no one to choose (ADR-0094 A.5: `anyone` for live translation).
    var showsScopeSelector: Bool {
        !kind.firesOnCalls
    }

    /// The scopes the picker offers.
    var offeredScopes: [ArmToolScope] {
        spiralToolFormOfferedScopes(current: bindings.scope)
    }

    /// Whether the chosen «Who» takes people, so the picker's row shows under it (Rust's).
    var showsMembers: Bool {
        spiralToolFormScopeNeedsMembers(scope: bindings.scope)
    }

    /// The row under «Specific people»: the people by name, and by MXID only for someone whose name isn't known or is
    /// blank, so nobody drops out of the list. A name two of them share carries the MXID too, so they can be told apart.
    var membersDescription: String {
        let members = bindings.members
        guard !members.isEmpty else { return UntranslatedL10n.screenArmToolMembersNone }
        let names = members.map { mxid in
            memberDisplayNames[mxid]?.trimmed.nilIfEmpty
        }
        let nameCounts = names.compactMap(\.self).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return zip(members, names).map { mxid, name in
            guard let name else { return mxid }
            return nameCounts[name, default: 0] > 1 ? "\(name) (\(mxid))" : name
        }
        .joined(separator: ", ")
    }

    /// The names a room's members go by, for `memberDisplayNames`.
    static func displayNames(of members: [RoomMemberProxyProtocol]) -> [String: String] {
        members.reduce(into: [:]) { names, member in
            if let name = member.displayName { names[member.userID] = name }
        }
    }

    /// The localized display name for a stored canonical code.
    func displayName(forLanguageCode code: String) -> String {
        TranslationLanguageDisplayName.localizedName(for: code)
    }
}

struct ArmToolScreenViewStateBindings {
    /// Target language (used by `translate` and `live_translate`).
    var language = ""
    /// Free-text instruction (used by `rephrase` + `custom`).
    var instruction = ""
    /// Audience scope for the trigger.
    var scope: ArmToolScope = .anyone
    /// Concrete MXIDs for a member-carrying scope.
    var members: [String] = []

    var alertInfo: AlertInfo<ArmToolScreenAlertType>?
    /// AGENT-PLATFORM (operator, 2026-12-03): the AI consent sheet, while an arm waits on it.
    var aiConsentPrompt: ToolAIConsentPrompt?
}

enum ArmToolScreenAlertType: Hashable {
    case armFailed
    case disableFailed
    /// "Turn off" asks first: one tap turns the tool off for everyone in the chat.
    case confirmTurnOff
    /// The catalogue couldn't be read, so there is no language to pick from.
    case languagesFailed
}

// MARK: - View → ViewModel actions

enum ArmToolScreenViewAction {
    /// Arm the Tool (WHAT ⊥ WHEN) through the gate.
    case submit
    /// Turn the edited Tool off (after a confirmation).
    case turnOff
    /// User tapped the member selector row.
    case selectMembers
    /// User tapped the language selector row.
    case selectLanguage
    /// The AI consent sheet with this id went away.
    case aiConsentPromptDismissed(id: UUID)
}

// MARK: - Private helpers

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
