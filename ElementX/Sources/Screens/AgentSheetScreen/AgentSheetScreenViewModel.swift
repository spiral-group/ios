//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: Agent Platform feature (Brief 0035/0036 / ADR-0048).
// The Spiral feature is built on Element's `TemplateScreenViewModel.swift`.
//

import Combine
import MatrixRustSDK
import SwiftUI

typealias AgentSheetScreenViewModelType = StateStoreViewModelV2<AgentSheetScreenViewState, AgentSheetScreenViewAction>

/// Drives `AgentSheetScreen`: the room's tools, grouped by agent, and what the
/// catalogue says of the person's own agents here.
///
/// AGENT-PLATFORM: platform sync (decision 289). The room's tools are the
/// session store's and are read again on `agent.tools` / `agent.rooms` for the
/// owner's own agents. Other people's agents in the room are no change for this
/// owner: they are read when the sheet shows (contract § 5).
class AgentSheetScreenViewModel: AgentSheetScreenViewModelType, AgentSheetScreenViewModelProtocol {
    private let roomID: String
    private let roomProxy: JoinedRoomProxyProtocol
    private let store: AgentsStore
    private let agentPlatformService: any AgentPlatformServiceProtocol
    private let clientProxy: any ClientProxyProtocol
    /// The own agents whose catalogue this screen shows.
    private var shownCatalogAgentIDs: Set<String> = []
    /// AGENT-PLATFORM (1.0.4): the spaces are shown once an invited agent of this server is in the room: they say whose it is.
    private var showsSpaces = false
    /// AGENT-PLATFORM (1.0.4): pending agents whose «someone else's» was read once more, and those being read.
    private var recheckedOwnership: Set<String> = []
    private var recheckingOwnership: Set<String> = []
    
    private let actionsSubject: PassthroughSubject<AgentSheetScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<AgentSheetScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    private var resource: AgentsResource {
        .roomTools(roomID: roomID)
    }
    
    init(roomID: String,
         roomProxy: JoinedRoomProxyProtocol,
         store: AgentsStore,
         agentPlatformService: any AgentPlatformServiceProtocol,
         clientProxy: any ClientProxyProtocol) {
        self.roomID = roomID
        self.roomProxy = roomProxy
        self.store = store
        self.agentPlatformService = agentPlatformService
        self.clientProxy = clientProxy
        super.init(initialViewState: AgentSheetScreenViewState(roomName: roomProxy.infoPublisher.value.displayName))
        
        render()
        store.observe { [weak self] in
            guard let self else { return false }
            render()
            return true
        }
        store.show(resource, by: self)
        // The room's tools carry no avatars or owners' names: the card has an own agent's, the room's member anyone's.
        roomProxy.membersPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] members in
                self?.showSpacesIfAnAgentIsPending(members) // AGENT-PLATFORM (1.0.4)
                self?.render()
            }
            .store(in: &cancellables)
        Task { await roomProxy.updateMembers() }
        // AGENT-PLATFORM (1.0.4): a moderator's «Remove from chat» and «Add agent» follow the power levels.
        roomProxy.infoPublisher
            .map { [$0.powerLevels?.canOwnUserKick() ?? false, $0.powerLevels?.canOwnUserInvite() ?? false] }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.render() }
            .store(in: &cancellables)
        // Others' agents never come on this owner's stream: what is shown is read again as the sheet opens.
        if store.value(resource) != nil, !store.isStale(resource) {
            Task { await store.reread(resource) }
        }
    }
    
    isolated deinit {
        store.stopShowing(resource, by: self)
        if showsSpaces {
            store.stopShowing(.spaces, by: self) // AGENT-PLATFORM (1.0.4)
        }
        for agentID in shownCatalogAgentIDs {
            store.stopShowing(catalogResource(agentID), by: self)
        }
    }
    
    // MARK: - Public
    
    override func process(viewAction: AgentSheetScreenViewAction) {
        MXLog.info("AgentSheetScreenViewModel received view action: \(viewAction)")
        
        switch viewAction {
        case .retry:
            Task { await store.reread(resource) }
        case .retryCatalog(let agentID):
            store.refresh(catalogResource(agentID))
            render()
        case .selectTool(let agentID, let toolID):
            selectTool(id: toolID, agentID: agentID)
        case .addTool(let agentID):
            guard let agent = ownAgent(id: agentID) else { return }
            actionsSubject.send(.addTool(summary(of: agent)))
        case .addToolOfKind(let kind, let agentID):
            guard let agent = ownAgent(id: agentID) else { return }
            actionsSubject.send(.addToolOfKind(kind, summary(of: agent)))
        case .viewProfile(let agentID):
            // AGENT-PLATFORM (1.0.4): a pending own agent has no tools entry; its group knows its Matrix ID.
            guard let group = ownGroups().first(where: { $0.id == agentID }) else { return }
            actionsSubject.send(.viewProfile(userID: group.agent.matrixUserID))
        case .removeAgent(let agentID):
            confirmRemove(agentID: agentID)
        case .removeAsModerator(let agentID):
            confirmRemoveAsModerator(groupID: agentID)
        case .addAgent:
            guard state.canAddAgent else { return }
            actionsSubject.send(.addAgent)
        case .done:
            actionsSubject.send(.dismiss)
        }
    }
    
    /// Read the room's tools now, after the person's own add-agent invite or arm/disable.
    func reload() {
        Task { await store.reread(resource) }
    }
    
    // MARK: - Tools
    
    /// What opens is Rust's (`spiralToolTap`): `isMine` is the read's word, and only the person's own tool with an id
    /// reaches the form.
    private func selectTool(id: String, agentID: String) {
        guard let agent = store.value(resource)?.roomTools?.agents.first(where: { $0.agentID == agentID }),
              let tool = agent.tools.first(where: { $0.id == id }) else { return }
        switch spiralToolTap(tool: tool.rustValue, isMine: agent.isMine, availableToolKinds: availableToolKinds(agentID: agentID)) {
        case .editForm, .callTranslation:
            guard let detail = ActiveToolDetail(tool) else { return }
            actionsSubject.send(.editTool(detail, summary(of: agent)))
        case .unavailableDialog:
            // Editing would arm it again, which the server refuses: only off.
            offerTurnOff(of: tool, agentID: agentID, id: .unavailable,
                         title: UntranslatedL10n.screenAgentCapabilitiesUnavailable,
                         message: UntranslatedL10n.screenAgentToolsListUnavailableMessage)
        case .needsUpdateDialog:
            // Turning it off removes the whole tool, knowingly.
            offerTurnOff(of: tool, agentID: agentID, id: .needsUpdate,
                         title: UntranslatedL10n.screenAgentToolsListNeedsUpdateTitle,
                         message: UntranslatedL10n.screenAgentToolsListNeedsUpdateMessage)
        case .notEditableHereDialog:
            // The form can't say how it is set up, and no update helps: only off.
            offerTurnOff(of: tool, agentID: agentID, id: .notEditableHere,
                         title: UntranslatedL10n.screenAgentToolsListNotEditableTitle,
                         message: UntranslatedL10n.screenAgentToolsListNotEditableMessage)
        case .detail:
            actionsSubject.send(.viewTool(ToolDetail(tool: tool,
                                                     agent: agent,
                                                     agentAvatarURL: avatarURL(for: agent),
                                                     ownerName: ownerName(of: agent))))
        }
    }
    
    private func offerTurnOff(of tool: RoomToolView, agentID: String, id: AgentSheetScreenAlertType, title: String, message: String) {
        guard let toolID = tool.toolID else { return }
        state.bindings.alertInfo = AlertInfo(id: id,
                                             title: title,
                                             message: message,
                                             primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                             secondaryButton: .init(title: UntranslatedL10n.screenArmToolTurnOff, role: .destructive) { [weak self] in
                                                 Task { await self?.turnOff(toolID: toolID, agentID: agentID) }
                                             })
    }
    
    private func turnOff(toolID: String, agentID: String) async {
        switch await agentPlatformService.disableTool(agentID: agentID, roomID: roomID, toolID: toolID) {
        case .success:
            MXLog.info("Turned off tool \(toolID)")
            await store.reread(resource)
        case .failure(let error):
            MXLog.error("Failed to turn off tool \(toolID): \(error)")
            state.bindings.alertInfo = AlertInfo(id: .turnOffFailed, title: L10n.commonError, message: error.message)
            // A tool already gone refuses its turn-off: the room read again drops its row.
            await store.reread(resource)
        }
    }
    
    // MARK: - Removing an agent
    
    private func confirmRemove(agentID: String) {
        guard state.removingAgentID == nil, let group = ownGroups().first(where: { $0.id == agentID }), group.canRemoveFromChat else { return }
        // AGENT-PLATFORM (1.0.4): a pending own agent is asked about as its invite: it has no tools to stop.
        if group.isPending {
            let name = group.agent.displayName
            state.bindings.alertInfo = AlertInfo(id: .confirmRemove,
                                                 title: UntranslatedL10n.screenNativeCallAssistantsRemoveFromChatTitle(name),
                                                 message: UntranslatedL10n.screenRoomAgentsCancelInviteMessage(name),
                                                 primaryButton: .init(title: UntranslatedL10n.screenNativeCallAssistantsRemove, role: .destructive) { [weak self] in
                                                     Task { await self?.remove(agentID: agentID) }
                                                 },
                                                 secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
            return
        }
        state.bindings.alertInfo = AlertInfo(id: .confirmRemove,
                                             title: UntranslatedL10n.screenAgentInRoomRemoveAlertTitle,
                                             message: UntranslatedL10n.screenAgentInRoomRemoveAlertMessage,
                                             primaryButton: .init(title: L10n.actionRemove, role: .destructive) { [weak self] in
                                                 Task { await self?.remove(agentID: agentID) }
                                             },
                                             secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
    }
    
    private func remove(agentID: String) async {
        state.removingAgentID = agentID
        defer { state.removingAgentID = nil }
        
        // A pending agent leaving declines its invite: the platform acts only as the agent (ADR-0082).
        switch await agentPlatformService.leaveRoom(agentID: agentID, roomID: roomID) {
        case .success:
            await roomProxy.updateMembers() // AGENT-PLATFORM (1.0.4): a declined invite leaves the members.
            await store.reread(resource)
        case .failure(let error):
            MXLog.error("Failed to remove agent \(agentID) from room \(roomID): \(error)")
            state.bindings.alertInfo = AlertInfo(id: .removeFailed, title: UntranslatedL10n.screenAgentInRoomRemoveFailure)
        }
    }
    
    // MARK: - Removing someone else's agent
    
    /// AGENT-PLATFORM (1.0.4): with People no longer listing this server's agents, a moderator removes someone else's
    /// here: a kick from their own client, which also takes back an invite not yet accepted.
    private func confirmRemoveAsModerator(groupID: String) {
        guard state.removingAgentID == nil, let group = othersGroups().first(where: { $0.id == groupID }), group.canRemoveAsModerator else { return }
        let name = group.agent.displayName
        // A pending agent never joined: it has no tools to stop.
        let message = group.isPending ? UntranslatedL10n.screenRoomAgentsCancelInviteMessage(name) : UntranslatedL10n.screenRoomAgentsRemoveFromChatMessage(name)
        state.bindings.alertInfo = AlertInfo(id: .confirmRemoveAsModerator,
                                             title: UntranslatedL10n.screenNativeCallAssistantsRemoveFromChatTitle(name),
                                             message: message,
                                             primaryButton: .init(title: UntranslatedL10n.screenNativeCallAssistantsRemove, role: .destructive) { [weak self] in
                                                 Task { await self?.removeAsModerator(groupID: groupID, matrixUserID: group.agent.matrixUserID) }
                                             },
                                             secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
    }
    
    private func removeAsModerator(groupID: String, matrixUserID: String) async {
        state.removingAgentID = groupID
        defer { state.removingAgentID = nil }
        
        switch await roomProxy.removeFromRoom(matrixUserID) {
        case .success:
            await roomProxy.updateMembers()
            await store.reread(resource)
        case .failure(let error):
            MXLog.error("Failed to remove someone else's agent from room \(roomID): \(error)")
            state.bindings.alertInfo = AlertInfo(id: .removeFailed, title: UntranslatedL10n.screenAgentInRoomRemoveFailure)
        }
    }
    
    // MARK: - Rendering
    
    private func render() {
        let listState: AgentSheetListState
        switch store.readState(resource, \.roomTools) {
        case .loading:
            listState = .loading
        case .failed:
            listState = .failed
        case .loaded(let roomTools):
            showCatalogs(of: roomTools.agents.filter(\.isMine))
            listState = .loaded(mine: ownGroups(roomTools), others: othersGroups(roomTools))
        }
        if state.listState != listState {
            state.listState = listState
        }
        if state.syncStatus != store.syncStatus {
            state.syncStatus = store.syncStatus
        }
        let canAddAgent = roomProxy.infoPublisher.value.powerLevels?.canOwnUserInvite() ?? false
        if state.canAddAgent != canAddAgent {
            state.canAddAgent = canAddAgent
        }
    }
    
    private func showCatalogs(of agents: [RoomToolAgentEntry]) {
        let agentIDs = Set(agents.map(\.agentID))
        for agentID in shownCatalogAgentIDs.subtracting(agentIDs) {
            store.stopShowing(catalogResource(agentID), by: self)
        }
        for agentID in agentIDs.subtracting(shownCatalogAgentIDs) {
            store.show(catalogResource(agentID), by: self)
        }
        shownCatalogAgentIDs = agentIDs
    }
    
    private func ownGroup(_ agent: RoomToolAgentEntry) -> AgentSheetGroup {
        let availableToolKinds = availableToolKinds(agentID: agent.agentID)
        let tools = agent.tools.map { tool -> AgentSheetTool in
            let row = spiralOwnToolRow(tool: tool.rustValue, availableToolKinds: availableToolKinds)
            return AgentSheetTool(id: tool.id,
                                  title: row.title.title,
                                  subtitle: AgentToolTrigger.line(row.subtitle),
                                  icon: ToolDisplayName.icon(forKind: tool.toolKind),
                                  isUnavailable: row.subtitle == .unavailable)
        }
        return AgentSheetGroup(agent: summary(of: agent),
                               tools: tools,
                               quickAdd: tools.isEmpty ? quickAdd(agentID: agent.agentID) : .none,
                               canRemoveFromChat: canRemoveFromChat(agent))
    }
    
    // MARK: - Pending and others' agents (1.0.4)
    
    /// AGENT-PLATFORM (1.0.4): the person's own agents: the joined ones the platform lists, then those still invited.
    private func ownGroups(_ roomTools: RoomToolsView? = nil) -> [AgentSheetGroup] {
        guard let roomTools = roomTools ?? store.value(resource)?.roomTools else { return [] }
        let pending = pendingAgents(listedBy: roomTools).compactMap { member -> AgentSheetGroup? in
            guard case .own(let card) = ownership(of: member.userID) else { return nil }
            return pendingOwnGroup(member, card: card)
        }
        return roomTools.agents.filter(\.isMine).map(ownGroup) + pending
    }
    
    /// AGENT-PLATFORM (1.0.4): every other participant's agent, one without tools too, and this server's agents still
    /// invited by someone else: «People» no longer lists them, so this is where a person sees, and a moderator removes,
    /// who is in the chat. A joined agent is someone else's by the platform's read, made again as the sheet opens; a
    /// pending one once the spaces say so, read once more first.
    private func othersGroups(_ roomTools: RoomToolsView? = nil) -> [AgentSheetGroup] {
        guard let roomTools = roomTools ?? store.value(resource)?.roomTools else { return [] }
        let joined = roomTools.agents.filter { !$0.isMine }.map(otherGroup)
        let pending = pendingAgents(listedBy: roomTools)
            .filter { ownership(of: $0.userID) == .someoneElses }
            .map(pendingOthersGroup)
        return joined + pending
    }
    
    private func otherGroup(_ agent: RoomToolAgentEntry) -> AgentSheetGroup {
        AgentSheetGroup(agent: summary(of: agent),
                        ownerLine: ownerName(of: agent).map(UntranslatedL10n.screenChatToolsOtherAgentOwner),
                        tools: agent.tools.map(otherTool),
                        canRemoveAsModerator: canRemoveAsModerator(agent.matrixUserID))
    }
    
    private func pendingOthersGroup(_ member: RoomMemberProxyProtocol) -> AgentSheetGroup {
        AgentSheetGroup(agent: AgentSummary(agentID: member.userID,
                                            matrixUserID: member.userID,
                                            displayName: member.displayName ?? AgentSummary.displayName(fromMatrixUserID: member.userID),
                                            isMine: false,
                                            avatarURL: member.avatarURL),
                        ownerLine: L10n.screenRoomMemberListPendingStatus,
                        tools: [],
                        canRemoveAsModerator: canRemoveAsModerator(member.userID),
                        isPending: true)
    }
    
    /// The person's own agent, invited and not joined: its own «Remove from chat» cancels the invite, never the moderator's.
    private func pendingOwnGroup(_ member: RoomMemberProxyProtocol, card: AgentSpaceAgentCard) -> AgentSheetGroup {
        AgentSheetGroup(agent: AgentSummary(agentID: card.agentID,
                                            matrixUserID: member.userID,
                                            displayName: card.displayName,
                                            isMine: true,
                                            avatarURL: card.avatarMXC.flatMap(URL.init(string:))),
                        ownerLine: L10n.screenRoomMemberListPendingStatus,
                        tools: [],
                        canRemoveFromChat: AgentRoomLabel.ownerDMRoomID(agentMatrixUserID: member.userID, clientProxy: clientProxy) != roomID,
                        isPending: true)
    }
    
    private func pendingAgents(listedBy roomTools: RoomToolsView) -> [RoomMemberProxyProtocol] {
        SpiralRoomPeople.pendingAgents(in: roomProxy.membersPublisher.value,
                                       listed: Set(roomTools.agents.map(\.matrixUserID)),
                                       ownUserID: roomProxy.ownUserID)
    }
    
    /// Someone else's agent may be removed by whoever may kick here and stands above it, as the members screen's sheet
    /// has it. Never the other side of a DM: that removes the chat's only counterpart. Unknown power levels offer nothing.
    private func canRemoveAsModerator(_ matrixUserID: String) -> Bool {
        let roomInfo = roomProxy.infoPublisher.value
        guard roomInfo.powerLevels?.canOwnUserKick() == true, !(roomInfo.isDM && roomInfo.dmUserID == matrixUserID) else { return false }
        let members = roomProxy.membersPublisher.value
        guard let own = members.first(where: { $0.userID == roomProxy.ownUserID }),
              let agent = members.first(where: { $0.userID == matrixUserID }) else { return false }
        return agent.powerLevel < own.powerLevel
    }
    
    /// Whose a pending agent is, by the spaces. The first «someone else's» is read once more: a cache from before the
    /// person made the agent would otherwise hand their own agent to the moderator's path (`AssistantInvite`).
    private func ownership(of matrixUserID: String) -> AgentOwnership {
        let ownership = store.ownership(matrixUserID: matrixUserID)
        guard ownership == .someoneElses, !recheckedOwnership.contains(matrixUserID) else { return ownership }
        if recheckingOwnership.insert(matrixUserID).inserted {
            Task { [weak self, store] in
                await store.reread(.spaces)
                guard let self else { return }
                recheckingOwnership.remove(matrixUserID)
                recheckedOwnership.insert(matrixUserID)
                render()
            }
        }
        return .unknown(isReading: true)
    }
    
    private func showSpacesIfAnAgentIsPending(_ members: [RoomMemberProxyProtocol]) {
        guard !showsSpaces, !SpiralRoomPeople.pendingAgents(in: members, ownUserID: roomProxy.ownUserID).isEmpty else { return }
        showsSpaces = true
        store.show(.spaces, by: self)
    }
    
    /// A tool as the safe slice has it.
    private func otherTool(_ tool: RoomToolView) -> AgentSheetTool {
        let row = spiralOthersToolRow(tool: tool.rustValue)
        return AgentSheetTool(id: tool.id,
                              title: row.title.title,
                              subtitle: AgentToolTrigger.line(row.subtitle),
                              icon: ToolDisplayName.icon(forKind: tool.toolKind))
    }
    
    /// The catalogue's quick kinds lead (Rust's: translation, then a call's summary); the rest wait in "All tools".
    private func quickAdd(agentID: String) -> AgentSheetQuickAdd {
        switch store.readState(catalogResource(agentID), \.toolsCatalog) {
        case .loading:
            return store.isWaitingForTheAgentToJoin(catalogResource(agentID)) ? .joining : .loading
        case .failed:
            return .failed
        case .loaded(let catalog):
            let offer = catalog.offer
            return .kinds(offer.quick, hasMore: offer.hasMoreThanQuick)
        }
    }
    
    // MARK: - Reading the room's read
    
    private func catalogResource(_ agentID: String) -> AgentsResource {
        .toolsCatalog(agentID: agentID, roomID: roomID)
    }
    
    /// The kinds the agent's catalogue says fire here; `nil` while it isn't read, which never makes a row unavailable.
    private func availableToolKinds(agentID: String) -> [String]? {
        store.value(catalogResource(agentID))?.toolsCatalog?.availableToolKinds
    }
    
    private func ownAgent(id: String) -> RoomToolAgentEntry? {
        store.value(resource)?.roomTools?.agents.first { $0.agentID == id && $0.isMine }
    }
    
    private func summary(of agent: RoomToolAgentEntry) -> AgentSummary {
        AgentSummary(entry: agent, avatarURL: avatarURL(for: agent))
    }
    
    private func canRemoveFromChat(_ agent: RoomToolAgentEntry) -> Bool {
        AgentRoomLabel.ownerDMRoomID(agentMatrixUserID: agent.matrixUserID, clientProxy: clientProxy) != roomID
    }
    
    private func avatarURL(for agent: RoomToolAgentEntry) -> URL? {
        if let card = store.card(agentID: agent.agentID) {
            return card.avatarMXC.flatMap(URL.init(string:))
        }
        return roomProxy.membersPublisher.value.first { $0.userID == agent.matrixUserID }?.avatarURL
    }
    
    private func ownerName(of agent: RoomToolAgentEntry) -> String? {
        guard let ownerUserID = agent.ownerUserID else { return nil }
        return roomProxy.membersPublisher.value.first { $0.userID == ownerUserID }?.displayName
            ?? AgentSummary.displayName(fromMatrixUserID: ownerUserID)
    }
}
