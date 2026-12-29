//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias RoomMemberDetailsScreenViewModelType = StateStoreViewModel<RoomMemberDetailsScreenViewState, RoomMemberDetailsScreenViewAction>

class RoomMemberDetailsScreenViewModel: RoomMemberDetailsScreenViewModelType, RoomMemberDetailsScreenViewModelProtocol {
    private let roomProxy: JoinedRoomProxyProtocol
    private let userSession: UserSessionProtocol
    private let analytics: AnalyticsServiceProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    
    private var actionsSubject: PassthroughSubject<RoomMemberDetailsScreenViewModelAction, Never> = .init()
    
    private var roomMemberProxy: RoomMemberProxyProtocol?
    // AGENT-PLATFORM (Brief 0072, ADR-0083)
    private var presenceObservation: PresenceObservation?
    private var agentCardObservation: AgentCardObservation? // AGENT-PLATFORM (Brief 0083, question 359)
    // AGENT-PLATFORM (operator 2026-11-30, «Так, і в профілі»): Message on an agent, on its way.
    private(set) var agentDMOpening: Task<Void, Never>?
    /// How long Message waits to learn whose an agent is, and how long it may take in all; tests shorten them.
    var agentOwnershipWait = OwnAgentDM.ownershipWait
    var agentDMDeadline = OwnAgentDM.messageDeadline
    static let agentDMLoadingIndicatorID = "openAgentDirectChatLoadingIndicator"
    // AGENT-PLATFORM (Brief 0078, ADR-0019 P5)
    private let assistantMemoryEraser: AssistantMemoryEraser?
    // AGENT-PLATFORM (decision 87)
    private let agentBlocks: AgentBlocks?
    /// Only the latest read's answer counts, and `.reading` lasts while any read is out.
    private var agentBlocksReadGeneration = 0
    private var agentBlocksReadsInFlight = 0
    private var latestAgentBlocksOutcome = AgentBlocksRead.notRead
    
    var actions: AnyPublisher<RoomMemberDetailsScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(userID: String,
         roomProxy: JoinedRoomProxyProtocol,
         userSession: UserSessionProtocol,
         analytics: AnalyticsServiceProtocol,
         userIndicatorController: UserIndicatorControllerProtocol) {
        self.roomProxy = roomProxy
        self.userSession = userSession
        self.userIndicatorController = userIndicatorController
        self.analytics = analytics
        assistantMemoryEraser = userSession.agentPlatformService.map { // AGENT-PLATFORM (Brief 0078)
            AssistantMemoryEraser(agentPlatformService: $0, userIndicatorController: userIndicatorController)
        }
        agentBlocks = userSession.agentPlatformService.map { // AGENT-PLATFORM (decision 87)
            AgentBlocks(agentPlatformService: $0, userIndicatorController: userIndicatorController)
        }
        
        var initialViewState = RoomMemberDetailsScreenViewState(userID: userID, bindings: .init())
        initialViewState.canEraseAssistantMemory = assistantMemoryEraser != nil // AGENT-PLATFORM (Brief 0078)
        initialViewState.isOwnMemberDetails = userID == roomProxy.ownUserID // AGENT-PLATFORM (Brief 0083, question 359)
        initialViewState.hasAgentPlatform = userSession.agentsStore != nil // AGENT-PLATFORM (1.0.4)
        
        super.init(initialViewState: userSession.userHooks.roomMemberDetailsScreenHook.update(initialViewState),
                   mediaProvider: userSession.mediaProvider)
        
        // AGENT-PLATFORM (Brief 0083, question 359): first, so that the page has its shape before it's pushed.
        agentCardObservation = AgentCardObservation(userID: userID, store: userSession.agentsStore) { [weak self] ownership in
            self?.state.agentOwnership = ownership
            self?.loadAgentBlocksIfOffered()
        }

        showMemberLoadingIndicator()
        
        Task {
            await loadMember()
            hideMemberLoadingIndicator()
        }
        
        roomProxy.identityStatusChangesPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] changes in
                if changes.map(\.userId).contains(userID) {
                    Task { await self?.loadMember() }
                }
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (Brief 0072, ADR-0083)
        presenceObservation = PresenceObservation(userID: userID,
                                                  ownUserID: userSession.clientProxy.userID,
                                                  service: userSession.presenceObserverService,
                                                  agentsStore: userSession.agentsStore) { [weak self] presence in
            self?.state.presence = presence
        }
    }
    
    // MARK: - Public
    
    func stop() {
        state.bindings.mediaPreviewItem?.dismissImmediately()
        state.bindings.mediaPreviewItem = nil
        
        hideMemberLoadingIndicator()
        // AGENT-PLATFORM (Brief 0072, ADR-0083)
        presenceObservation?.cancel()
        agentCardObservation?.cancel() // AGENT-PLATFORM (Brief 0083, question 359)
        agentDMOpening?.cancel() // AGENT-PLATFORM (operator 2026-11-30)
        userIndicatorController.retractIndicatorWithId(Self.agentDMLoadingIndicatorID)
    }
    
    override func process(viewAction: RoomMemberDetailsScreenViewAction) {
        switch viewAction {
        case .showUnignoreAlert:
            state.bindings.ignoreUserAlert = .init(action: .unignore, mentionsAgents: agentBlocks != nil) // AGENT-PLATFORM (decision 98)
        case .showIgnoreAlert:
            state.bindings.ignoreUserAlert = .init(action: .ignore, mentionsAgents: agentBlocks != nil) // AGENT-PLATFORM (decision 98)
        case .ignoreConfirmed:
            Task { await ignoreUser() }
        case .unignoreConfirmed:
            Task { await unignoreUser() }
        case .displayAvatar(let url):
            Task { await displayFullScreenAvatar(url) }
        case .openDirectChat:
            openDirectChat()
        case .createDirectChat:
            Task { await createDirectChat() }
        case .startCall(let roomID, let isVoiceCall):
            Task { await startCall(roomID: roomID, isVoiceCall: isVoiceCall) }
        case .verifyUser:
            actionsSubject.send(.verifyUser(userID: state.userID))
        case .withdrawVerification:
            Task { await userSession.clientProxy.withdrawUserIdentityVerification(state.userID) }
        case .eraseAssistantMemory: // AGENT-PLATFORM (Brief 0078)
            confirmEraseAssistantMemory()
        case .unblockAgent(let agentID): // AGENT-PLATFORM (decision 87)
            confirmUnblock(agentID: agentID)
        case .appeared: // AGENT-PLATFORM (decision 87)
            agentCardObservation?.readAgainIfUnknown()
            readAgentBlocksIfOffered()
        case .openAgentRow(let row): // AGENT-PLATFORM (Brief 0083, question 359)
            guard let card = state.agentProfile?.ownCard else { return }
            actionsSubject.send(.openAgentRow(row, card: card))
        }
    }
    
    // MARK: - Assistant memory (AGENT-PLATFORM, Brief 0078, ADR-0019 P5)
    
    private func confirmEraseAssistantMemory() {
        guard let assistantMemoryEraser, !state.isErasingAssistantMemory else { return }
        let contactName = state.memberDetails?.name ?? state.userID
        state.bindings.alertInfo = assistantMemoryEraser.confirmation(id: .eraseAssistantMemory, contactName: contactName) { [weak self] in
            Task { await self?.eraseAssistantMemory(contactName: contactName) }
        }
    }
    
    private func eraseAssistantMemory(contactName: String) async {
        guard let assistantMemoryEraser else { return }
        state.isErasingAssistantMemory = true
        defer { state.isErasingAssistantMemory = false }
        await assistantMemoryEraser.erase(contactMXID: state.userID, contactName: contactName)
    }
    
    // MARK: - Agent blocks (AGENT-PLATFORM, decision 87)
    
    /// On the profile's load and once the person's own agents are known, until
    /// a read succeeds: after a failed one the next trigger reads again.
    private func loadAgentBlocksIfOffered() {
        guard state.agentBlocksRead != .read else { return }
        readAgentBlocksIfOffered()
    }
    
    /// A trigger's read, also on reappearing, under the erase's rule; none while a read is out.
    private func readAgentBlocksIfOffered() {
        guard let agentBlocks, state.showEraseAssistantMemorySection, state.agentBlocksRead != .reading else { return }
        state.agentBlocksRead = .reading
        Task { await readAgentBlocks(with: agentBlocks) }
    }
    
    /// Only the latest read's answer counts: one that went out before an Unblock's
    /// 204 can land after the read that followed it. A failed read keeps what is
    /// shown: a blip never passes for "not blocked".
    private func readAgentBlocks(with agentBlocks: AgentBlocks) async {
        agentBlocksReadGeneration += 1
        let generation = agentBlocksReadGeneration
        agentBlocksReadsInFlight += 1
        state.agentBlocksRead = .reading
        let blocks = await agentBlocks.blocks(ofContact: state.userID)
        agentBlocksReadsInFlight -= 1
        if generation == agentBlocksReadGeneration {
            if let blocks {
                state.agentBlocks = blocks
            }
            latestAgentBlocksOutcome = blocks == nil ? .failed : .read
        }
        if agentBlocksReadsInFlight == 0 {
            state.agentBlocksRead = latestAgentBlocksOutcome
        }
    }
    
    private func confirmUnblock(agentID: String) {
        guard let agentBlocks, state.unblockingAgentID == nil,
              let block = state.agentBlocks.first(where: { $0.agentID == agentID }) else { return }
        let contactName = state.memberDetails?.name ?? state.userID
        state.bindings.alertInfo = agentBlocks.confirmation(id: .unblockAgent, block: block, contactName: contactName) { [weak self] in
            Task { await self?.unblock(block) }
        }
    }
    
    private func unblock(_ block: AgentContactBlock) async {
        guard let agentBlocks else { return }
        state.unblockingAgentID = block.agentID
        defer { state.unblockingAgentID = nil }
        guard await agentBlocks.unblock(block, contactMXID: state.userID) else { return }
        state.agentBlocks.removeAll { $0.agentID == block.agentID }
        // Even with a read out: this one starts after the 204, so its answer wins.
        await readAgentBlocks(with: agentBlocks)
    }
    
    // MARK: - Private
    
    private func loadMember() async {
        switch await roomProxy.getMember(userID: state.userID) {
        case .success(let member):
            roomMemberProxy = member
            state.memberDetails = RoomMemberDetails(withProxy: member)
            state.permalink = member.permalink // AGENT-PLATFORM (Brief 0060): the spiral.md link, not upstream's `PermalinkBuilder`.
            state.isOwnMemberDetails = member.userID == roomProxy.ownUserID
            loadAgentBlocksIfOffered() // AGENT-PLATFORM (decision 87)
            switch userSession.clientProxy.directRoomForUserID(member.userID) {
            case .success(let roomID):
                state.dmRoomID = roomID
            case .failure:
                break
            }
        case .failure(let error):
            MXLog.warning("Failed to find member: \(error)")
            // As we didn't find a member with the specified user ID in this room we instead
            // fall back to showing a generic user profile screen as the source is likely
            // a message containing a permalink to someone who's not in this room.
            actionsSubject.send(.openUserProfile)
        }
        
        if case let .success(.some(identity)) = await userSession.clientProxy.userIdentity(for: state.userID, fallBackToServer: true) {
            state.verificationState = identity.verificationState
        } else {
            MXLog.error("Failed to find the member's identity.")
        }
    }
    
    private func ignoreUser() async {
        guard let roomMemberProxy else {
            fatalError()
        }
        // AGENT-PLATFORM (1.0.4, AD63): asked again on confirm; the answer may have changed while the alert was up.
        guard state.offersBlock(isBlocked: false) else {
            MXLog.error("Ignoring a block of an agent whose owner isn't known")
            return
        }
        
        state.isProcessingIgnoreRequest = true
        let result = await userSession.clientProxy.ignoreUser(roomMemberProxy.userID)
        state.isProcessingIgnoreRequest = false
        switch result {
        case .success:
            var details = state.memberDetails
            details?.isIgnored = true
            state.memberDetails = details
            
            Task { await updateMembers() }
        case .failure:
            state.bindings.alertInfo = .init(id: .unknown)
        }
    }
    
    private func unignoreUser() async {
        guard let roomMemberProxy else {
            fatalError()
        }
        
        state.isProcessingIgnoreRequest = true
        let result = await userSession.clientProxy.unignoreUser(roomMemberProxy.userID)
        state.isProcessingIgnoreRequest = false
        switch result {
        case .success:
            var details = state.memberDetails
            details?.isIgnored = false
            state.memberDetails = details
            
            Task { await updateMembers() }
        case .failure:
            state.bindings.alertInfo = .init(id: .unknown)
        }
    }
    
    private func updateMembers() async {
        // Manually update the room's members to recompute with the new ignored state.
        await roomProxy.updateMembers()
    }
    
    private func displayFullScreenAvatar(_ url: URL) async {
        guard let roomMemberProxy else {
            fatalError()
        }
        
        let loadingIndicatorIdentifier = "roomMemberAvatarLoadingIndicator"
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorIdentifier, type: .modal, title: L10n.commonLoading, persistent: true))
        defer { userIndicatorController.retractIndicatorWithId(loadingIndicatorIdentifier) }
        
        state.bindings.mediaPreviewItem = await MediaPreviewItem.load(from: url, title: roomMemberProxy.displayName, using: userSession.mediaProvider)
    }
    
    private func openDirectChat() {
        guard let roomMemberProxy else { fatalError() }
        
        // AGENT-PLATFORM (operator 2026-11-30, «Так, і в профілі»): an agent's DM, the person's own one as its page opens it.
        if SpiralAppPostSession.isAgent(roomMemberProxy.userID), let store = userSession.agentsStore, let service = userSession.agentPlatformService,
           state.agentOwnership != .someoneElses {
            guard agentDMOpening == nil else {
                MXLog.info("Message on \(roomMemberProxy.userID) is already on its way")
                return
            }
            agentDMOpening = Task { [weak self] in
                await self?.openAgentDM(userID: roomMemberProxy.userID, store: store, service: service)
                self?.agentDMOpening = nil
            }
            return
        }
        
        openDirectChatOnTheDevice(with: roomMemberProxy)
    }
    
    private func openDirectChatOnTheDevice(with roomMemberProxy: RoomMemberProxyProtocol) {
        let loadingIndicatorIdentifier = "openDirectChatLoadingIndicator"
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorIdentifier,
                                                              type: .modal(progress: .indeterminate, interactiveDismissDisabled: true, allowsInteraction: false),
                                                              title: L10n.commonLoading,
                                                              persistent: true),
                                                delay: .milliseconds(200))
        defer { userIndicatorController.retractIndicatorWithId(loadingIndicatorIdentifier) }
        
        switch userSession.clientProxy.directRoomOrPendingInviteForUserID(roomMemberProxy.userID) {
        case .success(let roomID):
            if let roomID {
                actionsSubject.send(.openDirectChat(roomID: roomID))
            } else if roomProxy.details.historySharingState != RoomHistorySharingState.hidden {
                Task {
                    let identity = await self.userSession.clientProxy.userIdentity(for: roomMemberProxy.userID, fallBackToServer: false)
                    let user: UserProfile = .init(userID: roomMemberProxy.userID, displayName: roomMemberProxy.displayName, avatarURL: roomMemberProxy.avatarURL)
                    let isUnknown = if case .success(let identity) = identity {
                        identity == nil
                    } else {
                        true
                    }
                    self.state.bindings.inviteConfirmationUser = .init(user: user, isUnknown: isUnknown)
                }
            } else {
                state.bindings.inviteConfirmationUser = .init(user: .init(userID: roomMemberProxy.userID, displayName: roomMemberProxy.displayName, avatarURL: roomMemberProxy.avatarURL), isUnknown: false)
            }
        case .failure:
            state.bindings.alertInfo = .init(id: .failedOpeningDirectChat)
        }
    }
    
    /// AGENT-PLATFORM (operator 2026-11-30, «Так, і в профілі»): an agent whose ownership is on its way waits for it, as
    /// the Agents tab's Message does, so the person's own agent never gets the stock path's new DM. Their own agent's DM
    /// opens as its page opens it; someone else's agent takes the stock path; one still unknown opens only a DM on the
    /// device. All of it within `agentDMDeadline`, past which the person is told the chat couldn't open.
    private func openAgentDM(userID: String, store: AgentsStore, service: AgentPlatformServiceProtocol) async {
        OwnAgentDM.showLoading(id: Self.agentDMLoadingIndicatorID, on: userIndicatorController)
        defer { userIndicatorController.retractIndicatorWithId(Self.agentDMLoadingIndicatorID) }
        
        let choice = await OwnAgentDM.choose(for: userID, store: store, service: service,
                                             clientProxy: userSession.clientProxy, userIndicatorController: userIndicatorController,
                                             ownershipWait: agentOwnershipWait, deadline: agentDMDeadline)
        guard !Task.isCancelled, let roomMemberProxy else { return }
        switch choice {
        case .own(.open(let roomID)):
            actionsSubject.send(.openDirectChat(roomID: roomID))
        case .own(.nothing):
            break
        case .someoneElses:
            openDirectChatOnTheDevice(with: roomMemberProxy)
        case .unknown:
            if case .success(let roomID?) = userSession.clientProxy.directRoomOrPendingInviteForUserID(userID) {
                actionsSubject.send(.openDirectChat(roomID: roomID))
            } else {
                MXLog.error("No DM with the agent \(userID), which may be the person's own")
                state.bindings.alertInfo = .init(id: .failedOpeningDirectChat)
            }
        case .own(.lookupFailed), nil:
            state.bindings.alertInfo = .init(id: .failedOpeningDirectChat)
        }
    }
    
    private func createDirectChat() async {
        guard let roomMemberProxy else { fatalError() }
        
        let loadingIndicatorIdentifier = "createDirectChatLoadingIndicator"
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorIdentifier,
                                                              type: .modal(progress: .indeterminate, interactiveDismissDisabled: true, allowsInteraction: false),
                                                              title: L10n.commonLoading,
                                                              persistent: true),
                                                delay: .milliseconds(200))
        defer { userIndicatorController.retractIndicatorWithId(loadingIndicatorIdentifier) }
        
        let parameters = userSession.userHooks.roomMemberDetailsScreenHook.update(.directRoom(userID: roomMemberProxy.userID))
        switch await userSession.clientProxy.createRoom(parameters) {
        case .success(let roomID):
            analytics.trackCreatedRoom(isDM: true, joinRule: .Invite)
            actionsSubject.send(.openDirectChat(roomID: roomID))
        case .failure:
            state.bindings.alertInfo = .init(id: .failedOpeningDirectChat)
        }
    }
    
    private func startCall(roomID: String, isVoiceCall: Bool) async {
        guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) else {
            showErrorIndicator()
            return
        }
        // AGENT-PLATFORM (1.0.4, lane BA): the flow waits for the members under its loader
        // (`UserSessionFlowCoordinator.presentCallScreenOnceMembersLoad`), the one wait on this path.
        actionsSubject.send(.startCall(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
    }
    
    // MARK: User Indicators
    
    private var loadingIndicatorIdentifier: String {
        "\(Self.self)-Loading"
    }
    
    private var statusIndicatorIdentifier: String {
        "\(Self.self)-Status"
    }
    
    private func showMemberLoadingIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorIdentifier,
                                                              type: .modal(progress: .indeterminate, interactiveDismissDisabled: false, allowsInteraction: true),
                                                              title: L10n.commonLoading,
                                                              persistent: true),
                                                delay: .milliseconds(100))
    }
    
    private func hideMemberLoadingIndicator() {
        userIndicatorController.retractIndicatorWithId(loadingIndicatorIdentifier)
    }
    
    private func showErrorIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: statusIndicatorIdentifier,
                                                              type: .toast,
                                                              title: L10n.errorUnknown,
                                                              icon: \.close))
    }
}
