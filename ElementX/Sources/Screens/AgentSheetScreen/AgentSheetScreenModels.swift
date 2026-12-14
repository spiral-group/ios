//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: Agent Platform feature (Brief 0035/0036 / ADR-0048).
// The Spiral feature is built on Element's `TemplateScreenModels.swift`.
// A chat's tools (question 359, item 12, board A): the one screen behind the
// chat's "+". Each of the person's agents as a group with its tools, other
// people's agents with theirs, read-only, then "Add agent". It renders
// `GET /rooms/:room_id/tools` from the session store.
//

import Compound
import SwiftUI

// MARK: - ViewModel → Coordinator actions

enum AgentSheetScreenViewModelAction: Equatable {
    /// "Add a tool" or "All tools": the kinds this agent can take here.
    case addTool(AgentSummary)
    /// A quick row: the form of one kind, straight away.
    case addToolOfKind(AgentToolKind, AgentSummary)
    /// One of the person's own tools.
    case editTool(ActiveToolDetail, AgentSummary)
    /// Someone else's tool, read-only.
    case viewTool(ToolDetail)
    case addAgent
    /// The "…" menu's profile.
    case viewProfile(userID: String)
    case dismiss
}

// MARK: - View ↔ ViewModel state

/// One tool's row.
struct AgentSheetTool: Equatable, Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let icon: KeyPath<CompoundIcons, Image>
    /// On, but the catalogue says it can't fire here: the row offers only turning it off.
    var isUnavailable = false
}

/// What stands in an own agent's group with no tools yet (board 4).
enum AgentSheetQuickAdd: Equatable {
    /// It has tools, so "Add a tool" stands there.
    case none
    /// The catalogue is on its way: the rows hold their place.
    case loading
    /// 1.0.4 (dev walk 2026-12-07): the platform waits for the agent to join the chat before it says what fires here.
    case joining
    /// Rows straight to the form; `hasMore` adds "All tools".
    case kinds([AgentToolKind], hasMore: Bool)
    /// The catalogue couldn't be read, so nothing says what fires here.
    case failed
}

/// An agent and its tools.
struct AgentSheetGroup: Equatable, Identifiable {
    let agent: AgentSummary
    /// "Bohdan's agent", under someone else's agent.
    var ownerLine: String?
    let tools: [AgentSheetTool]
    var quickAdd = AgentSheetQuickAdd.none
    /// The owner's own chat with the agent is theirs with it: the agent stays.
    var canRemoveFromChat = false
    /// AGENT-PLATFORM (1.0.4): someone else's agent, which this person may kick here, joined or still invited. Their own
    /// client removes it (ADR-0082).
    var canRemoveAsModerator = false
    /// AGENT-PLATFORM (1.0.4): invited and not joined yet: «Pending», no tools, and removing it cancels the invite.
    var isPending = false
    
    var id: String {
        agent.id
    }
}

enum AgentSheetListState: Equatable {
    /// `GET /rooms/:room_id/tools` in flight.
    case loading
    /// The person's own agents (editable) and other participants' agents, with their tools (read-only). Brief 0043 P4:
    /// everyone sees the room's full tool picture, each edits only their own.
    case loaded(mine: [AgentSheetGroup], others: [AgentSheetGroup])
    /// The read failed: Retry, never "no tools".
    case failed
}

struct AgentSheetScreenViewState: BindableState {
    /// The chat's name, under the title.
    let roomName: String?
    var listState: AgentSheetListState = .loading
    /// The agent on its way out of the chat.
    var removingAgentID: String?
    /// The sync's state at the top while the stream is not live (decision 289).
    var syncStatus: PlatformSyncStatus?
    /// AGENT-PLATFORM (1.0.4): «Add agent» is an invite, so it shows only to someone the room lets invite, as Element's own
    /// Invite does; to anyone else the invite would end in a 403.
    var canAddAgent = false
    /// AGENT-PLATFORM (1.0.4): no agent here and no way to add one: the sheet says so rather than standing blank.
    var showsCannotAddNote: Bool {
        guard !canAddAgent, case .loaded(let mine, let others) = listState else { return false }
        return mine.isEmpty && others.isEmpty
    }
    var bindings = AgentSheetScreenViewStateBindings()
}

struct AgentSheetScreenViewStateBindings {
    var alertInfo: AlertInfo<AgentSheetScreenAlertType>?
}

enum AgentSheetScreenAlertType: Hashable {
    case confirmRemove
    /// AGENT-PLATFORM (1.0.4): removing someone else's agent as the room's moderator.
    case confirmRemoveAsModerator
    case removeFailed
    case turnOffFailed
    /// A tool whose kind, trigger or scope this build does not know.
    case needsUpdate
    /// A listed tool that can't fire for this agent here.
    case unavailable
    /// A tool set up in a way the form can't say (a trigger of the other moment, a call tool for some speakers only),
    /// which no update helps: only off.
    case notEditableHere
}

// MARK: - View → ViewModel actions

enum AgentSheetScreenViewAction {
    /// Retry after a failed read of the room's tools.
    case retry
    /// Retry after a failed read of an agent's catalogue.
    case retryCatalog(agentID: String)
    case selectTool(agentID: String, toolID: String)
    case addTool(agentID: String)
    case addToolOfKind(AgentToolKind, agentID: String)
    case viewProfile(agentID: String)
    case removeAgent(agentID: String)
    /// AGENT-PLATFORM (1.0.4): «Remove from chat» on someone else's agent; `agentID` is its group's.
    case removeAsModerator(agentID: String)
    case addAgent
    case done
}
