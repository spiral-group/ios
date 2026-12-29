//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias RoomDetailsScreenViewModelType = StateStoreViewModelV2<RoomDetailsScreenViewState, RoomDetailsScreenViewAction>

class RoomDetailsScreenViewModel: RoomDetailsScreenViewModelType, RoomDetailsScreenViewModelProtocol {
    private let roomProxy: JoinedRoomProxyProtocol
    private let userSession: UserSessionProtocol
    private let analyticsService: AnalyticsServiceProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    private let notificationSettingsProxy: NotificationSettingsProxyProtocol
    private let attributedStringBuilder: AttributedStringBuilderProtocol
    
    private var pinnedEventsTimelineItemProvider: TimelineItemProviderProtocol? {
        didSet {
            guard let pinnedEventsTimelineItemProvider else {
                return
            }
            
            state.pinnedEventsActionState = .loaded(numberOfItems: pinnedEventsTimelineItemProvider.itemProxies.filter(\.isEvent).count)
            
            pinnedEventsTimelineItemProvider.updatePublisher
                // When pinning or unpinning an item, the timeline might return empty for a short while, so we need to debounce it to prevent weird UI behaviours like the banner disappearing
                .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
                .sink { [weak self] updatedItems, _ in
                    self?.state.pinnedEventsActionState = .loaded(numberOfItems: updatedItems.filter(\.isEvent).count)
                }
                .store(in: &cancellables)
        }
    }
    
    private var actionsSubject: PassthroughSubject<RoomDetailsScreenViewModelAction, Never> = .init()
    // AGENT-PLATFORM (Brief 0072, ADR-0083)
    private var dmPresenceObservation: PresenceObservation?
    // AGENT-PLATFORM (Brief 0083, question 359)
    private var dmAgentCardObservation: AgentCardObservation?
    // AGENT-PLATFORM (walk F2): the newest known block state of a person — a
    // block's result or the ignored list — which a later members or room info
    // update, built from a member read before it, must not undo.
    private var knownIgnoreState: (userID: String, isIgnored: Bool)?
    /// AGENT-PLATFORM (1.0.4): the spaces are shown once an invited agent of this server is in the room, as the Agents
    /// screen does: they say whose it is, and the row counts only the pending agents the screen lists.
    private var showsSpaces = false
    /// AGENT-PLATFORM (1.0.4): set by `stop()`, after which a late members update shows nothing more.
    private var isStopped = false
    
    var actions: AnyPublisher<RoomDetailsScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(roomProxy: JoinedRoomProxyProtocol,
         userSession: UserSessionProtocol,
         analyticsService: AnalyticsServiceProtocol,
         userIndicatorController: UserIndicatorControllerProtocol,
         notificationSettingsProxy: NotificationSettingsProxyProtocol,
         attributedStringBuilder: AttributedStringBuilderProtocol) {
        self.roomProxy = roomProxy
        self.userSession = userSession
        self.analyticsService = analyticsService
        self.userIndicatorController = userIndicatorController
        self.notificationSettingsProxy = notificationSettingsProxy
        self.attributedStringBuilder = attributedStringBuilder
        
        let topic = attributedStringBuilder.fromPlain(roomProxy.infoPublisher.value.topic)
        
        var viewState = RoomDetailsScreenViewState(details: roomProxy.details,
                                                   isEncrypted: roomProxy.infoPublisher.value.isEncrypted,
                                                   isDirect: roomProxy.infoPublisher.value.isDirect,
                                                   topic: topic,
                                                   topicSummary: topic?.unattributedStringByReplacingNewlinesWithSpaces(),
                                                   joinedMembersCount: roomProxy.infoPublisher.value.joinedMembersCount,
                                                   notificationSettingsState: .loading,
                                                   isNativeCallingEnabled: userSession.userSettings.app.nativeCallEnabled,
                                                   bindings: .init())
        // AGENT-PLATFORM (Brief 0083, question 359)
        viewState.dmUserID = roomProxy.infoPublisher.value.isDM ? roomProxy.infoPublisher.value.dmUserID : nil
        viewState.hasAgentPlatform = userSession.agentsStore != nil // AGENT-PLATFORM (1.0.4)
        viewState.joinedPeopleCount = SpiralRoomPeople.joinedCount(of: roomProxy.infoPublisher.value,
                                                                   members: roomProxy.membersPublisher.value) // AGENT-PLATFORM (1.0.4)
        super.init(initialViewState: userSession.userHooks.roomDetailsScreenHook.update(viewState),
                   mediaProvider: userSession.mediaProvider)
        
        Task {
            state.reportRoomEnabled = await userSession.clientProxy.isReportRoomSupported
        }
        
        // AGENT-PLATFORM (Element X 26.12.3 sync): no image packs row on Spiral's room page yet, so no `hasImagePacks`.
        
        userSession.clientProxy.homeserverReachabilityPublisher
            .filter { $0 == .reachable }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.setupPinnedEventsTimelineItemProviderIfNeeded()
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (Brief 0060): spiral.md smart link, built
        // synchronously from the room info we already hold (canonical
        // alias preferred, room ID as the unbreakable fallback).
        state.permalink = SpiralLink(roomID: roomProxy.id,
                                     canonicalAlias: roomProxy.infoPublisher.value.canonicalAlias)?.webURL
        
        updateRoomInfo(roomProxy.infoPublisher.value)
        observeDMAgent(state.dmUserID) // AGENT-PLATFORM (Brief 0083, question 359)
        
        // AGENT-PLATFORM (Brief 0083, decision 344): the same setting as the room's own threads button.
        userSession.userSettings.app.threadsEnabledPublisher
            .weakAssign(to: \.state.areThreadsEnabled, on: self)
            .store(in: &cancellables)
        
        setupRoomSubscription()
        Task { await fetchMembersIfNeeded() }
        
        setupNotificationSettingsSubscription()
        fetchNotificationSettings()
        
        // AGENT-PLATFORM (decision 192): the agents in this chat.
        if let store = userSession.agentsStore, !roomProxy.infoPublisher.value.isSpace {
            state.showsAgentsRow = true
            showRoomTools(in: store)
        }
    }
    
    // MARK: - Public
    
    func stop() {
        state.bindings.mediaPreviewItem?.dismissImmediately()
        state.bindings.mediaPreviewItem = nil
        // AGENT-PLATFORM (Brief 0072, ADR-0083): kept, cancelled — a late room
        // info update must not start it again.
        dmPresenceObservation?.cancel()
        dmAgentCardObservation?.cancel() // AGENT-PLATFORM (Brief 0083, question 359)
        userSession.agentsStore?.stopShowing(roomToolsResource, by: self) // AGENT-PLATFORM (Brief 0083, question 359)
        isStopped = true // AGENT-PLATFORM (1.0.4)
        if showsSpaces { // AGENT-PLATFORM (1.0.4)
            userSession.agentsStore?.stopShowing(.spaces, by: self)
        }
    }
    
    override func process(viewAction: RoomDetailsScreenViewAction) {
        switch viewAction {
        case .processTapPeople:
            actionsSubject.send(.requestMemberDetailsPresentation)
        case .processTapAgents: // AGENT-PLATFORM (decision 192)
            actionsSubject.send(.requestAgentsPresentation)
        case .processTapInvite:
            if let dmRecipient = state.dmRecipientInfo {
                actionsSubject.send(.requestInviteToNewRoomPresentation(selectedInvitee: .init(member: dmRecipient.member)))
            } else {
                actionsSubject.send(.requestInvitePeoplePresentation)
            }
        case .processTapLeave:
            processTapToLeave()
        case .confirmLeave:
            Task { await leaveRoom() }
        case .processTapIgnore:
            state.bindings.ignoreUserRoomAlertItem = .init(action: .ignore, mentionsAgents: userSession.agentPlatformService != nil) // AGENT-PLATFORM (decision 98)
        case .processTapUnignore:
            state.bindings.ignoreUserRoomAlertItem = .init(action: .unignore, mentionsAgents: userSession.agentPlatformService != nil) // AGENT-PLATFORM (decision 98)
        case .processTapEdit, .processTapAddTopic:
            actionsSubject.send(.requestEditDetailsPresentation)
        case .ignoreConfirmed:
            Task { await ignore() }
        case .unignoreConfirmed:
            Task { await unignore() }
        case .processTapNotifications:
            if state.notificationSettingsState.isError {
                fetchNotificationSettings()
            } else {
                actionsSubject.send(.requestNotificationSettingsPresentation)
            }
        case .processToggleMuteNotifications:
            Task { await toggleMuteNotifications() }
        case .displayAvatar(let url):
            displayFullScreenAvatar(url)
        case .processTapPolls:
            actionsSubject.send(.requestPollsHistoryPresentation)
        case .processTapImagePacks:
            actionsSubject.send(.requestImagePacksPresentation)
        case .toggleFavourite(let isFavourite):
            Task { await toggleFavourite(isFavourite) }
        case .processTapRolesAndPermissions:
            actionsSubject.send(.requestRolesAndPermissionsPresentation)
        case .processTapCall(let isVoiceCall):
            actionsSubject.send(.startCall(isVoiceCall: isVoiceCall))
        case .processTapPinnedEvents:
            analyticsService.trackInteraction(name: .PinnedMessageRoomInfoButton)
            actionsSubject.send(.displayPinnedEventsTimeline)
        case .processTapMediaEvents:
            actionsSubject.send(.displayMediaEventsTimeline)
        case .processTapThreads: // AGENT-PLATFORM (Brief 0083, decision 344)
            actionsSubject.send(.displayThreadList)
        case .processTapAgentRow(let row): // AGENT-PLATFORM (Brief 0083, question 359)
            guard let card = state.ownAgentCard else { return }
            actionsSubject.send(.openAgentRow(row, card: card))
        case .copyAgentHandle: // AGENT-PLATFORM (Brief 0083, question 359)
            copyAgentHandle()
        case .appeared: // AGENT-PLATFORM (Brief 0083, question 359)
            dmAgentCardObservation?.readAgainIfUnknown()
        case .processTapRequestsToJoin:
            actionsSubject.send(.displayKnockingRequests)
        case .processTapSecurityAndPrivacy:
            actionsSubject.send(.displaySecurityAndPrivacy)
        case .processTapRecipientProfile:
            guard let userID = state.dmUserID else { // AGENT-PLATFORM (Brief 0083, question 359)
                return
            }
            actionsSubject.send(.requestRecipientDetailsPresentation(userID: userID))
        case .processTapReport:
            actionsSubject.send(.displayReportRoom)
        }
    }
    
    // MARK: - Private
    
    private func processTapToLeave() {
        guard !roomProxy.infoPublisher.value.isSpace else {
            Task { await processLeaveSpace() }
            return
        }
        
        guard state.joinedMembersCount > 1 else {
            state.bindings.leaveRoomAlertItem = LeaveRoomAlertItem(roomID: roomProxy.id,
                                                                   isDM: roomProxy.infoPublisher.value.isDM,
                                                                   state: roomProxy.infoPublisher.value.isPrivate ?? true ? .empty : .public)
            return
        }
        
        if !roomProxy.infoPublisher.value.isDM, state.accountOwner?.role.isOwner == true {
            var isLastOwner = true
            for member in roomProxy.membersPublisher.value where member.userID != roomProxy.ownUserID && member.membership == .join {
                if member.role.isOwner {
                    isLastOwner = false
                    break
                }
            }
            
            if isLastOwner {
                state.bindings.alertInfo = .init(id: .lastOwner,
                                                 title: L10n.leaveRoomAlertSelectNewOwnerTitle,
                                                 message: L10n.leaveRoomAlertSelectNewOwnerSubtitle,
                                                 primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                                 secondaryButton: .init(title: L10n.leaveRoomAlertSelectNewOwnerAction, role: .destructive) { [weak self] in
                                                     self?.actionsSubject.send(.transferOwnership)
                                                 })
                return
            }
        }
        
        state.bindings.leaveRoomAlertItem = LeaveRoomAlertItem(roomID: roomProxy.id,
                                                               isDM: roomProxy.infoPublisher.value.isDM,
                                                               state: roomProxy.infoPublisher.value.isPrivate ?? true ? .private : .public)
    }
    
    private func processLeaveSpace() async {
        switch await userSession.clientProxy.spaceService.leaveSpace(spaceID: roomProxy.id) {
        case .success(let leaveHandle):
            let leaveSpaceViewModel = LeaveSpaceViewModel(spaceName: state.details.name ?? state.details.id,
                                                          canEditRolesAndPermissions: state.canEditRolesOrPermissions,
                                                          leaveHandle: leaveHandle,
                                                          userIndicatorController: userIndicatorController,
                                                          mediaProvider: userSession.mediaProvider)
            leaveSpaceViewModel.actions.sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .didCancel:
                    state.bindings.leaveSpaceViewModel = nil
                case .presentRolesAndPermissions:
                    state.bindings.leaveSpaceViewModel = nil
                    actionsSubject.send(.requestRolesAndPermissionsPresentation)
                case .didLeaveSpace:
                    state.bindings.leaveSpaceViewModel = nil
                    actionsSubject.send(.leftRoom)
                case .presentTransferOwnership:
                    state.bindings.leaveSpaceViewModel = nil
                    actionsSubject.send(.transferOwnership)
                }
            }
            .store(in: &cancellables)
            
            state.bindings.leaveSpaceViewModel = leaveSpaceViewModel
        case .failure:
            userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
        }
    }
    
    private func setupRoomSubscription() {
        roomProxy.infoPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] roomInfo in
                self?.updateRoomInfo(roomInfo)
            }
            .store(in: &cancellables)
        
        roomProxy.knockRequestsStatePublisher
            .map { requestsState in
                guard case let .loaded(requests) = requestsState else {
                    return 0
                }
                return requests.count
            }
            .removeDuplicates()
            .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
            .weakAssign(to: \.state.knockRequestsCount, on: self)
            .store(in: &cancellables)
        
        roomProxy.membersPublisher.combineLatest(roomProxy.identityStatusChangesPublisher)
            .sink { [weak self] _ in
                Task { await self?.updateMemberIdentityVerificationStates() }
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (walk F2): a block or unblock made elsewhere (another
        // device, Settings) shows here too. The current value is what the members
        // were read with already.
        userSession.clientProxy.ignoredUsersPublisher
            .dropFirst()
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ignoredUserIDs in
                guard let self, let userID = state.dmRecipientInfo?.member.id else { return }
                setIgnored(ignoredUserIDs.contains(userID), for: userID)
            }
            .store(in: &cancellables)
    }
    
    // AGENT-PLATFORM (walk F2)
    private func setIgnored(_ isIgnored: Bool, for userID: String) {
        knownIgnoreState = (userID, isIgnored)
        guard var dmRecipientInfo = state.dmRecipientInfo, dmRecipientInfo.member.id == userID else { return }
        dmRecipientInfo.member.isIgnored = isIgnored
        state.dmRecipientInfo = dmRecipientInfo
    }
    
    private func updateRoomInfo(_ roomInfo: RoomInfoProxyProtocol) {
        state.isEncrypted = roomInfo.isEncrypted
        state.isDirect = roomInfo.isDirect
        state.bindings.isFavourite = roomInfo.isFavourite
        
        state.joinedMembersCount = roomInfo.joinedMembersCount
        
        state.details = roomProxy.details
        state.details.historySharingState = roomInfo.historySharingState
        
        // AGENT-PLATFORM (Brief 0083, decision 344): the action row offers Join as the room's bar does.
        state.hasOngoingCall = roomInfo.hasCallToJoin(ownUserID: roomProxy.ownUserID)
        state.activeRoomCallIntent = roomInfo.activeRoomCallIntent
        
        let topic = attributedStringBuilder.fromPlain(roomInfo.topic)
        state.topic = topic
        state.topicSummary = topic?.unattributedStringByReplacingNewlinesWithSpaces()
        
        switch roomInfo.joinRule {
        case .knock, .knockRestricted:
            state.isKnockableRoom = true
        default:
            state.isKnockableRoom = false
        }
        
        if let powerLevels = roomInfo.powerLevels {
            state.canEditRoomName = powerLevels.canOwnUser(sendStateEvent: .roomName)
            state.canEditRoomTopic = powerLevels.canOwnUser(sendStateEvent: .roomTopic)
            state.canEditRoomAvatar = powerLevels.canOwnUser(sendStateEvent: .roomAvatar)
            state.canInviteUsers = powerLevels.canOwnUserInvite()
            state.canKickUsers = powerLevels.canOwnUserKick()
            state.canBanUsers = powerLevels.canOwnUserBan()
            state.canJoinCall = powerLevels.canOwnUserJoinCall()
            state.canEditRolesOrPermissions = powerLevels.canOwnUserEditRolesAndPermissions()
            state.canEditSecurityAndPrivacy = powerLevels.canOwnUserEditSecurityAndPrivacy(isSpace: roomInfo.isSpace,
                                                                                           joinRule: roomInfo.joinRule)
        }
        
        observeDMPresence(roomInfo.dmUserID)
    }
    
    // AGENT-PLATFORM (Brief 0072, ADR-0083): the DM's other person — the one
    // the room header and the room list show presence for.
    private func observeDMPresence(_ dmUserID: String?) {
        guard dmUserID != dmPresenceObservation?.userID else { return }
        dmPresenceObservation = nil
        state.dmRecipientPresence = nil
        dmPresenceObservation = PresenceObservation(userID: dmUserID,
                                                    ownUserID: roomProxy.ownUserID,
                                                    service: userSession.presenceObserverService,
                                                    agentsStore: userSession.agentsStore) { [weak self] presence in
            self?.state.dmRecipientPresence = presence
        }
    }
    
    // AGENT-PLATFORM (Brief 0083, question 359): whose the DM's other side is, from the store.
    private func observeDMAgent(_ userID: String?) {
        guard userID != dmAgentCardObservation?.userID else { return }
        dmAgentCardObservation = nil
        state.agentOwnership = .unknown(isReading: false)
        dmAgentCardObservation = AgentCardObservation(userID: userID, store: userSession.agentsStore) { [weak self] ownership in
            self?.state.agentOwnership = ownership
        }
    }
    
    private var roomToolsResource: AgentsResource {
        .roomTools(roomID: roomProxy.id)
    }
    
    // AGENT-PLATFORM (Brief 0083, question 359): others' agents never come on the owner's stream, so it's read again here.
    private func showRoomTools(in store: AgentsStore) {
        let resource = roomToolsResource
        state.agentsCount = agentsCount(in: store)
        store.observe { [weak self] in
            guard let self else { return false }
            updateAgentsCount(in: store)
            return true
        }
        // AGENT-PLATFORM (1.0.4): the screen also lists this server's agents still invited, which only the members know.
        showSpacesIfAnAgentIsPending(roomProxy.membersPublisher.value, in: store)
        roomProxy.membersPublisher
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] members in
                self?.showSpacesIfAnAgentIsPending(members, in: store)
                self?.updateAgentsCount(in: store)
            }
            .store(in: &cancellables)
        store.show(resource, by: self)
        store.refresh(resource)
    }
    
    private func updateAgentsCount(in store: AgentsStore) {
        let count = agentsCount(in: store)
        if state.agentsCount != count {
            state.agentsCount = count
        }
    }
    
    /// AGENT-PLATFORM (1.0.4): as many as the Agents screen lists: the joined agents the platform reads, and those
    /// invited whose owner the spaces say. The screen leaves out a pending agent whose owner can't be read, so does this.
    /// While the spaces are on their way it keeps what it shows (no number at first): it would show one less, then jump.
    private func agentsCount(in store: AgentsStore) -> Int? {
        guard let joined = store.value(roomToolsResource)?.roomTools?.agents else { return nil }
        let pending = SpiralRoomPeople.pendingAgents(in: roomProxy.membersPublisher.value,
                                                     listed: Set(joined.map(\.matrixUserID)),
                                                     ownUserID: roomProxy.ownUserID)
        var listedPending = 0
        for member in pending {
            switch store.ownership(matrixUserID: member.userID) {
            case .own, .someoneElses: listedPending += 1
            case .unknown(isReading: true): return state.agentsCount
            case .unknown(isReading: false): break
            }
        }
        return joined.count + listedPending
    }
    
    /// AGENT-PLATFORM (1.0.4): whose a pending agent is comes from the spaces, read only while one is pending.
    private func showSpacesIfAnAgentIsPending(_ members: [RoomMemberProxyProtocol], in store: AgentsStore) {
        guard !isStopped, !showsSpaces, !SpiralRoomPeople.pendingAgents(in: members, ownUserID: roomProxy.ownUserID).isEmpty else { return }
        showsSpaces = true
        store.show(.spaces, by: self)
    }
    
    private func copyAgentHandle() {
        guard let handle = state.ownAgentCard?.matrixUserID else { return }
        UIPasteboard.general.string = handle
        userIndicatorController.submitIndicator(UserIndicator(title: L10n.commonCopiedToClipboard, icon: \.check))
    }
    
    private func fetchMembersIfNeeded() async {
        roomProxy.membersPublisher
            .combineLatest(roomProxy.infoPublisher)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, ownUserID = roomProxy.ownUserID] members, roomInfo in
                guard let self else { return }
                
                self.state.accountOwner = members.first { $0.userID == ownUserID }.map(RoomMemberDetails.init(withProxy:))
                // AGENT-PLATFORM (1.0.4): people only, the agents the room's member hint names left out.
                self.state.joinedPeopleCount = SpiralRoomPeople.joinedCount(of: roomInfo, members: members)
                
                guard roomInfo.isDM else {
                    self.state.dmRecipientInfo = nil
                    self.setDMUserID(nil) // AGENT-PLATFORM (Brief 0083, question 359)
                    return
                }
                
                let dmRecipient = Self.dmRecipient(among: members, ownUserID: ownUserID, roomInfo: roomInfo)
                self.state.dmRecipientInfo = dmRecipient.map { recipient in
                    var member = RoomMemberDetails(withProxy: recipient)
                    // AGENT-PLATFORM (walk F2): the member may predate the last block.
                    if let knownIgnoreState = self.knownIgnoreState, knownIgnoreState.userID == member.id {
                        member.isIgnored = knownIgnoreState.isIgnored
                    }
                    // AGENT-PLATFORM (Brief 0060): the spiral.md link of the person, not upstream's `PermalinkBuilder`.
                    return .init(member: member, permalink: recipient.permalink)
                }
                if let dmRecipient { // AGENT-PLATFORM (Brief 0083, question 359)
                    self.setDMUserID(dmRecipient.userID)
                    Task { await self.updateMemberIdentityVerificationStates() }
                }
            }
            .store(in: &cancellables)
        
        // Not really necessary, but reload the members in case e.g. the initial load failed.
        await roomProxy.updateMembers()
        
        // AGENT-PLATFORM (Brief 0083, question 359): the members have the last word over the room info, or a room whose
        // other side has left would hold its Block placeholder for ever. An empty list is no answer: the read failed.
        let members = roomProxy.membersPublisher.value
        if !members.isEmpty, Self.dmRecipient(among: members, ownUserID: roomProxy.ownUserID, roomInfo: roomProxy.infoPublisher.value) == nil {
            setDMUserID(nil)
        }
    }
    
    // AGENT-PLATFORM (Brief 0083, question 359)
    private func setDMUserID(_ userID: String?) {
        if state.dmUserID != userID {
            state.dmUserID = userID
        }
        observeDMAgent(userID)
    }
    
    // AGENT-PLATFORM: Keep DM actions aligned with the hero shown in the room header.
    // The SDK member iterator includes left members, including historical agents.
    private static func dmRecipient(among members: [RoomMemberProxyProtocol], ownUserID: String, roomInfo: RoomInfoProxyProtocol) -> RoomMemberProxyProtocol? {
        let activeRecipients = members.filter { $0.userID != ownUserID && $0.isActive }
        let heroRecipient = roomInfo.heroes.count == 1
            ? activeRecipients.first { $0.userID == roomInfo.heroes[0].userId }
            : nil
        return heroRecipient ?? (activeRecipients.count == 1 ? activeRecipients[0] : nil)
    }
    
    private func updateMemberIdentityVerificationStates() async {
        guard roomProxy.infoPublisher.value.isEncrypted else {
            // We don't care about identity statuses on non-encrypted rooms
            return
        }
        
        if roomProxy.infoPublisher.value.isDM {
            if let userID = state.dmRecipientInfo?.member.id {
                if case let .success(userIdentity) = await userSession.clientProxy.userIdentity(for: userID, fallBackToServer: true),
                   // AGENT-PLATFORM (walk F2): re-read after the await, which a block can finish during.
                   var dmRecipientInfo = state.dmRecipientInfo, dmRecipientInfo.member.id == userID {
                    dmRecipientInfo.verificationState = userIdentity?.verificationState
                    state.dmRecipientInfo = dmRecipientInfo
                }
            }
        } else {
            // AGENT-PLATFORM (1.0.4): only the people «People» lists can light its warning.
            for member in roomProxy.membersPublisher.value where SpiralRoomPeople.isPerson(member, ownUserID: roomProxy.ownUserID) {
                if case let .success(userIdentity) = await userSession.clientProxy.userIdentity(for: member.userID, fallBackToServer: false),
                   userIdentity?.verificationState == .verificationViolation {
                    state.hasMemberIdentityVerificationStateViolations = true
                    return
                }
            }
            
            state.hasMemberIdentityVerificationStateViolations = false
        }
    }
    
    private func setupNotificationSettingsSubscription() {
        notificationSettingsProxy.callbacks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] callback in
                guard let self else { return }
                
                switch callback {
                case .settingsDidChange:
                    fetchNotificationSettings()
                }
            }
            .store(in: &cancellables)
    }
    
    private func fetchNotificationSettings() {
        Task {
            await fetchRoomNotificationSettings()
        }
    }
    
    private func fetchRoomNotificationSettings() async {
        do {
            let notificationMode = try await notificationSettingsProxy.getNotificationSettings(roomId: roomProxy.id,
                                                                                               isEncrypted: roomProxy.infoPublisher.value.isEncrypted,
                                                                                               isOneToOne: roomProxy.infoPublisher.value.activeMembersCount == 2)
            state.notificationSettingsState = .loaded(settings: notificationMode)
        } catch {
            state.notificationSettingsState = .error
            state.bindings.alertInfo = AlertInfo(id: .alert,
                                                 title: L10n.commonError,
                                                 message: L10n.screenRoomDetailsErrorLoadingNotificationSettings)
        }
    }
    
    private func toggleMuteNotifications() async {
        guard case .loaded(let notificationMode) = state.notificationSettingsState else { return }
        state.isProcessingMuteToggleAction = true
        switch notificationMode.mode {
        case .mute:
            do {
                try await notificationSettingsProxy.unmuteRoom(roomId: roomProxy.id,
                                                               isEncrypted: roomProxy.infoPublisher.value.isEncrypted,
                                                               isOneToOne: roomProxy.infoPublisher.value.activeMembersCount == 2)
            } catch {
                state.bindings.alertInfo = AlertInfo(id: .alert,
                                                     title: L10n.commonError,
                                                     message: L10n.screenRoomDetailsErrorUnmuting)
            }
        default:
            do {
                try await notificationSettingsProxy.setNotificationMode(roomId: roomProxy.id, mode: .mute)
            } catch {
                state.bindings.alertInfo = AlertInfo(id: .alert,
                                                     title: L10n.commonError,
                                                     message: L10n.screenRoomDetailsErrorMuting)
            }
        }
        state.isProcessingMuteToggleAction = false
    }
    
    private func toggleFavourite(_ isFavourite: Bool) async {
        if case let .failure(error) = await roomProxy.flagAsFavourite(isFavourite) {
            MXLog.error("Failed flagging room as favourite with error: \(error)")
            state.bindings.isFavourite = !isFavourite
        } else {
            analyticsService.trackInteraction(name: .MobileRoomFavouriteToggle)
        }
    }
    
    private static let leaveRoomLoadingID = "LeaveRoomLoading"
    
    private func leaveRoom() async {
        // AGENT-PLATFORM (1.0.4, AD62): asked again on confirm; the answer may have changed while the alert was up.
        guard state.showsLeaveRow else {
            MXLog.error("Ignoring a leave of an assistant's chat whose owner isn't known")
            return
        }
        userIndicatorController.submitIndicator(UserIndicator(id: Self.leaveRoomLoadingID, type: .modal, title: L10n.commonLeavingRoom, persistent: true))
        let result = await roomProxy.leaveRoom()
        userIndicatorController.retractIndicatorWithId(Self.leaveRoomLoadingID)
        switch result {
        case .failure:
            state.bindings.alertInfo = AlertInfo(id: .unknown)
        case .success:
            actionsSubject.send(.leftRoom)
        }
    }
    
    private func ignore() async {
        guard let dmUserID = state.dmRecipientInfo?.member.id else {
            MXLog.error("Attempting to ignore a nil DM Recipient")
            state.bindings.alertInfo = .init(id: .unknown)
            return
        }
        // AGENT-PLATFORM (1.0.4, AD63): asked again on confirm.
        guard state.offersBlock(isBlocked: false) else {
            MXLog.error("Ignoring a block of an agent whose owner isn't known")
            return
        }
        
        state.isProcessingIgnoreRequest = true
        let result = await userSession.clientProxy.ignoreUser(dmUserID)
        state.isProcessingIgnoreRequest = false
        switch result {
        case .success:
            setIgnored(true, for: dmUserID) // AGENT-PLATFORM (walk F2)
        case .failure:
            state.bindings.alertInfo = .init(id: .unknown)
        }
    }
    
    private func unignore() async {
        guard let dmUserID = state.dmRecipientInfo?.member.id else {
            MXLog.error("Attempting to unignore a nil DM Recipient")
            state.bindings.alertInfo = .init(id: .unknown)
            return
        }
        
        state.isProcessingIgnoreRequest = true
        let result = await userSession.clientProxy.unignoreUser(dmUserID)
        state.isProcessingIgnoreRequest = false
        switch result {
        case .success:
            setIgnored(false, for: dmUserID) // AGENT-PLATFORM (walk F2)
        case .failure:
            state.bindings.alertInfo = .init(id: .unknown)
        }
    }
    
    private func displayFullScreenAvatar(_ url: URL) {
        let loadingIndicatorIdentifier = "roomAvatarLoadingIndicator"
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorIdentifier, type: .modal, title: L10n.commonLoading, persistent: true))
        
        Task {
            defer {
                userIndicatorController.retractIndicatorWithId(loadingIndicatorIdentifier)
            }
            
            state.bindings.mediaPreviewItem = await MediaPreviewItem.load(from: url, title: roomProxy.infoPublisher.value.displayName, using: userSession.mediaProvider)
        }
    }
    
    private func setupPinnedEventsTimelineItemProviderIfNeeded() {
        guard pinnedEventsTimelineItemProvider == nil else {
            return
        }
        
        Task {
            guard case let .success(pinnedEventsTimeline) = await roomProxy.pinnedEventsTimeline() else {
                return
            }
            
            if pinnedEventsTimelineItemProvider == nil {
                pinnedEventsTimelineItemProvider = pinnedEventsTimeline.timelineItemProvider
            }
        }
    }
}

private extension AttributedString {
    /// Returns a new string without attributes and in which newlines are replaced with spaces
    func unattributedStringByReplacingNewlinesWithSpaces() -> AttributedString {
        AttributedString(characters.map { $0.isNewline ? " " : $0 })
    }
}
