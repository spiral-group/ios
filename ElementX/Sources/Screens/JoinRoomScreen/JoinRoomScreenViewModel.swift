//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDK
import SwiftUI

typealias JoinRoomScreenViewModelType = StateStoreViewModel<JoinRoomScreenViewState, JoinRoomScreenViewAction>

class JoinRoomScreenViewModel: JoinRoomScreenViewModelType, JoinRoomScreenViewModelProtocol {
    private let source: JoinRoomScreenSource
    private let userSettings: UserSettings
    private let clientProxy: ClientProxyProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    
    private var roomPreview: RoomPreviewProxyProtocol?
    private var room: RoomProxyType?
    private var isLoadingPreview = true
    private var membershipStateChangeCancellable: AnyCancellable?
    private var hasSentJoinAction = false
    // AGENT-PLATFORM (1.0.3 A2): whose assistant asks, when an assistant does.
    private var assistantInviteWatch: AssistantInviteSpacesWatch?
    private var hasLookedAtAssistantInvite = false
    // AGENT-PLATFORM (1.0.4, AD63): whose agent the inviter is, when an agent invites.
    private let agentsStore: AgentsStore?
    private var inviterCardObservation: AgentCardObservation?
    // AGENT-PLATFORM (1.0.4, owner DM re-invite): the one watch of a left room for the invite sent again.
    private var leftRoomMembershipChangeCancellable: AnyCancellable?
    
    private let actionsSubject: PassthroughSubject<JoinRoomScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<JoinRoomScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(source: JoinRoomScreenSource,
         userSession: UserSessionProtocol,
         userIndicatorController: UserIndicatorControllerProtocol,
         assistantInviteUnconfirmedLimit: Duration = .seconds(30)) { // AGENT-PLATFORM (1.0.3): tests shorten the bound
        self.source = source
        userSettings = userSession.userSettings
        clientProxy = userSession.clientProxy
        self.userIndicatorController = userIndicatorController
        agentsStore = userSession.agentsStore
        
        let (roomID, _) = source.roomIDAndVia()
        super.init(initialViewState: JoinRoomScreenViewState(roomID: roomID), mediaProvider: userSession.mediaProvider)
        
        if let agentsStore = userSession.agentsStore { // AGENT-PLATFORM (1.0.3 A2)
            assistantInviteWatch = AssistantInviteSpacesWatch(store: agentsStore, unconfirmedLimit: assistantInviteUnconfirmedLimit) { [weak self] in
                self?.updateAssistantInvite()
            }
        }
        
        clientProxy.hideInviteAvatarsPublisher
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.hideInviteAvatars, on: self)
            .store(in: &cancellables)
        
        context.$viewState.map(\.mode)
            .removeDuplicates()
            .sink { [userSettings = self.userSettings] mode in
                switch mode {
                case .invited:
                    userSettings.account.seenInvites.insert(roomID)
                default:
                    break
                }
            }
            .store(in: &cancellables)
        
        Task {
            await loadRoomDetails()
        }
    }
    
    // MARK: - Public
    
    override func process(viewAction: JoinRoomScreenViewAction) {
        MXLog.info("View model: received view action: \(viewAction)")
        
        switch viewAction {
        case .knock:
            Task { await knockRoom() }
        case .join:
            Task { await joinRoom() }
        case .acceptInvite:
            Task { await joinRoom() }
        case .forget:
            Task { await forgetRoom() }
        case .declineInvite:
            guard allowsDecline else { return }
            showDeclineInviteConfirmationAlert()
        case .cancelKnock:
            showCancelKnockConfirmationAlert()
        case .dismiss:
            actionsSubject.send(.dismiss)
        case .declineInviteAndBlock(let userID):
            guard allowsDecline, offersBlock(userID) else { return }
            Task { await showDeclineAndBlockConfirmationAlert(userID: userID) }
        }
    }
    
    func stop() {
        hideLoadingIndicator()
    }
    
    // MARK: - Private
    
    private func loadRoomDetails() async {
        showLoadingIndicator()
        
        await updateRoom()
        
        switch source {
        case .generic(let roomID, let via):
            switch await clientProxy.roomPreviewForIdentifier(roomID, via: via) {
            case .success(let roomPreview):
                isLoadingPreview = false
                self.roomPreview = roomPreview
                await updateRoomDetails()
            case .failure(.roomPreviewIsPrivate):
                // Handled by the mode, we don't need an error indicator.
                isLoadingPreview = false
            case .failure:
                hideLoadingIndicator()
                state.bindings.alertInfo = .init(id: .loadingError,
                                                 title: L10n.commonError,
                                                 message: L10n.screenJoinRoomLoadingAlertMessage,
                                                 primaryButton: .init(title: L10n.actionTryAgain) { [weak self] in Task { await self?.loadRoomDetails() }},
                                                 secondaryButton: .init(title: L10n.actionCancel, role: .cancel) { [weak self] in self?.actionsSubject.send(.dismiss) })
            }
        case .space:
            isLoadingPreview = false
        }
        
        hideLoadingIndicator()
        
        await updateRoomDetails()
    }
    
    private func updateRoom() async {
        // Using only the preview API isn't enough as it's not capable
        // of giving us information for non-joined rooms (at least not on synapse)
        // See if we known about the room locally and, if so, have that
        // take priority over the preview one.
        if let room = await clientProxy.roomForIdentifier(state.roomID) {
            self.room = room
            await updateRoomDetails()
        }
    }
    
    private func updateRoomDetails() async {
        membershipStateChangeCancellable = nil
        var roomInfo: BaseRoomInfoProxyProtocol?
        var inviter: RoomInviterDetails?
        
        switch room {
        case .joined(let joinedRoomProxy):
            roomInfo = joinedRoomProxy.infoPublisher.value
        case .invited(let invitedRoomProxy):
            inviter = invitedRoomProxy.inviter.map(RoomInviterDetails.init)
            roomInfo = invitedRoomProxy.info
            watchForMembershipChange(from: .invited)
        case .knocked(let knockedRoomProxy):
            roomInfo = knockedRoomProxy.info
            watchForMembershipChange(from: .knocked)
        case .banned(let bannedRoomProxy):
            roomInfo = bannedRoomProxy.info
        case .left:
            watchForLeftRoomMembershipChange() // AGENT-PLATFORM (1.0.4, owner DM re-invite)
        default:
            break
        }
        
        switch source {
        case .generic(let roomID, _):
            await updateGenericRoomDetails(roomID: roomID, roomInfo: roomInfo, inviter: inviter)
        case .space(let spaceServiceRoom):
            await updateSpaceRoomDetails(spaceServiceRoom: spaceServiceRoom, inviter: inviter)
        }
        await updateMode()
        updateAssistantInvite() // AGENT-PLATFORM (1.0.3 A2)
        updateInviterBlock() // AGENT-PLATFORM (1.0.4)
        
        // The homeserver can join us to the room without a join request from this client:
        // it auto-joined us after our knock was accepted
        // (https://github.com/element-hq/synapse/issues/16307), or the invite was accepted
        // on another of our devices. Advance into the room as if the join button had been
        // tapped, matching Android's RoomFlowNode.
        if case .joined = room {
            await finishJoinAction()
        } else if roomPreview?.info.membership == .joined {
            // The server says we're in the room but it hasn't come down the sync yet.
            await finishJoinAction()
        }
    }
    
    /// AGENT-PLATFORM (1.0.3 A2, ADR-0017): the screen never offers to decline the person's own assistant's chat, which
    /// the server creates once; nor an assistant's whose owner isn't known yet.
    private var allowsDecline: Bool {
        guard state.assistantInvite.allowsDecline else {
            MXLog.error("Ignoring a decline of an assistant's invite to \(state.roomID)")
            return false
        }
        return true
    }
    
    /// AGENT-PLATFORM (1.0.4, AD63): «Decline and block» isn't offered for an agent whose owner isn't known: it may be
    /// the person's own (`SpiralBlockRule`). Plain Decline follows its own rule.
    private func updateInviterBlock() {
        let inviterID = state.mode.isInvite ? state.roomDetails?.inviter?.id : nil
        if inviterCardObservation?.userID != inviterID {
            inviterCardObservation = AgentCardObservation(userID: inviterID, store: agentsStore) { [weak self] ownership in
                guard let self, let inviterID else { return }
                setInviterMayBeBlocked(SpiralBlockRule.offersBlock(userID: inviterID, ownership: ownership, isBlocked: false))
            }
        }
        if inviterCardObservation == nil {
            setInviterMayBeBlocked(true)
        }
    }
    
    private func setInviterMayBeBlocked(_ mayBeBlocked: Bool) {
        state.inviterMayBeBlocked = mayBeBlocked
        dismissDeclineAndBlockAlertNoLongerOffered()
    }
    
    private func dismissDeclineAndBlockAlertNoLongerOffered() {
        if !state.offersBlockInviter, state.bindings.alertInfo?.id == .declineInviteAndBlock {
            state.bindings.alertInfo = nil
        }
    }
    
    /// Also refuses an assistant's invite still being told: its «someone else's» may be a new account's first read, read
    /// again by `AssistantInviteSpacesWatch` while the store still says it (review, 1.0.4 M1).
    private func offersBlock(_ userID: String) -> Bool {
        guard state.assistantInvite == AssistantInvite.none, agentsStore?.offersBlock(userID: userID, isBlocked: false) ?? true else {
            MXLog.error("Ignoring a block of an agent whose owner isn't known")
            return false
        }
        return true
    }
    
    /// AGENT-PLATFORM (1.0.3 A2): follows whose assistant sent a direct invite, for as long as the screen shows it. Opening
    /// the screen asks again about an invite whose owner couldn't be told.
    private func updateAssistantInvite() {
        guard let assistantInviteWatch else { return }
        let inviterID = state.roomDetails?.inviter?.id
        // AGENT-PLATFORM (1.0.4): with no inviter, only an invite in the local store is one whose sender couldn't be
        // read; a preview without the room says nothing of its sender (review L3).
        var isInvitedRoom = false
        if case .invited = room { isInvitedRoom = true }
        let isDirect = state.roomDetails?.isDirect == true && (inviterID != nil || isInvitedRoom)
        guard state.mode.isInvite, AssistantInvite.isCandidate(inviterID: inviterID, isDirect: isDirect) else {
            assistantInviteWatch.update(isNeeded: false)
            state.assistantInvite = .none
            return
        }
        let isFirstLook = !hasLookedAtAssistantInvite
        hasLookedAtAssistantInvite = true
        let invite = assistantInviteWatch.invite(inviterID: inviterID, isDirect: isDirect)
        if isFirstLook {
            assistantInviteWatch.refreshIfUnconfirmed()
        }
        if state.assistantInvite != invite {
            state.assistantInvite = invite
            // AGENT-PLATFORM (1.0.3): a decline alert opened while it was allowed goes once the answer forbids it.
            if !invite.allowsDecline, [.declineInvite, .declineInviteAndBlock].contains(state.bindings.alertInfo?.id) {
                state.bindings.alertInfo = nil
            }
            dismissDeclineAndBlockAlertNoLongerOffered() // AGENT-PLATFORM (1.0.4)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, owner DM re-invite): a room the person left stays in the store as left, and this screen
    /// can open on it before the invite sent again arrives (their own agent's DM). It reloads once, when the sync says
    /// the room's membership is something else, so the person can accept the invite here. Armed once, never again, so a
    /// lookup that still says left can't make it reload on every room list change; a room missing from the list is no
    /// change. Spaces keep upstream's behaviour: only a room whose preview says it isn't a space is watched.
    private func watchForLeftRoomMembershipChange() {
        guard leftRoomMembershipChangeCancellable == nil,
              case .generic = source,
              let roomPreview, !roomPreview.info.isSpace else {
            return
        }
        let roomID = state.roomID
        leftRoomMembershipChangeCancellable = clientProxy
            .staticRoomSummaryProvider
            .roomListPublisher
            .compactMap { summaries in summaries.first { $0.id == roomID }?.room.membership() }
            .first { $0 != .left }
            .sink { [weak self] _ in
                Task { await self?.loadRoomDetails() }
            }
    }
    
    private func watchForMembershipChange(from membership: Membership) {
        let roomID = state.roomID
        membershipStateChangeCancellable = clientProxy
            .staticRoomSummaryProvider
            .roomListPublisher
            .compactMap { summaries -> Void? in
                guard let roomSummary = summaries.first(where: { $0.id == roomID }),
                      roomSummary.room.membership() != membership else {
                    return nil
                }
                return ()
            }
            .sink { [weak self] in
                Task { await self?.loadRoomDetails() }
            }
    }
    
    private func updateGenericRoomDetails(roomID: String, roomInfo: BaseRoomInfoProxyProtocol?, inviter: RoomInviterDetails?) async {
        let info = roomPreview?.info ?? roomInfo
        let avatar: RoomAvatar? = if let avatar = info?.avatar {
            avatar
        } else if let displayName = info?.displayName {
            .room(id: roomID, name: displayName, avatarURL: nil)
        } else {
            nil
        }
        state.roomDetails = JoinRoomScreenRoomDetails(name: info?.displayName,
                                                      topic: info?.topic,
                                                      canonicalAlias: info?.canonicalAlias,
                                                      avatar: avatar,
                                                      memberCount: info?.joinedMembersCount,
                                                      heroes: [],
                                                      inviter: inviter,
                                                      isDirect: info?.isDirect,
                                                      isSpace: info?.isSpace,
                                                      childrenCount: nil,
                                                      spaceVisibility: nil)
    }
    
    private func updateSpaceRoomDetails(spaceServiceRoom: SpaceServiceRoom, inviter: RoomInviterDetails?) async {
        state.roomDetails = JoinRoomScreenRoomDetails(name: spaceServiceRoom.name,
                                                      topic: spaceServiceRoom.topic,
                                                      canonicalAlias: spaceServiceRoom.canonicalAlias,
                                                      avatar: spaceServiceRoom.avatar,
                                                      memberCount: spaceServiceRoom.joinedMembersCount,
                                                      heroes: spaceServiceRoom.heroes,
                                                      inviter: inviter,
                                                      isDirect: spaceServiceRoom.isDirect,
                                                      isSpace: spaceServiceRoom.isSpace,
                                                      childrenCount: spaceServiceRoom.childrenCount,
                                                      spaceVisibility: spaceServiceRoom.visibility)
    }
    
    private func updateMode() async {
        if isLoadingPreview {
            state.mode = .loading
            return
        }
        
        if case .generic = source, roomPreview == nil, room == nil {
            state.mode = .unknown
            return
        }
        
        if case .space(let spaceServiceRoom) = source {
            switch spaceServiceRoom.state {
            case .invited:
                state.mode = .invited(isDM: spaceServiceRoom.isDM == true)
            case .knocked:
                state.mode = .knocked
            case .banned:
                state.mode = .banned(sender: nil, reason: nil)
            default:
                switch spaceServiceRoom.joinRule {
                case .invite:
                    state.mode = .inviteRequired
                case .knock:
                    state.mode = .knockable
                case .knockRestricted(let rules):
                    state.mode = clientProxy.canJoinRoom(with: rules) ? .joinable : .knockable
                case .restricted(let rules):
                    state.mode = clientProxy.canJoinRoom(with: rules) ? .joinable : .restricted
                default:
                    state.mode = .joinable
                }
            }
        } else if let roomPreview {
            let membershipDetails = await roomPreview.ownMembershipDetails
            
            switch roomPreview.info.membership {
            case .joined:
                state.mode = .loading // Advancing into the room, see updateRoomDetails.
            case .invited:
                state.mode = .invited(isDM: state.roomDetails?.isDirect == true && state.roomDetails?.memberCount == 1)
            case .knocked:
                state.mode = .knocked
            case .banned:
                state.mode = .banned(sender: membershipDetails?.senderRoomMember?.displayName ?? membershipDetails?.senderRoomMember?.userID,
                                     reason: membershipDetails?.ownRoomMember.membershipChangeReason)
            default:
                switch roomPreview.info.joinRule {
                case .invite:
                    state.mode = .inviteRequired
                case .knock:
                    state.mode = .knockable
                case .knockRestricted(let rules):
                    state.mode = clientProxy.canJoinRoom(with: rules) ? .joinable : .knockable
                case .restricted(let rules):
                    state.mode = clientProxy.canJoinRoom(with: rules) ? .joinable : .restricted
                default:
                    state.mode = .joinable
                }
            }
        } else if let room {
            switch room {
            case .invited:
                state.mode = .invited(isDM: state.roomDetails?.isDirect == true && state.roomDetails?.memberCount == 1)
            case .knocked:
                state.mode = .knocked
            case .banned:
                state.mode = .banned(sender: nil, reason: nil)
            default:
                state.mode = .joinable
            }
        }
    }
    
    private func joinRoom() async {
        showLoadingIndicator()
        
        defer {
            hideLoadingIndicator()
        }
        
        // Prioritise joining by the alias and letting the homeserver do the right thing
        if let alias = state.roomDetails?.canonicalAlias {
            switch await clientProxy.joinRoomAlias(alias) {
            case .success:
                await finishJoinAction()
            case .failure(let error):
                switch error {
                case .forbiddenAccess:
                    MXLog.error("Failed joining room alias: \(alias) forbidden access")
                    state.mode = .forbidden
                case .invalidInvite:
                    MXLog.error("Failed joining room alias: \(alias) invalid invite")
                    state.bindings.alertInfo = .init(id: .invalidInvite, title: L10n.dialogTitleError, message: L10n.errorInvalidInvite)
                default:
                    MXLog.error("Failed joining room alias: \(alias) with error: \(error)")
                    userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
                }
            }
        } else {
            let (roomID, via) = source.roomIDAndVia()
            switch await clientProxy.joinRoom(roomID, via: via) {
            case .success:
                await finishJoinAction()
            case .failure(let error):
                switch error {
                case .forbiddenAccess:
                    MXLog.error("Failed joining room id: \(roomID) forbidden access")
                    state.mode = .forbidden
                case .invalidInvite:
                    MXLog.error("Failed joining room id: \(roomID) invalid invite")
                    state.bindings.alertInfo = .init(id: .invalidInvite, title: L10n.dialogTitleError, message: L10n.errorInvalidInvite)
                default:
                    MXLog.error("Failed joining room id: \(roomID) with error: \(error)")
                    userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
                }
            }
        }
    }
    
    private func finishJoinAction() async {
        // A user-initiated join and a server-side one can complete concurrently:
        // only ever advance once.
        guard !hasSentJoinAction else { return }
        
        let roomID = state.roomID
        userSettings.account.seenInvites.remove(roomID)
        
        guard state.roomDetails?.isSpace == true else {
            hasSentJoinAction = true
            actionsSubject.send(.joined(.roomID(roomID)))
            return
        }
        
        switch await clientProxy.spaceService.spaceRoomList(spaceID: roomID) {
        case .success(let spaceRoomListProxy):
            hasSentJoinAction = true
            actionsSubject.send(.joined(.space(spaceRoomListProxy)))
        case .failure(let error):
            MXLog.error("Failed to get the space room list after joining: \(error)")
            userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
        }
    }
    
    private func knockRoom() async {
        showLoadingIndicator()
        
        defer {
            hideLoadingIndicator()
        }
        
        if let alias = state.roomDetails?.canonicalAlias {
            switch await clientProxy.knockRoomAlias(alias,
                                                    message: state.bindings.knockMessage.isBlank ? nil : state.bindings.knockMessage) {
            case .success:
                // The room should become knocked through the sync
                await loadRoomDetails()
            case .failure(let error):
                MXLog.error("Failed knocking room alias: \(alias) with error: \(error)")
                userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
            }
        } else {
            let (roomID, via) = source.roomIDAndVia()
            switch await clientProxy.knockRoom(roomID,
                                               via: via,
                                               message: state.bindings.knockMessage.isBlank ? nil : state.bindings.knockMessage) {
            case .success:
                // The room should become knocked through the sync
                await loadRoomDetails()
            case .failure(let error):
                MXLog.error("Failed knocking room id: \(roomID) with error: \(error)")
                userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
            }
        }
    }
    
    private func showDeclineInviteConfirmationAlert() {
        guard let roomDetails = state.roomDetails else {
            userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
            return
        }
        
        let roomName = roomDetails.name ?? state.roomID
        state.bindings.alertInfo = .init(id: .declineInvite,
                                         title: L10n.screenInvitesDeclineChatTitle,
                                         message: withAssistantDeclineWarning(L10n.screenInvitesDeclineChatMessage(roomName)),
                                         primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                         secondaryButton: .init(title: L10n.actionDecline, role: .destructive) { [weak self] in
                                             guard let self, allowsDecline else { return } // AGENT-PLATFORM (1.0.3): checked again
                                             Task { await self.declineInvite() }
                                         })
    }
    
    private func showCancelKnockConfirmationAlert() {
        state.bindings.alertInfo = .init(id: .cancelKnock,
                                         title: L10n.screenJoinRoomCancelKnockAlertTitle,
                                         message: L10n.screenJoinRoomCancelKnockAlertDescription,
                                         primaryButton: .init(title: L10n.actionNo, role: .cancel, action: nil),
                                         secondaryButton: .init(title: L10n.screenJoinRoomCancelKnockAlertConfirmation, role: .destructive) { Task { await self.cancelKnock() } })
    }
    
    private func showDeclineAndBlockConfirmationAlert(userID: String) async {
        // AGENT-PLATFORM (1.0.4, AD63): an assistant whose owner couldn't be told is never offered a block, so this
        // alert needs no warning about the person's own assistant's chat (plain Decline keeps it).
        if await clientProxy.isReportRoomSupported {
            actionsSubject.send(.presentDeclineAndBlock(userID: userID))
        } else {
            state.bindings.alertInfo = .init(id: .declineInviteAndBlock,
                                             title: L10n.screenJoinRoomDeclineAndBlockAlertTitle,
                                             message: L10n.screenJoinRoomDeclineAndBlockAlertMessage(userID),
                                             primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                             secondaryButton: .init(title: L10n.screenJoinRoomDeclineAndBlockAlertConfirmation, role: .destructive) { [weak self] in
                                                 guard let self, allowsDecline, offersBlock(userID) else { return } // AGENT-PLATFORM (1.0.3, 1.0.4): checked again
                                                 Task { await self.declineAndBlock(userID: userID) }
                                             })
        }
    }
    
    /// AGENT-PLATFORM (1.0.3): an assistant whose owner couldn't be told may be the person's own, whose chat the server
    /// never offers again.
    private func withAssistantDeclineWarning(_ message: String) -> String {
        guard state.assistantInvite.declineNeedsWarning else { return message }
        return message + "\n\n" + UntranslatedL10n.screenInvitesAssistantDeclineWarningSpiral
    }
    
    private func declineAndBlock(userID: String) async {
        guard await declineInvite() else {
            return
        }
        // The decline alert and the view are already dismissed at this point so we can dispatch this separately as a best effort
        // but only if the decline invite was succesfull
        Task {
            await clientProxy.ignoreUser(userID)
        }
    }
    
    @discardableResult
    private func declineInvite() async -> Bool {
        let roomID = state.roomID
        
        userIndicatorController.submitIndicator(UserIndicator(id: roomID, type: .modal, title: L10n.commonLoading, persistent: true))
        defer { userIndicatorController.retractIndicatorWithId(roomID) }
        
        guard case let .invited(roomProxy) = room else {
            userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
            return false
        }
        
        let result = await roomProxy.rejectInvitation()
        
        if case .failure = result {
            userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
            return false
        }
        
        userSettings.account.seenInvites.remove(roomID)
        
        actionsSubject.send(.dismiss)
        return true
    }
    
    private func cancelKnock() async {
        let roomID = state.roomID
        
        userIndicatorController.submitIndicator(UserIndicator(id: roomID, type: .modal, title: L10n.commonLoading, persistent: true))
        defer { userIndicatorController.retractIndicatorWithId(roomID) }
        
        guard case let .knocked(roomProxy) = room else {
            userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
            return
        }
        
        let result = await roomProxy.cancelKnock()
        
        if case .failure = result {
            userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
        } else {
            actionsSubject.send(.dismiss)
        }
    }
    
    private func forgetRoom() async {
        let roomID = state.roomID
        
        userIndicatorController.submitIndicator(UserIndicator(id: roomID, type: .modal, title: L10n.commonLoading, persistent: true))
        defer { userIndicatorController.retractIndicatorWithId(roomID) }
        
        guard case let .banned(roomProxy) = room else {
            userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
            return
        }
        
        let result = await roomProxy.forgetRoom()
        
        if case .failure = result {
            userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
        } else {
            actionsSubject.send(.dismiss)
        }
    }
    
    private static let loadingIndicatorIdentifier = "\(JoinRoomScreenViewModel.self)-Loading"
    
    private func showLoadingIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: Self.loadingIndicatorIdentifier,
                                                              type: .modal(progress: .indeterminate, interactiveDismissDisabled: false, allowsInteraction: true),
                                                              title: L10n.commonLoading,
                                                              persistent: true),
                                                delay: .seconds(0.25))
    }
    
    private func hideLoadingIndicator() {
        userIndicatorController.retractIndicatorWithId(Self.loadingIndicatorIdentifier)
    }
}
