//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDK
import SwiftUI

typealias AgentInRoomScreenViewModelType = StateStoreViewModelV2<AgentInRoomScreenViewState, AgentInRoomScreenViewAction>

class AgentInRoomScreenViewModel: AgentInRoomScreenViewModelType, AgentInRoomScreenViewModelProtocol {
    private let agentPlatformService: AgentPlatformServiceProtocol
    private let clientProxy: ClientProxyProtocol
    
    /// Numbers the reads of the room's tools: only the newest one draws the rows.
    private var toolsReadGeneration = 0
    /// Numbers the reads of the agent's rooms, which only `reloadRoom` makes: only the newest one sets the room. Apart
    /// from the tools' numbers, as a tap reads the tools and not the room.
    private var roomReadGeneration = 0
    /// The catalogue's last answer: a failed read doesn't forget it, as the room's tools list keeps its own.
    private var knownToolKinds: [String]?
    
    private let actionsSubject: PassthroughSubject<AgentInRoomScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<AgentInRoomScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(agent: AgentInRoomScreenAgent,
         room: AgentRoomEntry,
         agentPlatformService: AgentPlatformServiceProtocol,
         clientProxy: ClientProxyProtocol,
         mediaProvider: MediaProviderProtocol) {
        self.agentPlatformService = agentPlatformService
        self.clientProxy = clientProxy
        
        super.init(initialViewState: AgentInRoomScreenViewState(agent: agent,
                                                                room: room,
                                                                ownerDMRoomID: AgentRoomLabel.ownerDMRoomID(agentMatrixUserID: agent.matrixUserID,
                                                                                                            clientProxy: clientProxy),
                                                                deviceRoomName: AgentRoomLabel.name(for: room.roomID, clientProxy: clientProxy)),
                   mediaProvider: mediaProvider)
        
        Task { await load() }
    }
    
    // MARK: - Public
    
    override func process(viewAction: AgentInRoomScreenViewAction) {
        MXLog.info("View model: received view action: \(viewAction)")
        
        switch viewAction {
        case .removeTapped:
            guard state.canRemoveFromRoom else { return }
            state.bindings.alertInfo = AlertInfo(id: .confirmRemove,
                                                 title: UntranslatedL10n.screenAgentInRoomRemoveAlertTitle,
                                                 message: UntranslatedL10n.screenAgentInRoomRemoveAlertMessage,
                                                 primaryButton: .init(title: L10n.actionRemove, role: .destructive) { [weak self] in
                                                     self?.context.send(viewAction: .confirmRemove)
                                                 },
                                                 secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
        case .confirmRemove:
            guard state.canRemoveFromRoom else { return }
            Task { await removeFromRoom() }
        case .openChat:
            actionsSubject.send(.openChat(roomID: state.room.roomID))
        case .addTool:
            actionsSubject.send(.addTool)
        case .selectTool(let id):
            guard state.openingToolID == nil else { return }
            Task { await openTool(id: id) }
        }
    }
    
    /// Re-fetch this room's tools (after arm/disable). Walks the
    /// agent-first room view and picks our room back out; the room's own read
    /// runs beside it, and the rows change once, with the room. Each read counts
    /// apart: the newest room read sets the room, the newest tools read the rows,
    /// so an older reload finishing late puts back neither, and a tap's read of
    /// the tools alone doesn't drop the reload's room.
    func reloadRoom() async {
        roomReadGeneration += 1
        let roomGeneration = roomReadGeneration
        async let roomsRead = agentRooms()
        async let toolsRead = readTools()
        let (rooms, tools) = await (roomsRead, toolsRead)
        var fresh: AgentRoomEntry?
        if case .success(let rooms) = rooms {
            fresh = rooms.first { $0.roomID == state.room.roomID }
        }
        if let fresh {
            await nameAudienceMembers(of: fresh)
        }
        // Each read counts apart, so the room and the rows can come from different reads: after a tap's newer tools read
        // fails, the rows of an older read sit beside this room until the next reload. Accepted, as both are true reads.
        if let fresh, roomGeneration == roomReadGeneration {
            state.room = fresh
        }
        showToolLines(from: tools)
    }
    
    /// On open: the room's own read and the people's names side by side; the rows are drawn once both are in.
    private func load() async {
        let room = state.room
        guard !room.activeTools.isEmpty else { return }
        async let names: Void = nameAudienceMembers(of: room)
        async let toolsRead = readTools()
        let tools = await toolsRead
        await names
        showToolLines(from: tools)
    }
    
    /// One read of the room's own tools and its catalogue.
    private struct ToolsRead {
        let roomTools: Result<RoomToolsView, AgentPlatformError>
        /// The catalogue's answer, else its last one; `nil` while none was read, which never makes a tool unavailable.
        let availableToolKinds: [String]?
        /// Its number: only the newest read draws (`isNewest`).
        let generation: Int
    }
    
    /// No read started after `read`.
    private func isNewest(_ read: ToolsRead) -> Bool {
        read.generation == toolsReadGeneration
    }
    
    /// The room's own read and the catalogue, side by side; both are done before either is used.
    private func readTools() async -> ToolsRead {
        toolsReadGeneration += 1
        let generation = toolsReadGeneration
        async let catalog = availableToolKinds()
        async let read = roomTools()
        let (kinds, roomTools) = await (catalog, read)
        // An older read's answer is older than the one kept: only the newest read keeps its catalogue.
        if generation == toolsReadGeneration, let kinds {
            knownToolKinds = kinds
        }
        return ToolsRead(roomTools: roomTools, availableToolKinds: kinds ?? knownToolKinds, generation: generation)
    }
    
    /// AGENT-PLATFORM (1.0.4): each tool's words as the room's own tools list has them, Rust's row from the room's read
    /// and the catalogue («Can't be changed here» included). An older read than the last one changes nothing; a failed
    /// read keeps the words already drawn, and in place of placeholders draws the agent's rooms' words.
    private func showToolLines(from read: ToolsRead) {
        guard isNewest(read) else { return }
        switch read.roomTools {
        case .success(let roomTools):
            guard let agent = ownAgent(in: roomTools) else {
                state.toolLines = .agentRooms
                return
            }
            let rows = agent.tools.compactMap { tool in
                tool.toolID.map { ($0, spiralOwnToolRow(tool: tool.rustValue, availableToolKinds: read.availableToolKinds)) }
            }
            state.toolLines = .rows(Dictionary(rows) { first, _ in first })
        case .failure(let error):
            MXLog.error("Couldn't read the tools of \(state.room.roomID) for their rows: \(error)")
            if state.toolLines == .loading {
                state.toolLines = .agentRooms
            }
        }
    }
    
    private func ownAgent(in roomTools: RoomToolsView) -> RoomToolAgentEntry? {
        roomTools.agents.first { $0.agentID == state.agent.agentID && $0.isMine }
    }
    
    /// The people `room`'s tools are for or not for, by name. Only this device's copy
    /// of the chat knows them, so a chat the owner isn't in keeps the general words.
    private func nameAudienceMembers(of room: AgentRoomEntry) async {
        let wanted = Set(room.activeTools.flatMap { $0.audience?.members ?? [] }).subtracting(state.memberNames.keys)
        guard !wanted.isEmpty, case .joined(let roomProxy) = await clientProxy.roomForIdentifier(room.roomID) else { return }
        for userID in wanted {
            guard case .success(let member) = await roomProxy.getMember(userID: userID),
                  let name = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            state.memberNames[userID] = name
        }
    }
    
    // MARK: - Private
    
    /// The form needs the tool's full settings, which the room's own read carries; this device can read it only when
    /// the owner is in the chat. What a tap opens is Rust's (`spiralToolTap`), with the same dialogs as the room's own
    /// tools list; a catalogue not read leaves `availableToolKinds` out, which never makes a tool unavailable.
    private func openTool(id: String) async {
        state.openingToolID = id
        defer { state.openingToolID = nil }
        
        // The two reads run side by side, and both are done before any answer: the spinner and the tap lock end
        // with the alert, never after a read the screen no longer waits for.
        let read = await readTools()
        showToolLines(from: read)
        let availableToolKinds = read.availableToolKinds
        guard case .success(let roomTools) = read.roomTools,
              let agent = ownAgent(in: roomTools),
              let roomTool = agent.tools.first(where: { $0.toolID == id }) else {
            MXLog.error("Couldn't read tool \(id) in \(state.room.roomID) for its form")
            showToolUnavailable()
            return
        }
        switch spiralToolTap(tool: roomTool.rustValue, isMine: true, availableToolKinds: availableToolKinds) {
        case .editForm, .callTranslation, .detail:
            // `.detail` is someone else's tool, which this own read never is: Rust gives it exactly where the form
            // can't be seeded, so it reads as not available here.
            if let tool = ActiveToolDetail(roomTool) {
                actionsSubject.send(.editTool(tool))
            } else {
                MXLog.error("Tool \(id) in \(state.room.roomID) has no form")
                showToolUnavailable()
            }
        case .unavailableDialog:
            offerTurnOff(toolID: id, id: .unavailable,
                         title: UntranslatedL10n.screenAgentCapabilitiesUnavailable,
                         message: UntranslatedL10n.screenAgentToolsListUnavailableMessage)
        case .needsUpdateDialog:
            offerTurnOff(toolID: id, id: .needsUpdate,
                         title: UntranslatedL10n.screenAgentToolsListNeedsUpdateTitle,
                         message: UntranslatedL10n.screenAgentToolsListNeedsUpdateMessage)
        case .notEditableHereDialog:
            offerTurnOff(toolID: id, id: .notEditableHere,
                         title: UntranslatedL10n.screenAgentToolsListNotEditableTitle,
                         message: UntranslatedL10n.screenAgentToolsListNotEditableMessage)
        }
    }
    
    private func agentRooms() async -> Result<[AgentRoomEntry], AgentPlatformError> {
        await agentPlatformService.fetchAgentRooms(agentID: state.agent.agentID)
    }
    
    private func roomTools() async -> Result<RoomToolsView, AgentPlatformError> {
        await agentPlatformService.fetchRoomTools(roomID: state.room.roomID)
    }
    
    /// The kinds the catalogue says can fire here; `nil` when it couldn't be read, which never makes a tool unavailable.
    private func availableToolKinds() async -> [String]? {
        try? await agentPlatformService.fetchToolsCatalog(agentID: state.agent.agentID, roomID: state.room.roomID).get().availableToolKinds
    }
    
    private func showToolUnavailable() {
        state.bindings.alertInfo = AlertInfo(id: .toolUnavailable,
                                             title: UntranslatedL10n.screenAgentInRoomToolUnavailable,
                                             message: UntranslatedL10n.screenAgentInRoomToolUnavailableMessage)
    }
    
    private func offerTurnOff(toolID: String, id: AgentInRoomScreenAlertType, title: String, message: String) {
        state.bindings.alertInfo = AlertInfo(id: id,
                                             title: title,
                                             message: message,
                                             primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                             secondaryButton: .init(title: UntranslatedL10n.screenArmToolTurnOff, role: .destructive) { [weak self] in
                                                 Task { await self?.turnOff(toolID: toolID) }
                                             })
    }
    
    private func turnOff(toolID: String) async {
        switch await agentPlatformService.disableTool(agentID: state.agent.agentID, roomID: state.room.roomID, toolID: toolID) {
        case .success:
            MXLog.info("Turned off tool \(toolID)")
            await reloadRoom()
        case .failure(let error):
            MXLog.error("Failed to turn off tool \(toolID): \(error)")
            state.bindings.alertInfo = AlertInfo(id: .turnOffFailed, title: L10n.commonError, message: error.message)
            // A tool already gone refuses its turn-off: the room read again drops its row.
            await reloadRoom()
        }
    }
    
    private func removeFromRoom() async {
        state.isRemoving = true
        defer { state.isRemoving = false }
        
        switch await agentPlatformService.leaveRoom(agentID: state.agent.agentID, roomID: state.room.roomID) {
        case .success:
            actionsSubject.send(.removed)
        case .failure(let error):
            MXLog.error("Failed to remove agent from room: \(error)")
            state.bindings.alertInfo = AlertInfo(id: .removeFailed,
                                                 title: UntranslatedL10n.screenAgentInRoomRemoveFailure)
        }
    }
}
