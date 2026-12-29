//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDK // AGENT-PLATFORM: a catalogue template is Rust's `SpiralCatalogItem` (P4)
import SwiftState
import SwiftUI
import UserNotifications

enum RoomFlowCoordinatorAction: Equatable {
    case presentCallScreen(roomProxy: JoinedRoomProxyProtocol, isVoiceCall: Bool)
    case presentAIConsentSettings // AGENT-PLATFORM (decision 150)
    /// The Agents tab, where the person's agent is or will be (question 412).
    case presentAgentsTab
    case verifyUser(userID: String)
    /// The requested room was actually a space. The room flow has been dismissed
    /// and a space flow should be started to continue.
    case continueWithSpaceFlow(SpaceRoomListProxyProtocol)
    case finished
    
    static func == (lhs: RoomFlowCoordinatorAction, rhs: RoomFlowCoordinatorAction) -> Bool {
        switch (lhs, rhs) {
        case (.presentCallScreen(let lhsRoomProxy, let lhsIsVoiceCall), .presentCallScreen(let rhsRoomProxy, let rhsIsVoiceCall)):
            lhsRoomProxy.id == rhsRoomProxy.id && lhsIsVoiceCall == rhsIsVoiceCall
        case (.finished, .finished), (.presentAgentsTab, .presentAgentsTab):
            true
        default:
            false
        }
    }
}

/// A value that represents where the room flow will be started.
enum RoomFlowCoordinatorEntryPoint: Hashable {
    /// The flow will start by showing the room directly.
    case room
    /// The flow will start by showing the room, focussing on the supplied event ID.
    case eventID(String)
    /// The flow will start by showing a thread timeline, can only be triggered by notification taps,
    /// which means it can never be a used for child flows.
    case thread(rootEventID: String, focusEventID: String?)
    /// The flow will start by showing the room's details.
    case roomDetails
    /// An external media share request
    case share(ShareExtensionPayload)
    /// The flow to change the the owner of the room
    case transferOwnership
    /// AGENT-PLATFORM (decision 111): the room, then the post catalogue on
    /// the template a catalogue link named.
    case catalogTemplate(String)
    
    var isEventID: Bool {
        guard case .eventID = self else { return false }
        return true
    }
}

struct FocusEvent: Hashable {
    /// The event ID that the timeline should be focussed around
    let eventID: String
    /// if the focus is coming from the pinned timeline, this should also update the pin banner
    let shouldSetPin: Bool
}

enum InviteUsersFlow: Hashable {
    /// Invite people into the current room.
    case existingRoom
    /// Start a new room with the given invitee pre-selected and mandatory.
    case newRoom(mandatoryInvitee: UserProfile)
}

// swiftlint:disable:next type_body_length
class RoomFlowCoordinator: FlowCoordinatorProtocol {
    private let roomID: String
    private let isChildFlow: Bool
    private let navigationStackCoordinator: NavigationStackCoordinator
    private let flowParameters: CommonFlowParameters
    
    private var userSession: UserSessionProtocol {
        flowParameters.userSession
    }
    
    private var roomProxy: JoinedRoomProxyProtocol!
    
    private var roomScreenCoordinator: RoomScreenCoordinator?
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): Element's identity confirmation opened by «Review» on a post's paused
    /// moves, held while its sheet is up.
    private var spiralIdentityReview: SpiralIdentityReview?
    /// AGENT-PLATFORM (1.0.5): the last form this flow presented over the chat (its three reports, the identity review).
    /// The flow takes it down when it ends, at whatever level it is (a child flow's parent only drops it): its buttons
    /// would do nothing, and a Chats route waiting for a kept one would wait for ever. Tracking it keeps nothing up.
    private weak var formOfTheChat: NavigationStackCoordinator?
    /// AGENT-PLATFORM (1.0.5): how long the resolve sheet of a raw send may take to appear. Internal, for tests.
    var resolveSheetAppearanceDeadline = RawSendResolution.appearanceDeadline
    private var chatOnTopObserver: ChatOnTopObserver? // AGENT-PLATFORM (1.0.4 low defect #30)
    private var childThreadScreenCoordinators: [ThreadTimelineScreenCoordinator] = []
    private weak var joinRoomScreenCoordinator: JoinRoomScreenCoordinator?
    
    // periphery:ignore - used to avoid deallocation
    private var rolesAndPermissionsFlowCoordinator: RoomRolesAndPermissionsFlowCoordinator?
    // periphery:ignore - used to avoid deallocation
    private var pinnedEventsTimelineFlowCoordinator: PinnedEventsTimelineFlowCoordinator?
    // periphery:ignore - used to avoid deallocation
    private var mediaEventsTimelineFlowCoordinator: MediaEventsTimelineFlowCoordinator?
    private var childRoomFlowCoordinator: RoomFlowCoordinator?
    /// AGENT-PLATFORM (1.0.5, D11): a post's request waiting on the child flow of its agent's DM invite.
    private var postThreadAfterInvite: PostThreadAfterInvite?
    /// AGENT-PLATFORM (1.0.5, D11): this child flow is a post's invite: accepted, it ends for its parent to go on
    /// instead of showing the room.
    private var endsOnJoin = false
    /// AGENT-PLATFORM (1.0.5, D11): the person accepted the invite this child flow is for, whether or not the room had
    /// come down the sync when it ended.
    private var hasAcceptedInvite = false
    // periphery:ignore - retaining purpose
    private var spaceFlowCoordinator: SpaceFlowCoordinator?
    private var membersFlowCoordinator: RoomMembersFlowCoordinator?
    // AGENT-PLATFORM: the agent-tools child flow (Brief 0036).
    private var agentToolsFlowCoordinator: AgentToolsFlowCoordinator?
    // AGENT-PLATFORM (Brief 0083, question 359): one of the owner's rows of an agent's page.
    private(set) var agentRowFlowCoordinator: AgentRowFlowCoordinator? // AGENT-PLATFORM: read by the tests
    
    let stateMachine: StateMachine<State, Event> = .init(state: .initial) // AGENT-PLATFORM (Brief 0083): tests drive the details' Threads row through it.
    
    private var cancellables = Set<AnyCancellable>()
    /// The open catalogue's actions, which hold the screen and what it keeps.
    private var catalogueActions: AnyCancellable?
    
    private let actionsSubject: PassthroughSubject<RoomFlowCoordinatorAction, Never> = .init()
    var actions: AnyPublisher<RoomFlowCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    private var timelineController: TimelineControllerProtocol?
    
    init(roomID: String,
         isChildFlow: Bool,
         navigationStackCoordinator: NavigationStackCoordinator,
         flowParameters: CommonFlowParameters) {
        self.roomID = roomID
        self.isChildFlow = isChildFlow
        self.navigationStackCoordinator = navigationStackCoordinator
        self.flowParameters = flowParameters
        
        setupStateMachine()
    }
    
    // MARK: - FlowCoordinatorProtocol
    
    func start(animated: Bool) {
        fatalError("This flow coordinator expects a route")
    }
    
    // swiftlint:disable:next cyclomatic_complexity
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool) {
        MXLog.info("Handling app route: \(appRoute)")
        
        guard stateMachine.state != .complete else {
            fatalError("This flow coordinator is `finished` ☠️")
        }
        
        switch appRoute {
        case .room(let roomID, let via):
            flowParameters.analytics.signpost.startTransaction(.openRoom)
            Task {
                await handleRoomRoute(roomID: roomID, via: via, animated: animated)
            }
        case .childRoom(let roomID, let via):
            if case .membersFlow = stateMachine.state, let membersFlowCoordinator {
                membersFlowCoordinator.handleAppRoute(appRoute, animated: animated)
            } else if case .presentingChild = stateMachine.state, let childRoomFlowCoordinator {
                childRoomFlowCoordinator.handleAppRoute(appRoute, animated: animated)
            } else if roomID != roomProxy.id {
                stateMachine.tryEvent(.startChildFlow(roomID: roomID, via: via, entryPoint: .room), userInfo: EventUserInfo(animated: animated))
            } else {
                MXLog.info("Ignoring presentation of the same room as a child of this one.")
            }
        case .roomDetails(let roomID):
            guard roomID == self.roomID else { fatalError("Navigation route doesn't belong to this room flow.") }
            
            Task {
                if roomProxy == nil {
                    guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) else {
                        return
                    }
                    
                    await storeAndSubscribeToRoomProxy(roomProxy)
                }
                
                stateMachine.tryEvent(.presentRoomDetails, userInfo: EventUserInfo(animated: animated))
            }
        case .roomMemberDetails(let userID):
            // Always assume this will be presented on the child, external permalinks to a user aren't for a room member.
            if case .membersFlow = stateMachine.state, let membersFlowCoordinator {
                membersFlowCoordinator.handleAppRoute(.roomMemberDetails(userID: userID), animated: animated)
            } else if case .presentingChild = stateMachine.state, let childRoomFlowCoordinator {
                childRoomFlowCoordinator.handleAppRoute(appRoute, animated: animated)
            } else {
                stateMachine.tryEvent(.startMembersFlow(entryPoint: .roomMember(userID: userID)), userInfo: EventUserInfo(animated: animated))
            }
        case .thread(let roomID, let threadRootEventID, let focusEventID):
            Task {
                let focusEvent: FocusEvent? = if let focusEventID {
                    .init(eventID: focusEventID, shouldSetPin: false)
                } else {
                    nil
                }
                await handleRoomRoute(roomID: roomID,
                                      via: [],
                                      presentationAction: .thread(rootEventID: threadRootEventID,
                                                                  focusEvent: focusEvent),
                                      animated: animated)
            }
        case .event(let eventID, let roomID, let via):
            Task {
                await handleRoomRoute(roomID: roomID,
                                      via: via,
                                      presentationAction: .eventFocus(.init(eventID: eventID, shouldSetPin: false)),
                                      animated: animated)
            }
        case .childEvent(let eventID, let roomID, let via):
            handleChildEventRoute(eventID: eventID, roomID: roomID, via: via, animated: animated)
        case .share(let payload):
            guard let roomID = payload.roomID, roomID == self.roomID else {
                fatalError("Navigation route doesn't belong to this room flow.")
            }
            
            Task {
                await handleRoomRoute(roomID: roomID,
                                      via: [],
                                      presentationAction: .share(payload),
                                      animated: animated)
            }
        // AGENT-PLATFORM (decision 111): the `.share` shape — the chats tab
        // asked which chat, and this is it.
        case .catalogTemplate(let templateID, let roomID?) where roomID == self.roomID:
            Task {
                await handleRoomRoute(roomID: roomID,
                                      via: [],
                                      presentationAction: .catalogTemplate(templateID),
                                      animated: animated)
            }
        case .catalogTemplate:
            break // AGENT-PLATFORM: without this room it is the chats tab's.
        case .roomAlias, .childRoomAlias, .eventOnRoomAlias, .childEventOnRoomAlias:
            break // These are converted to a room ID route one level above.
        // AGENT-PLATFORM (Brief 0083 L1b): no .accountProvisioningLink.
        case .authentication, .oAuthCallback, .inviteLink, .roomList, .userProfile, .call, .settings, .chatBackupSettings, .search, .aiConsentSettings, .phoneNumberSettings, .refusedCall: // AGENT-PLATFORM: .inviteLink (Brief 0073), .aiConsentSettings (decision 150)
            break // These routes can't be handled.
        case .approvalDetail, .publicProfile:
            break // AGENT-PLATFORM: handled by AgentsTabFlowCoordinator, not here.
        case .feedPost, .feedNotices:
            break // AGENT-PLATFORM: feed (Brief 0082): handled by FeedTabFlowCoordinator.
        case .transferOwnership(let roomID):
            guard self.roomID == roomID else { fatalError("Navigation route doesn't belong to this room flow.") }
            
            Task {
                if roomProxy == nil {
                    guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) else {
                        return
                    }
                    
                    await storeAndSubscribeToRoomProxy(roomProxy)
                }
                
                stateMachine.tryEvent(.presentTransferOwnershipScreen)
            }
        }
    }
    
    private func handleChildEventRoute(eventID: String, roomID: String, via: [String], animated: Bool) {
        if case .membersFlow = stateMachine.state, let membersFlowCoordinator {
            membersFlowCoordinator.handleAppRoute(.childEvent(eventID: eventID, roomID: roomID, via: via), animated: animated)
        } else if case .presentingChild = stateMachine.state, let childRoomFlowCoordinator {
            childRoomFlowCoordinator.handleAppRoute(.childEvent(eventID: eventID, roomID: roomID, via: via), animated: animated)
        } else if roomID != roomProxy.id {
            stateMachine.tryEvent(.startChildFlow(roomID: roomID, via: via, entryPoint: .eventID(eventID)), userInfo: EventUserInfo(animated: animated))
        } else {
            showLoadingIndicator(delay: .seconds(0.5))
            Task {
                defer { hideLoadingIndicator() }
                switch await roomProxy.loadOrFetchEventDetails(for: eventID) {
                case .success(let event):
                    if userSession.userSettings.app.threadsEnabled, let threadRootEventID = event.threadRootEventId() {
                        if case .thread(threadRootEventID: threadRootEventID, _) = stateMachine.state, let threadCoordinator = childThreadScreenCoordinators.last {
                            threadCoordinator.focusOnEvent(eventID: eventID)
                        } else {
                            // If we are showing the room timeline, we want to focus the thread root.
                            if childThreadScreenCoordinators.isEmpty {
                                roomScreenCoordinator?.focusOnEvent(.init(eventID: threadRootEventID, shouldSetPin: false))
                            }
                            stateMachine.tryEvent(.presentThread(threadRootEventID: threadRootEventID, focusEventID: eventID))
                        }
                    } else if !childThreadScreenCoordinators.isEmpty {
                        // If we are showing a child thread and we are navigating to a non threaded event
                        // of the same room, we want to push the room on top of the thread.
                        stateMachine.tryEvent(.startChildFlow(roomID: roomID, via: via, entryPoint: .eventID(eventID)), userInfo: EventUserInfo(animated: animated))
                    } else {
                        roomScreenCoordinator?.focusOnEvent(.init(eventID: eventID, shouldSetPin: false))
                    }
                case .failure:
                    showErrorIndicator()
                }
            }
        }
    }
    
    private func presentTransferOwnershipScreen() {
        let parameters = RoomChangeRolesScreenCoordinatorParameters(mode: .owner,
                                                                    roomProxy: roomProxy,
                                                                    mediaProvider: userSession.mediaProvider,
                                                                    userIndicatorController: flowParameters.userIndicatorController,
                                                                    analytics: flowParameters.analytics)
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = RoomChangeRolesScreenCoordinator(parameters: parameters)
        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .complete:
                navigationStackCoordinator.setSheetCoordinator(nil)
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissedTransferOwnershipScreen)
        }
    }
    
    private func handleRoomRoute(roomID: String, via: [String], presentationAction: PresentationAction? = nil, animated: Bool) async {
        guard roomID == self.roomID else { fatalError("Navigation route doesn't belong to this room flow.") }
        
        showLoadingIndicator(delay: .seconds(0.5))
        defer { hideLoadingIndicator() }
        
        guard let room = await userSession.clientProxy.roomForIdentifier(roomID) else {
            stateMachine.tryEvent(.presentJoinRoomScreen(via: via), userInfo: EventUserInfo(animated: animated))
            return
        }
        
        switch room {
        case .joined(let roomProxy):
            if roomProxy.infoPublisher.value.isSpace {
                switch await userSession.clientProxy.spaceService.spaceRoomList(spaceID: roomProxy.id) {
                case .success(let spaceRoomListProxy):
                    actionsSubject.send(.continueWithSpaceFlow(spaceRoomListProxy))
                case .failure:
                    showErrorIndicator()
                    stateMachine.tryEvent(.dismissFlow)
                }
            } else {
                await storeAndSubscribeToRoomProxy(roomProxy)
                
                guard case let .eventFocus(focusEvent) = presentationAction else {
                    // If is not a focus event just handle the presentation action directly in `presentRoom`
                    stateMachine.tryEvent(.presentRoom(presentationAction: presentationAction), userInfo: EventUserInfo(animated: animated))
                    return
                }
                
                // Otherwise check if the focussed event exists to handle a possible error or theaded event.
                switch await roomProxy.loadOrFetchEventDetails(for: focusEvent.eventID) {
                case .success(let event):
                    if userSession.userSettings.app.threadsEnabled, let threadRootEventID = event.threadRootEventId() {
                        stateMachine.tryEvent(.presentRoom(presentationAction: .thread(rootEventID: threadRootEventID,
                                                                                       focusEvent: .init(eventID: focusEvent.eventID,
                                                                                                         shouldSetPin: focusEvent.shouldSetPin))),
                                              userInfo: EventUserInfo(animated: animated))
                    } else {
                        stateMachine.tryEvent(.presentRoom(presentationAction: presentationAction), userInfo: EventUserInfo(animated: animated))
                    }
                case .failure:
                    showErrorIndicator()
                    stateMachine.tryEvent(.presentRoom(presentationAction: nil), userInfo: EventUserInfo(animated: animated))
                }
            }
        default:
            stateMachine.tryEvent(.presentJoinRoomScreen(via: via), userInfo: EventUserInfo(animated: animated))
        }
    }
    
    /// Returns to this room's timeline from a screen pushed over it, when `roomID` is this room. A room that is the
    /// stack's root is selected again by its route; a child flow's timeline is one of the stack's screens, so the
    /// screens above it go. Anything else isn't this flow's to show.
    /// - Returns: whether `roomID` is this room.
    func showTimeline(ifRoomID roomID: String) -> Bool {
        guard roomID == self.roomID else { return false }
        
        if isChildFlow, let roomScreenCoordinator {
            navigationStackCoordinator.pop(to: roomScreenCoordinator)
        } else {
            handleAppRoute(.room(roomID: roomID, via: []), animated: true)
        }
        return true
    }
    
    func clearRoute(animated: Bool) {
        guard stateMachine.state != .initial else {
            return
        }
        
        stateMachine.tryEvent(.dismissFlow, userInfo: EventUserInfo(animated: animated))
    }
    
    // MARK: - Private
    
    private func storeAndSubscribeToRoomProxy(_ roomProxy: JoinedRoomProxyProtocol) async {
        if let oldRoomProxy = self.roomProxy {
            if oldRoomProxy.id != roomProxy.id {
                fatalError("Trying to create different room proxies for the same flow coordinator")
            }
            
            MXLog.warning("Found an existing proxy, returning.")
            return
        }
        
        await roomProxy.subscribeForUpdates()
        
        // Make sure not to set this until after the subscription has succeeded, otherwise the
        // early return above could result in trying to access the room's timeline provider
        // before it has been set which triggers a fatal error.
        self.roomProxy = roomProxy
        
        // Subscribe to room info updates in order to detect rooms being left on other devices
        // and react accordingly by dismissing this flow coordinator.
        self.roomProxy.infoPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] info in
                guard let self else { return }
                
                if info.membership == .left || info.membership == .banned, stateMachine.state != .complete {
                    stateMachine.tryEvent(.dismissFlow)
                }
            }
            .store(in: &cancellables)
    }
    
    // swiftlint:disable:next function_body_length cyclomatic_complexity
    private func setupStateMachine() {
        addRouteMapping(stateMachine: stateMachine)
        
        stateMachine.addAnyHandler(.any => .any) { [weak self] context in
            guard let self else { return }
            
            let animated = (context.userInfo as? EventUserInfo)?.animated ?? true
            
            switch (context.fromState, context.event, context.toState) {
            // Room
                
            case (_, .presentRoom(let presentationAction), .room):
                Task {
                    await self.presentRoom(fromState: context.fromState,
                                           presentationAction: presentationAction,
                                           animated: animated)
                }
            case (_, .dismissFlow, .complete):
                dismissFlow(animated: animated)
                
            case (.room, .presentPinnedEventsTimeline, .pinnedEventsTimeline):
                startPinnedEventsTimelineFlow()
                
            // Thread List
                
            case (.roomDetails, .presentThreadList, .threadList): // AGENT-PLATFORM (Brief 0083, decision 344): only the details' row opens it.
                Task { await self.presentThreadList(animated: animated) }
                
            // Thread
                
            case (_, .presentThread(let threadRootEventID, let focusEventID), .thread):
                Task { await self.presentThread(threadRootEventID: threadRootEventID, focusEventID: focusEventID, animated: animated) }
                
            // Thread + Room
                
            case (_, .startSpaceFlow, .spaceFlow):
                guard let spaceRoomListProxy = (context.userInfo as? EventUserInfo)?.spaceRoomListProxy else {
                    fatalError("The space room list proxy is required to present a space.")
                }
                startSpaceFlow(spaceRoomListProxy: spaceRoomListProxy, animated: animated)
            case (.spaceFlow, .finishedSpaceFlow, _):
                spaceFlowCoordinator = nil
                
            case (_, .presentReportContent, .reportContent(let itemID, let senderID, _)):
                presentReportContent(for: itemID, from: senderID)
                
            case (_, .presentMediaUploadPicker, .mediaUploadPicker(let mode, let caption, _)):
                guard let timelineController = (context.userInfo as? EventUserInfo)?.timelineController else {
                    fatalError("Missing required TimelineController")
                }
                presentMediaUploadPickerWithMode(mode, caption: caption, timelineController: timelineController, animated: animated)
                
            case (_, .presentExpressionPicker, .expressionPicker(let selectedEmojis, _)):
                guard let userInfo = context.userInfo as? EventUserInfo,
                      let continuation = userInfo.expressionPickerContinuation else {
                    fatalError("Missing required emoji continuation")
                }
                presentExpressionPicker(mode: userInfo.expressionPickerMode ?? .reaction,
                                        selectedEmojis: selectedEmojis,
                                        expressionPickerContinuation: continuation,
                                        animated: animated)
                
            case (_, .presentMessageForwarding(let forwardingPayload), .messageForwarding):
                presentMessageForwarding(with: forwardingPayload)
                
            case (_, .presentMapNavigator(let mode), .mapNavigator):
                guard let timelineController = (context.userInfo as? EventUserInfo)?.timelineController else {
                    fatalError("Missing required TimelineController")
                }
                presentMapNavigator(interactionMode: mode, timelineController: timelineController, animated: animated)
                
            case (_, .presentPollForm(let mode), .pollForm):
                guard let timelineController = (context.userInfo as? EventUserInfo)?.timelineController else {
                    fatalError("Missing required TimelineController")
                }
                presentPollForm(mode: mode, timelineController: timelineController)
                
            case (_, .presentResolveSendFailure(let failure, let resolver), .resolveSendFailure): // AGENT-PLATFORM: § 5.87
                presentResolveSendFailure(failure: failure, resolver: resolver)
                
            // Room Details
                
            case (.initial, .presentRoomDetails, .roomDetails(let isRoot)),
                 (.room, .presentRoomDetails, .roomDetails(let isRoot)),
                 (.roomDetails, .presentRoomDetails, .roomDetails(let isRoot)):
                Task { await self.presentRoomDetails(isRoot: isRoot, animated: animated) }
                
            case (.roomDetails, .presentRoomDetailsEditScreen, .roomDetailsEditScreen):
                presentRoomDetailsEditScreen()
                
            case (.roomDetails, .presentNotificationSettingsScreen, .notificationSettings):
                presentNotificationSettingsScreen()
                
            case (.roomDetails, .presentPollsHistory, .pollsHistory):
                Task { await self.presentRoomPollsHistory(animated: animated) }
                
            case (.roomDetails, .presentImagePacks, .imagePacks):
                Task { await self.presentRoomImagePacks() }
            case (.imagePacks, .presentImagePackDetails(let pack), .imagePackDetails):
                presentImagePackDetails(pack)
                
            case (.roomDetails, .presentPinnedEventsTimeline, .pinnedEventsTimeline):
                startPinnedEventsTimelineFlow()
                
            case (.roomDetails, .presentRolesAndPermissionsScreen, .rolesAndPermissions):
                presentRolesAndPermissionsScreen()
            case (.rolesAndPermissions, .dismissRolesAndPermissionsScreen, .roomDetails):
                rolesAndPermissionsFlowCoordinator = nil
                
            case (.roomDetails, .presentMediaEventsTimeline, .mediaEventsTimeline):
                Task { await self.startMediaEventsTimelineFlow() }
                
            case (.roomDetails, .presentSecurityAndPrivacyScreen, .securityAndPrivacy):
                presentSecurityAndPrivacyScreen()
                
            case (.securityAndPrivacy, .presentManageAuthorizedSpacesScreen, .manageAuthorizedSpacesScreen):
                guard let selection = (context.userInfo as? EventUserInfo)?.authorizedSpacesSelection else {
                    fatalError("Missing required AuthorizedSpacesSelection")
                }
                presentManageAuthorizedSpacesScreen(selection: selection)
                
            case (.roomDetails, .presentReportRoomScreen, .reportRoom):
                presentReportRoom()
                
            // Join room
                
            case (_, .presentJoinRoomScreen(let via), .joinRoomScreen):
                presentJoinRoomScreen(via: via, animated: true)
            case (_, .dismissJoinRoomScreen, .complete):
                dismissFlow(animated: animated)
            case (_, .joinedSpace, .complete):
                guard let spaceRoomListProxy = (context.userInfo as? EventUserInfo)?.spaceRoomListProxy else {
                    fatalError("The space room list proxy is required to present a space.")
                }
                dismissFlow(animated: animated, continuingWith: spaceRoomListProxy)
                
            case (.joinRoomScreen, .presentDeclineAndBlockScreen(let userID), .declineAndBlockScreen):
                presentDeclineAndBlockScreen(userID: userID)
                
            // Other
                
            case (_, .startMembersFlow(let entryPoint), .membersFlow):
                startMembersFlow(entryPoint: entryPoint, animated: animated)
            case (.membersFlow, .stopMembersFlow, _):
                membersFlowCoordinator = nil
                
            case (_, .startAgentToolsFlow, .agentToolsFlow):
                startAgentToolsFlow(animated: animated)
            case (.agentToolsFlow, .stopAgentToolsFlow, _):
                agentToolsFlowCoordinator = nil
                
            case (_, .startAgentRowFlow(let row, let card), .agentRowFlow): // AGENT-PLATFORM (Brief 0083, question 359)
                startAgentRowFlow(row: row, card: card, animated: animated)
            case (.agentRowFlow, .stopAgentRowFlow, _):
                agentRowFlowCoordinator = nil
                
            case (_, .startChildFlow(let roomID, let via, let entryPoint), .presentingChild):
                startChildFlow(for: roomID, via: via, entryPoint: entryPoint)
            case (.presentingChild, .dismissChildFlow, _):
                childRoomFlowCoordinator = nil
                
            case (_, .presentKnockRequestsListScreen, .knockRequestsList):
                presentKnockRequestsList()
                
            case (.notificationSettings, .presentGlobalNotificationSettingsScreen, .globalNotificationSettings):
                presentGlobalNotificationSettingsScreen()
                
            case (.pollsHistory, .presentPollForm(let mode), .pollsHistoryForm):
                guard let timelineController = (context.userInfo as? EventUserInfo)?.timelineController else {
                    fatalError("Missing required TimelineController")
                }
                presentPollForm(mode: mode, timelineController: timelineController)
                
            case (_, .presentMediaUploadPreview, .mediaUploadPreview(let mediaURLs, let caption, _)):
                guard let timelineController = (context.userInfo as? EventUserInfo)?.timelineController else {
                    fatalError("Missing required TimelineController")
                }
                
                presentMediaUploadPreviewScreen(for: mediaURLs, caption: caption, timelineController: timelineController, animated: animated)
                
            case (_, .presentInviteUsersScreen(let flow), .inviteUsersScreen):
                presentInviteUsersScreen(flow: flow)
                
            case (_, .presentTransferOwnershipScreen, .transferOwnershipScreen):
                presentTransferOwnershipScreen()
                
            default:
                break
            }
        }
        
        stateMachine.addAnyHandler(.any => .any) { context in
            if let event = context.event {
                MXLog.info("Transitioning from `\(context.fromState)` to `\(context.toState)` with event `\(event)`")
            } else {
                MXLog.info("Transitioning from \(context.fromState)` to `\(context.toState)`")
            }
        }
        
        stateMachine.addErrorHandler { context in
            if context.fromState == context.toState {
                MXLog.error("Failed transition from equal states: \(context.fromState)")
            } else {
                fatalError("Failed transition with context: \(context)")
            }
        }
    }
    
    /// Updates the navigation stack so it displays the timeline for the given room
    /// - Parameters:
    ///   - fromState: The state that asked for the room presentation.
    ///   - presentationAction: The action that should happen after the room is presented
    ///   - animated: whether it should animate the transition
    private func presentRoom(fromState: State,
                             presentationAction: PresentationAction?,
                             animated: Bool) async {
        // If any sheets are presented dismiss them, rely on their dismissal callbacks to transition the state machine
        // through the correct states before presenting the room
        // AGENT-PLATFORM (1.0.5): a sheet a call leaves up stays too (the chats' recovery key, say): the room opens under it.
        if let sheet = navigationStackCoordinator.sheetCoordinator, !NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>.modalRefusesToBeClosedByACall(sheet) {
            navigationStackCoordinator.setSheetCoordinator(nil)
        }
        
        // Handle selecting the same room again
        if !isChildFlow {
            // First unwind the navigation stack
            navigationStackCoordinator.popToRoot(animated: animated)
            
            // And then decide if the room actually needs to be presented again
            switch fromState {
            case .initial, .roomDetails(isRoot: true), .joinRoomScreen:
                break
            case _ where roomScreenCoordinator == nil: // AGENT-PLATFORM (Brief 0083): a screen over details at the root.
                break
            default:
                // The room is already on the stack, no need to present it again
                
                switch presentationAction {
                case .eventFocus(let focusedEvent):
                    roomScreenCoordinator?.focusOnEvent(focusedEvent)
                case .share(.mediaFiles(_, _, let mediaFiles)):
                    stateMachine.tryEvent(.presentMediaUploadPreview(mediaURLs: mediaFiles.map(\.url), caption: nil),
                                          userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
                case .share(.text(_, _, let text)):
                    roomScreenCoordinator?.shareText(text)
                case .catalogTemplate(let templateID): // AGENT-PLATFORM (decision 111)
                    Task { await presentInteractivePostCatalogForLink(templateID: templateID) }
                case .thread(let rootEventID, let focusEvent):
                    if let focusEvent, let roomScreenCoordinator {
                        roomScreenCoordinator.focusOnEvent(.init(eventID: rootEventID, shouldSetPin: false))
                        // Since the root is not the message we want to show in the pinned banner, but the actual event
                        if focusEvent.shouldSetPin {
                            roomScreenCoordinator.setSelectedPin(eventID: focusEvent.eventID)
                        }
                    }
                    stateMachine.tryEvent(.presentThread(threadRootEventID: rootEventID, focusEventID: focusEvent?.eventID))
                case .none:
                    break
                }
                
                return
            }
        }
        
        // Flag the room as read on entering, the timeline will take care of the read receipts
        Task { await roomProxy.flagAsUnread(false) }
        
        flowParameters.analytics.trackViewRoom(isDM: roomProxy.infoPublisher.value.isDirect, isSpace: roomProxy.infoPublisher.value.isSpace)
        
        let coordinator = makeRoomScreenCoordinator(presentationAction: presentationAction, animated: animated)
        roomScreenCoordinator = coordinator
        
        if !isChildFlow {
            navigationStackCoordinator.setRootCoordinator(coordinator, animated: animated) { [weak self] in
                self?.stateMachine.tryEvent(.dismissFlow)
            }
        } else {
            if joinRoomScreenCoordinator != nil {
                navigationStackCoordinator.pop()
            }
            
            navigationStackCoordinator.push(coordinator, animated: animated) { [weak self] in
                self?.stateMachine.tryEvent(.dismissFlow)
            }
        }
        // AGENT-PLATFORM (1.0.4 low defect #30): a screen pushed over the room, a sheet or a full-screen cover covers it;
        // so do (defect #30's remainder) another tab and the call screen, as the split the stack lives in hears from its tab.
        chatOnTopObserver = ChatOnTopObserver(stack: navigationStackCoordinator,
                                              screen: coordinator,
                                              isShowing: { [weak navigationStackCoordinator] in
                                                  navigationStackCoordinator?.navigationSplitCoordinator?.isShowing() ?? true
                                              }, onChange: { [weak coordinator] isOnTop in
                                                  coordinator?.setChatOnTop(isOnTop)
                                              })
        
        switch presentationAction {
        case .share(.mediaFiles(_, _, let mediaFiles)):
            stateMachine.tryEvent(.presentMediaUploadPreview(mediaURLs: mediaFiles.map(\.url), caption: nil),
                                  userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
        case .thread(let rootEventID, let focusEvent):
            stateMachine.tryEvent(.presentThread(threadRootEventID: rootEventID, focusEventID: focusEvent?.eventID))
        case .catalogTemplate(let templateID): // AGENT-PLATFORM (decision 111)
            Task { await presentInteractivePostCatalogForLink(templateID: templateID) }
        case .share(.text), .eventFocus:
            break // These are both handled in the coordinator's init.
        case .none:
            break
        }
    }
    
    private func makeRoomScreenCoordinator(presentationAction: PresentationAction?, animated: Bool) -> RoomScreenCoordinator {
        let userID = userSession.clientProxy.userID
        let timelineItemFactory = RoomTimelineItemFactory(userID: userID,
                                                          attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                           permalinkBuilder: PermalinkBuilder(userSettings: userSession.userSettings)),
                                                          stateEventStringBuilder: RoomStateEventStringBuilder(userID: userID))
        let timelineController = flowParameters.timelineControllerFactory.buildTimelineController(roomProxy: roomProxy,
                                                                                                  initialFocussedEventID: presentationAction?.focusedEvent?.eventID,
                                                                                                  timelineItemFactory: timelineItemFactory,
                                                                                                  mediaProvider: userSession.mediaProvider)
        self.timelineController = timelineController
        
        let completionSuggestionService = CompletionSuggestionService(roomProxy: roomProxy,
                                                                      roomListPublisher: userSession.clientProxy.staticRoomSummaryProvider.roomListPublisher.eraseToAnyPublisher())
        let composerDraftService = ComposerDraftService(roomProxy: roomProxy,
                                                        timelineItemfactory: timelineItemFactory,
                                                        threadRootEventID: nil)
        
        let parameters = RoomScreenCoordinatorParameters(userSession: userSession,
                                                         roomProxy: roomProxy,
                                                         focussedEvent: presentationAction?.focusedEvent,
                                                         sharedText: presentationAction?.sharedText,
                                                         timelineController: timelineController,
                                                         mediaPlayerProvider: MediaPlayerProvider(),
                                                         emojiProvider: flowParameters.emojiProvider,
                                                         linkMetadataProvider: flowParameters.linkMetadataProvider,
                                                         completionSuggestionService: completionSuggestionService,
                                                         ongoingCallRoomIDPublisher: flowParameters.ongoingCallRoomIDPublisher, // AGENT-PLATFORM (Brief 0067)
                                                         appMediator: flowParameters.appMediator,
                                                         analytics: flowParameters.analytics,
                                                         composerDraftService: composerDraftService,
                                                         timelineControllerFactory: flowParameters.timelineControllerFactory,
                                                         userIndicatorController: flowParameters.userIndicatorController)
        
        let coordinator = RoomScreenCoordinator(parameters: parameters)
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .presentRoomDetails:
                    stateMachine.tryEvent(.presentRoomDetails)
                case .presentReportContent(let itemID, let senderID):
                    stateMachine.tryEvent(.presentReportContent(itemID: itemID,
                                                                senderID: senderID))
                case .presentMediaUploadPicker(let mode, let caption):
                    stateMachine.tryEvent(.presentMediaUploadPicker(mode: mode, caption: caption),
                                          userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
                case .presentMediaUploadPreviewScreen(let url, let caption):
                    stateMachine.tryEvent(.presentMediaUploadPreview(mediaURLs: url, caption: caption),
                                          userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
                case .presentExpressionPicker(let mode, let selectedEmojis, let continuation):
                    stateMachine.tryEvent(.presentExpressionPicker(selectedEmojis: selectedEmojis),
                                          userInfo: EventUserInfo(animated: animated, expressionPickerContinuation: continuation, expressionPickerMode: mode))
                case .presentLocationPicker:
                    stateMachine.tryEvent(.presentMapNavigator(interactionMode: .picker(shouldShowLiveLocationOption: true)),
                                          userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
                case .presentPollForm(let mode):
                    stateMachine.tryEvent(.presentPollForm(mode: mode),
                                          userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
                case .presentLocationViewer(let location):
                    stateMachine.tryEvent(.presentMapNavigator(interactionMode: .viewStatic(location)),
                                          userInfo: EventUserInfo(animated: animated,
                                                                  timelineController: timelineController))
                case .presentLiveLocationViewer(let sender, let initialLiveLocationShare):
                    stateMachine.tryEvent(.presentMapNavigator(interactionMode: .viewLive(sender: sender, initialLiveLocationShare: initialLiveLocationShare)),
                                          userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
                case .presentRoomMemberDetails(userID: let userID):
                    stateMachine.tryEvent(.startMembersFlow(entryPoint: .roomMember(userID: userID)))
                case .presentMessageForwarding(let forwardingPayload):
                    stateMachine.tryEvent(.presentMessageForwarding(forwardingPayload: forwardingPayload))
                case .presentCallScreen(let isVoiceCall):
                    actionsSubject.send(.presentCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
                case .presentAIConsentSettings: // AGENT-PLATFORM (decision 150)
                    actionsSubject.send(.presentAIConsentSettings)
                case .presentPinnedEventsTimeline:
                    stateMachine.tryEvent(.presentPinnedEventsTimeline)
                case .presentResolveSendFailure(failure: let failure, resolver: let resolver): // AGENT-PLATFORM: § 5.87
                    // A sheet that cannot be shown now (another is up) must
                    // still end the question, or a raw send waits for ever.
                    if !stateMachine.tryEvent(.presentResolveSendFailure(failure: failure,
                                                                         resolver: resolver)) {
                        resolver.notShown() // AGENT-PLATFORM (1.0.4): a failure the person is told, not «Not now»
                    }
                case .presentKnockRequestsList:
                    stateMachine.tryEvent(.presentKnockRequestsListScreen)
                case .presentThread(let threadRootEventID, let focussedEventID):
                    stateMachine.tryEvent(.presentThread(threadRootEventID: threadRootEventID, focusEventID: focussedEventID))
                case .presentRoom(let roomID, let via):
                    stateMachine.tryEvent(.startChildFlow(roomID: roomID,
                                                          via: via,
                                                          entryPoint: .room))
                case .presentAgentTools:
                    stateMachine.tryEvent(.startAgentToolsFlow)
                case .presentInteractivePostAgentPicker:
                    Task { await presentInteractivePostAgentPicker() }
                case .presentInteractivePostEditor(let eventID, let post, let title):
                    Task { await presentInteractivePostEditor(eventID: eventID, post: post, title: title) }
                case .presentSpiralMovesPausedReview(let paused): // AGENT-PLATFORM (1.0.4, SDK spiral.28)
                    presentSpiralMovesPausedReview(paused)
                }
            }
            .store(in: &cancellables)
        
        return coordinator
    }

    // MARK: - A post's paused moves (1.0.4, SDK spiral.28)

    /// AGENT-PLATFORM (1.0.4, SDK spiral.28; docs DESIGNS/posts-moves-simplified.md): «Review» on the banner for a post's
    /// refused move. A verified user's unsigned device or changed identity opens Element's resolve screen for whom it
    /// names, through the state machine as a draft's does, with nothing to resend; a review it can't show now leaves
    /// the banner up, the refusal still standing. This session unverified opens Element's identity confirmation. The
    /// banner goes once the screen does, however it went.
    func presentSpiralMovesPausedReview(_ paused: SpiralMovesPaused) {
        let hideBanner: () -> Void = { [weak self] in self?.roomScreenCoordinator?.hideSpiralMovesPaused() }
        switch paused {
        case .verifiedUser(let failure):
            let resolver = VerifiedUserSendFailureResolver.spiralMovesPaused(roomProxy: roomProxy, finished: hideBanner)
            if !stateMachine.tryEvent(.presentResolveSendFailure(failure: failure, resolver: resolver)) {
                MXLog.info("[SpiralApp] a review of a post's paused moves can't be shown now; the banner stays")
            }
        case .sessionNotVerified:
            presentSpiralIdentityConfirmation(finished: hideBanner)
        }
    }

    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): Element's identity confirmation, the chooser the first run shows (another
    /// device, the recovery key, or a reset), in a sheet over the room. Not session verification straight away
    /// (`.deviceInitiator`): a person with no other signed-in device would wait for ever. It offers «Close» where the
    /// first run offers «Sign out»: the room's flow has no sign-out. One at a time; it closes once this session is
    /// verified, however that came about.
    private func presentSpiralIdentityConfirmation(finished: @escaping () -> Void) {
        guard spiralIdentityReview == nil else { return }
        guard userSession.sessionSecurityStatePublisher.value.verificationState != .verified else {
            MXLog.info("[SpiralApp] this session was verified since the post's move was refused; nothing to review")
            finished()
            return
        }
        let review = SpiralIdentityReview()
        let coordinator = IdentityConfirmationScreenCoordinator(parameters: .init(userSession: userSession,
                                                                                  userSettings: userSession.userSettings,
                                                                                  canSignOut: false))
        coordinator.actionsPublisher.sink { [weak self, weak review] action in
            guard let self, let review else { return }
            switch action {
            case .otherDevice:
                pushSpiralSessionVerification(on: review)
            case .recoveryKey:
                pushSpiralRecoveryKey(on: review)
            case .reset(let hasConfirmationOptions):
                Task { await self.presentSpiralEncryptionReset(hasConfirmationOptions: hasConfirmationOptions, over: review) }
            case .skip, .close, .logoutWithoutConfirmation: // signing out isn't offered here (`canSignOut`)
                closeSpiralIdentityReview()
            }
        }
        .store(in: &review.cancellables)
        userSession.sessionSecurityStatePublisher
            .map(\.verificationState)
            .filter { $0 == .verified }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.closeSpiralIdentityReview() }
            .store(in: &review.cancellables)
        
        spiralIdentityReview = review
        review.stack.setRootCoordinator(coordinator)
        formOfTheChat = review.stack // AGENT-PLATFORM (1.0.5)
        navigationStackCoordinator.setSheetCoordinator(review.stack) { [weak self] in
            self?.spiralIdentityReview = nil
            finished()
        }
    }
    
    private func pushSpiralSessionVerification(on review: SpiralIdentityReview) {
        guard let controller = userSession.clientProxy.sessionVerificationController else {
            MXLog.error("[SpiralApp] no session verification controller")
            showErrorIndicator()
            return
        }
        let coordinator = SessionVerificationScreenCoordinator(parameters: .init(sessionVerificationControllerProxy: controller,
                                                                                 flow: .deviceInitiator,
                                                                                 userSession: userSession))
        coordinator.actions
            .sink { [weak self] action in
                switch action {
                case .done:
                    self?.closeSpiralIdentityReview()
                }
            }
            .store(in: &review.cancellables)
        review.stack.push(coordinator)
    }
    
    private func pushSpiralRecoveryKey(on review: SpiralIdentityReview) {
        let parameters = SecureBackupRecoveryKeyScreenCoordinatorParameters(secureBackupController: userSession.clientProxy.secureBackupController,
                                                                            userIndicatorController: flowParameters.userIndicatorController,
                                                                            isModallyPresented: false)
        let coordinator = userSession.userHooks.recoveryKeyScreenHook.makeCoordinator(parameters: parameters, isCheckingKey: false)
        coordinator.actions
            .sink { [weak self] action in
                switch action {
                case .complete:
                    self?.closeSpiralIdentityReview()
                }
            }
            .store(in: &review.cancellables)
        review.stack.push(coordinator)
    }
    
    /// Element's reset, over the chooser as on the first run; «Cancel» where the first run offers «Sign out».
    private func presentSpiralEncryptionReset(hasConfirmationOptions: Bool, over review: SpiralIdentityReview) async {
        let mode = await EncryptionResetScreenMode(hasConfirmationOptions: hasConfirmationOptions) { [weak self] in
            // A failure counts as having encrypted rooms, so the warning is never softer than it should be.
            guard let self, case let .success(hasEncryptedRooms) = await userSession.clientProxy.hasEncryptedRooms() else { return true }
            return hasEncryptedRooms
        }
        guard spiralIdentityReview === review else { return } // closed meanwhile
        let resetStack = NavigationStackCoordinator()
        let flow = EncryptionResetFlowCoordinator(parameters: .init(userSession: userSession,
                                                                    appMediator: flowParameters.appMediator,
                                                                    userIndicatorController: flowParameters.userIndicatorController,
                                                                    navigationStackCoordinator: resetStack,
                                                                    windowManger: flowParameters.windowManager,
                                                                    mode: mode,
                                                                    canSignOut: false))
        flow.actionsPublisher
            .sink { [weak self, weak review, weak resetStack] action in
                switch action {
                case .resetComplete:
                    self?.closeSpiralIdentityReview()
                case .cancel, .logoutWithoutConfirmation: // signing out isn't offered here (`canSignOut`)
                    // AGENT-PLATFORM (1.0.5): the reset's own sheet only, still up.
                    guard let review, let resetStack, review.stack.sheetCoordinator === resetStack else { return }
                    review.stack.setSheetCoordinator(nil)
                }
            }
            .store(in: &review.cancellables)
        review.resetFlow = flow
        flow.start()
        review.stack.setSheetCoordinator(resetStack) { [weak review] in
            review?.resetFlow = nil
        }
    }
    
    /// Takes the identity confirmation's sheet down, only while it is still the one up.
    private func closeSpiralIdentityReview() {
        guard let review = spiralIdentityReview, navigationStackCoordinator.sheetCoordinator === review.stack else { return }
        navigationStackCoordinator.setSheetCoordinator(nil)
    }
    
    /// AGENT-PLATFORM (1.0.5): takes `sheet` down, only while it is still the one up, as `closeSpiralIdentityReview`
    /// does: a report closes itself, never a sheet that replaced it.
    private func closeSheet(_ sheet: NavigationStackCoordinator?) {
        guard let sheet, navigationStackCoordinator.sheetCoordinator === sheet else { return }
        navigationStackCoordinator.setSheetCoordinator(nil)
    }

    // MARK: - Agent tools (Brief 0036 / ADR-0048)

    /// AGENT-PLATFORM: start the agent-tools flow — the owner's surface for
    /// arming / reading / disabling an agent's per-room tools, reached from the
    /// composer "+" Agent item and the in-chat active-tools banner. Modelled on
    /// `startMembersFlow`: a child flow coordinator owns the multi-screen
    /// navigation + its own state machine; this only creates, subscribes to,
    /// starts and retains it. On `.finished` the parent restores its previous
    /// state and refreshes the banner (tools may have changed).
    private func startAgentToolsFlow(animated: Bool) {
        // AGENT-PLATFORM: the Agents store is there with the service (platform sync, decision 289).
        guard let agentPlatformService = userSession.agentPlatformService, let agentsStore = userSession.agentsStore else {
            MXLog.warning("RoomFlowCoordinator: no AgentPlatformService configured — cannot start agent-tools flow")
            showErrorIndicator()
            stateMachine.tryEvent(.stopAgentToolsFlow)
            return
        }

        let flowCoordinator = AgentToolsFlowCoordinator(roomID: roomID,
                                                        roomProxy: roomProxy,
                                                        agentPlatformService: agentPlatformService,
                                                        agentsStore: agentsStore,
                                                        navigationStackCoordinator: navigationStackCoordinator,
                                                        flowParameters: flowParameters)

        flowCoordinator.actions.sink { [weak self] action in
            self?.handle(action)
        }
        .store(in: &cancellables)

        flowCoordinator.start(animated: animated)
        agentToolsFlowCoordinator = flowCoordinator
    }
    
    func handle(_ action: AgentToolsFlowCoordinatorAction) {
        switch action {
        case .finished:
            roomScreenCoordinator?.refreshAgentToolsBanner()
            stateMachine.tryEvent(.stopAgentToolsFlow)
        case .presentProfile(let userID):
            // The state goes back first: the dismissal's `.finished` finds it so.
            stateMachine.tryEvent(.stopAgentToolsFlow)
            stateMachine.tryEvent(.startMembersFlow(entryPoint: .roomMember(userID: userID)))
        }
    }

    // AGENT-PLATFORM (Brief 0083, question 359)
    private func startAgentRowFlow(row: AgentPageRow, card: AgentSpaceAgentCard, animated: Bool) {
        guard let flowCoordinator = AgentRowFlowCoordinator(row: row,
                                                            card: card,
                                                            navigationStackCoordinator: navigationStackCoordinator,
                                                            flowParameters: flowParameters,
                                                            showOriginRoom: { [weak self] in self?.showTimeline(ifRoomID: $0) ?? false }) else {
            MXLog.warning("RoomFlowCoordinator: no agent platform: cannot open an agent's row")
            showErrorIndicator()
            stateMachine.tryEvent(.stopAgentRowFlow)
            return
        }
        
        flowCoordinator.actionsPublisher.sink { [weak self, weak flowCoordinator] action in
            guard let self else { return }
            switch action {
            case .finished:
                // The row's Message to this very chat routes to the room, which moves the state on before its screens
                // are popped; the flow is let go there too rather than held for the rest of the room's life.
                if !stateMachine.tryEvent(.stopAgentRowFlow), agentRowFlowCoordinator === flowCoordinator {
                    agentRowFlowCoordinator = nil
                }
            case .presentCallScreen(let roomProxy, let isVoiceCall):
                actionsSubject.send(.presentCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
            case .presentAIConsentSettings:
                actionsSubject.send(.presentAIConsentSettings)
            case .presentAgentsTab: // AGENT-PLATFORM (question 412)
                actionsSubject.send(.presentAgentsTab)
            case .verifyUser(let userID):
                actionsSubject.send(.verifyUser(userID: userID))
            }
        }
        .store(in: &cancellables)
        
        flowCoordinator.start(animated: animated)
        agentRowFlowCoordinator = flowCoordinator
    }

    private func presentThreadList(animated: Bool) async {
        let coordinator = RoomThreadListScreenCoordinator(parameters: .init(threadListServiceProxy: roomProxy.threadListService(),
                                                                            mediaProvider: userSession.mediaProvider))
        
        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .presentThread(let threadRootEventID):
                stateMachine.tryEvent(.presentThread(threadRootEventID: threadRootEventID, focusEventID: nil))
            }
        }.store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator, animated: animated) { [weak self] in
            guard let self else { return }
            stateMachine.tryEvent(.dismissThreadList)
        }
    }
    
    private func presentThread(threadRootEventID: String, focusEventID: String?, animated: Bool) async {
        showLoadingIndicator()
        defer { hideLoadingIndicator() }
        
        let timelineItemFactory = RoomTimelineItemFactory(userID: userSession.clientProxy.userID,
                                                          attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                           permalinkBuilder: PermalinkBuilder(userSettings: userSession.userSettings)),
                                                          stateEventStringBuilder: RoomStateEventStringBuilder(userID: userSession.clientProxy.userID))
        
        guard case let .success(timelineController) = await flowParameters.timelineControllerFactory.buildThreadTimelineController(threadRootEventID: threadRootEventID,
                                                                                                                                   initialFocussedEventID: focusEventID,
                                                                                                                                   roomProxy: roomProxy,
                                                                                                                                   timelineItemFactory: timelineItemFactory,
                                                                                                                                   mediaProvider: userSession.mediaProvider) else {
            MXLog.error("Failed presenting media timeline")
            return
        }
        
        let completionSuggestionService = CompletionSuggestionService(roomProxy: roomProxy,
                                                                      roomListPublisher: userSession.clientProxy.staticRoomSummaryProvider.roomListPublisher.eraseToAnyPublisher())
        let composerDraftService = ComposerDraftService(roomProxy: roomProxy,
                                                        timelineItemfactory: timelineItemFactory,
                                                        threadRootEventID: threadRootEventID)
        
        let coordinator = ThreadTimelineScreenCoordinator(parameters: .init(userSession: userSession,
                                                                            roomProxy: roomProxy,
                                                                            focussedEventID: focusEventID,
                                                                            timelineController: timelineController,
                                                                            mediaPlayerProvider: MediaPlayerProvider(),
                                                                            emojiProvider: flowParameters.emojiProvider,
                                                                            linkMetadataProvider: flowParameters.linkMetadataProvider,
                                                                            completionSuggestionService: completionSuggestionService,
                                                                            appMediator: flowParameters.appMediator,
                                                                            analytics: flowParameters.analytics,
                                                                            composerDraftService: composerDraftService,
                                                                            timelineControllerFactory: flowParameters.timelineControllerFactory,
                                                                            userIndicatorController: flowParameters.userIndicatorController))
        
        coordinator.actions.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .presentReportContent(let itemID, let senderID):
                stateMachine.tryEvent(.presentReportContent(itemID: itemID, senderID: senderID))
            case .presentMediaUploadPicker(let mode, let caption):
                stateMachine.tryEvent(.presentMediaUploadPicker(mode: mode, caption: caption),
                                      userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
            case .presentMediaUploadPreviewScreen(let mediaURLs, let caption):
                stateMachine.tryEvent(.presentMediaUploadPreview(mediaURLs: mediaURLs, caption: caption),
                                      userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
            case .presentLocationPicker:
                stateMachine.tryEvent(.presentMapNavigator(interactionMode: .picker(shouldShowLiveLocationOption: false)),
                                      userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
            case .presentLiveLocationViewer(let sender, let initialLiveLocationShare):
                stateMachine.tryEvent(.presentMapNavigator(interactionMode: .viewLive(sender: sender, initialLiveLocationShare: initialLiveLocationShare)),
                                      userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
            case .presentPollForm(let mode):
                stateMachine.tryEvent(.presentPollForm(mode: mode),
                                      userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
            case .presentLocationViewer(let location):
                stateMachine.tryEvent(.presentMapNavigator(interactionMode: .viewStatic(location)),
                                      userInfo: EventUserInfo(animated: animated,
                                                              timelineController: timelineController))
            case .presentExpressionPicker(let mode, let selectedEmojis, let continuation):
                stateMachine.tryEvent(.presentExpressionPicker(selectedEmojis: selectedEmojis),
                                      userInfo: EventUserInfo(animated: animated, expressionPickerContinuation: continuation, expressionPickerMode: mode))
            case .presentRoomMemberDetails(let userID):
                stateMachine.tryEvent(.startMembersFlow(entryPoint: .roomMember(userID: userID)))
            case .presentMessageForwarding(let forwardingPayload):
                stateMachine.tryEvent(.presentMessageForwarding(forwardingPayload: forwardingPayload))
            case .presentResolveSendFailure(let failure, let resolver): // AGENT-PLATFORM: § 5.87
                if !stateMachine.tryEvent(.presentResolveSendFailure(failure: failure,
                                                                     resolver: resolver)) {
                    resolver.notShown() // AGENT-PLATFORM (1.0.4): a failure the person is told, not «Not now»
                }
            case .interactivePostPublished:
                // Published from an ordinary thread; the row's toast said so.
                break
            case .spiralMovesPaused(let paused): // AGENT-PLATFORM (1.0.4, SDK spiral.28): the room's banner says so.
                roomScreenCoordinator?.showSpiralMovesPaused(paused)
            }
        }
        .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator, animated: animated) { [weak self] in
            guard let self else { return }
            stateMachine.tryEvent(.dismissThread)
            childThreadScreenCoordinators.removeAll { $0 === coordinator }
        }
        
        childThreadScreenCoordinators.append(coordinator)
    }
    
    private func presentJoinRoomScreen(via: [String], animated: Bool) {
        let coordinator = JoinRoomScreenCoordinator(parameters: .init(source: .generic(roomID: roomID, via: via),
                                                                      userSession: userSession,
                                                                      userIndicatorController: flowParameters.userIndicatorController))
        
        joinRoomScreenCoordinator = coordinator
        
        coordinator.actionsPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .joined(.roomID(let roomID)):
                    Task { [weak self] in
                        guard let self else { return }
                        
                        // The join screen may advance on the server's word before the room has come down the sync.
                        userSession.clientProxy.roomsToAwait.insert(roomID)
                        hasAcceptedInvite = true // AGENT-PLATFORM (1.0.5, D11)
                        
                        if case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) {
                            if endsOnJoin {
                                // AGENT-PLATFORM (1.0.5, D11): a post's invite hands back to the flow that asked for it.
                                stateMachine.tryEvent(.dismissFlow, userInfo: EventUserInfo(animated: animated))
                            } else {
                                await storeAndSubscribeToRoomProxy(roomProxy)
                                stateMachine.tryEvent(.presentRoom(presentationAction: nil), userInfo: EventUserInfo(animated: animated))
                            }
                            
                            flowParameters.analytics.trackJoinedRoom(isDM: roomProxy.infoPublisher.value.isDirect,
                                                                     isSpace: roomProxy.infoPublisher.value.isSpace,
                                                                     activeMemberCount: UInt(roomProxy.infoPublisher.value.activeMembersCount))
                        } else {
                            stateMachine.tryEvent(.dismissFlow, userInfo: EventUserInfo(animated: animated))
                        }
                    }
                case .joined(.space(let spaceRoomListProxy)):
                    stateMachine.tryEvent(.joinedSpace, userInfo: EventUserInfo(animated: true, spaceRoomListProxy: spaceRoomListProxy))
                case .cancelled:
                    stateMachine.tryEvent(.dismissJoinRoomScreen)
                case .presentDeclineAndBlock(let userID):
                    stateMachine.tryEvent(.presentDeclineAndBlockScreen(userID: userID))
                }
            }
            .store(in: &cancellables)
        
        if !isChildFlow {
            navigationStackCoordinator.setRootCoordinator(coordinator, animated: animated) { [weak self] in
                if self?.stateMachine.state == .joinRoomScreen {
                    self?.stateMachine.tryEvent(.dismissJoinRoomScreen)
                }
            }
        } else {
            navigationStackCoordinator.push(coordinator, animated: animated) { [weak self] in
                if self?.stateMachine.state == .joinRoomScreen {
                    self?.stateMachine.tryEvent(.dismissJoinRoomScreen)
                }
            }
        }
    }
    
    private func dismissFlow(animated: Bool, continuingWith spaceRoomListProxy: SpaceRoomListProxyProtocol? = nil) {
        childRoomFlowCoordinator?.clearRoute(animated: animated)
        // AGENT-PLATFORM (1.0.5): left, banned, declined or turned into a space, the chat takes its form with it.
        closeSheet(formOfTheChat)
        
        if isChildFlow {
            // We don't support dismissing a child flow by itself, only the entire chain.
            MXLog.info("Leaving the rest of the navigation clean-up to the parent flow.")
            
            if joinRoomScreenCoordinator != nil {
                navigationStackCoordinator.pop()
            }
        } else {
            navigationStackCoordinator.popToRoot(animated: false)
            
            // Leave the root alone when it is about to be replaced by the space flow, otherwise when running on
            // iPhone the compact module diffs call the dismissal callback and we present a blank space flow 🙈
            if spaceRoomListProxy == nil {
                navigationStackCoordinator.setRootCoordinator(nil, animated: false)
                flowParameters.windowManager.closeSecondaryWindow(forType: .room(roomID: roomID))
            }
        }
        
        timelineController = nil
        
        if let spaceRoomListProxy {
            actionsSubject.send(.continueWithSpaceFlow(spaceRoomListProxy))
        } else {
            actionsSubject.send(.finished)
        }
    }
    
    private func presentRoomDetails(isRoot: Bool, animated: Bool) async {
        let params = RoomDetailsScreenCoordinatorParameters(roomProxy: roomProxy,
                                                            userSession: userSession,
                                                            analyticsService: flowParameters.analytics,
                                                            userIndicatorController: flowParameters.userIndicatorController,
                                                            notificationSettings: userSession.clientProxy.notificationSettings,
                                                            attributedStringBuilder: AttributedStringBuilder(mentionBuilder: PlainMentionBuilder(),
                                                                                                             permalinkBuilder: PermalinkBuilder(userSettings: userSession.userSettings),
                                                                                                             rendersEmoticonsAsImages: false))
        let coordinator = RoomDetailsScreenCoordinator(parameters: params)
        coordinator.actions.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .leftRoom:
                stateMachine.tryEvent(.dismissFlow)
            case .presentRoomMembersList:
                stateMachine.tryEvent(.startMembersFlow(entryPoint: .roomMembersList))
            case .presentAgents: // AGENT-PLATFORM (decision 192)
                stateMachine.tryEvent(.startAgentToolsFlow)
            case .presentRoomDetailsEditScreen:
                stateMachine.tryEvent(.presentRoomDetailsEditScreen)
            case .presentNotificationSettingsScreen:
                stateMachine.tryEvent(.presentNotificationSettingsScreen)
            case .presentInviteUsersScreen:
                stateMachine.tryEvent(.presentInviteUsersScreen(flow: .existingRoom))
            case .presentInviteToNewRoom(let mandatoryInvitee):
                stateMachine.tryEvent(.presentInviteUsersScreen(flow: .newRoom(mandatoryInvitee: mandatoryInvitee)))
            case .presentPollsHistory:
                stateMachine.tryEvent(.presentPollsHistory)
            case .presentImagePacks:
                stateMachine.tryEvent(.presentImagePacks)
            case .presentRolesAndPermissionsScreen:
                stateMachine.tryEvent(.presentRolesAndPermissionsScreen)
            case .presentCall(isVoiceCall: let isVoiceCall): // AGENT-PLATFORM (Brief 0067): the call starts in Spiral's flow, not in a per-account ElementCallService.
                actionsSubject.send(.presentCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
            case .presentPinnedEventsTimeline:
                stateMachine.tryEvent(.presentPinnedEventsTimeline)
            case .presentKnockingRequestsListScreen:
                stateMachine.tryEvent(.presentKnockRequestsListScreen)
            case .presentMediaEventsTimeline:
                stateMachine.tryEvent(.presentMediaEventsTimeline)
            case .presentThreadList: // AGENT-PLATFORM (Brief 0083, decision 344)
                stateMachine.tryEvent(.presentThreadList)
            case .presentAgentRow(let row, let card): // AGENT-PLATFORM (Brief 0083, question 359)
                stateMachine.tryEvent(.startAgentRowFlow(row: row, card: card))
            case .presentSecurityAndPrivacyScreen:
                stateMachine.tryEvent(.presentSecurityAndPrivacyScreen)
            case .presentRecipientDetails(let userID):
                stateMachine.tryEvent(.startMembersFlow(entryPoint: .roomMember(userID: userID)))
            case .presentReportRoomScreen:
                stateMachine.tryEvent(.presentReportRoomScreen)
            case .transferOwnership:
                stateMachine.tryEvent(.presentTransferOwnershipScreen)
            }
        }
        .store(in: &cancellables)
        
        if isRoot {
            navigationStackCoordinator.setRootCoordinator(coordinator, animated: animated) { [weak self] in
                guard let self else { return }
                if stateMachine.state != .room { // The root has been replaced by a room
                    stateMachine.tryEvent(.dismissFlow)
                }
            }
        } else {
            navigationStackCoordinator.push(coordinator, animated: animated) { [weak self] in
                guard let self else { return }
                if case .roomDetails = stateMachine.state {
                    stateMachine.tryEvent(.dismissRoomDetails)
                }
            }
        }
    }
    
    private func presentKnockRequestsList() {
        let parameters = KnockRequestsListScreenCoordinatorParameters(roomProxy: roomProxy,
                                                                      mediaProvider: userSession.mediaProvider,
                                                                      userIndicatorController: flowParameters.userIndicatorController)
        let coordinator = KnockRequestsListScreenCoordinator(parameters: parameters)
        
        navigationStackCoordinator.push(coordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissKnockRequestsListScreen)
        }
    }
    
    private func presentRoomDetailsEditScreen() {
        let stackCoordinator = NavigationStackCoordinator()
        
        let roomDetailsEditParameters = RoomDetailsEditScreenCoordinatorParameters(roomProxy: roomProxy,
                                                                                   userSession: userSession,
                                                                                   mediaUploadingPreprocessor: MediaUploadingPreprocessor(userSettings: userSession.userSettings),
                                                                                   navigationStackCoordinator: stackCoordinator,
                                                                                   appMediator: flowParameters.appMediator,
                                                                                   userIndicatorController: flowParameters.userIndicatorController)
        let roomDetailsEditCoordinator = RoomDetailsEditScreenCoordinator(parameters: roomDetailsEditParameters)
        
        roomDetailsEditCoordinator.actions.sink { [weak self] action in
            switch action {
            case .dismiss:
                self?.navigationStackCoordinator.setSheetCoordinator(nil)
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(roomDetailsEditCoordinator)
        
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissRoomDetailsEditScreen)
        }
    }
    
    // AGENT-PLATFORM (Brief 0066 step 6): "+" → Interactive post.
    //
    // Pick one of MY agents; in my DM with it, send the ROOT of a
    // generation thread — an ordinary text ("Interactive post for «X»")
    // carrying `com.spiral.interactive` OUTSIDE the text: the target room,
    // its name, its members. Then open that thread in a SHEET over this
    // room. The orchestrator recognises the key, not the prose: every
    // message in the thread goes straight to the generator, the draft
    // comes back into the thread with the target room on it, and
    // "Publish" on the draft's row posts it THERE and closes the sheet.
    // Like picking a video: choose, then send from where you were.
    private func presentInteractivePostAgentPicker() async {
        guard let agentPlatformService = userSession.agentPlatformService else {
            showErrorIndicator()
            return
        }

        let items: [AgentPickerItem]
        switch await InteractivePostAgentChoice(agentPlatformService.listMyPersonalAgents()) {
        case .agents(let agents):
            items = agents
        case .noAgents:
            flowParameters.userIndicatorController.submitIndicator(.init(id: "spiral-no-agents",
                                                                         type: .toast,
                                                                         title: UntranslatedL10n.screenRoomInteractivePostNoAgents))
            return
        case .readFailed:
            // AGENT-PLATFORM (agents-tab B11): a failed read is not "no agents"; «+» again retries.
            flowParameters.userIndicatorController.submitIndicator(.init(id: "spiral-no-agents",
                                                                         type: .toast,
                                                                         title: UntranslatedL10n.screenRoomInteractivePostAgentsFailure,
                                                                         icon: \.error))
            return
        }

        // A choice of one is not a choice: straight to the catalogue.
        if items.count == 1, let only = items.first {
            await presentInteractivePostCatalog(agents: [only])
            return
        }

        let coordinator = AgentPickerScreenCoordinator(parameters: .init(agents: items))

        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .selectAgent(let item):
                navigationStackCoordinator.setSheetCoordinator(nil)
                Task { await self.presentInteractivePostThread(with: item) }
            case .dismiss:
                navigationStackCoordinator.setSheetCoordinator(nil)
            }
        }
        .store(in: &cancellables)

        let stackCoordinator = NavigationStackCoordinator()
        stackCoordinator.setRootCoordinator(coordinator)
        presentInteractivePostSheetCoordinator(stackCoordinator)
    }

    /// Every Interactive Post sheet goes up through here: the room's own
    /// posts stop while it covers them, and start again when the last of our
    /// sheets is gone (§ 5.80). A sheet replaced by the next one (picker →
    /// thread) is torn down first, so the check waits a turn of the loop.
    private func presentInteractivePostSheetCoordinator(_ stackCoordinator: NavigationStackCoordinator) {
        roomScreenCoordinator?.setInteractivePostsCovered(true)
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.navigationStackCoordinator.sheetCoordinator == nil else { return }
                self.roomScreenCoordinator?.setInteractivePostsCovered(false)
                self.catalogueActions = nil
            }
        }
    }

    /// A catalogue link (decisions 111, 129): the catalogue on its template,
    /// for anyone. Browsing and Publish need no agent; the assistant's paths
    /// show only for someone who has one, and a failed read of the agents is
    /// not "no agents" — it only hides those paths. «+» keeps its own gate.
    private func presentInteractivePostCatalogForLink(templateID: String) async {
        let (agents, assistant) = await readAgentsForCatalogue()
        await presentInteractivePostCatalog(agents: agents, assistant: assistant, focusing: templateID)
    }

    /// The person's agents, and what the catalogue makes of them.
    private func readAgentsForCatalogue() async -> (agents: [AgentPickerItem], assistant: InteractivePostCatalogAssistant) {
        switch await userSession.agentPlatformService?.listMyPersonalAgents() {
        case .success(let view):
            let agents = view.agents.map { AgentPickerItem(agentID: $0.id, matrixUserID: $0.matrixUserID, displayName: $0.displayName, activeToolCount: 0) }
            let assistant: InteractivePostCatalogAssistant = if !agents.isEmpty {
                .available
            } else if view.provisioningStatus == .inProgress {
                .settingUp
            } else {
                .none
            }
            return (agents, assistant)
        case .failure(let error):
            MXLog.error("[SpiralApp] catalogue link without the agents: \(error)")
            return ([], .unknown)
        case nil:
            return ([], .unknown)
        }
    }

    /// The DM with each agent, where its generation threads are.
    private func directMessages(with agents: [AgentPickerItem]) async -> [JoinedRoomProxyProtocol] {
        let clientProxy = userSession.clientProxy
        var dms: [JoinedRoomProxyProtocol] = []
        for agent in agents {
            if case .success(let existing?) = clientProxy.directRoomForUserID(agent.matrixUserID),
               case .joined(let dm) = await clientProxy.roomForIdentifier(existing) {
                dms.append(dm)
            }
        }
        return dms
    }

    /// The catalogue: describe a new one, or pick one of yours — a
    /// generation thread in the DM with an agent — to change it or to
    /// publish it HERE, in the room it was opened in (§ 5.56). «+» opens it
    /// with its one agent; a catalogue link with all of them, or none.
    private func presentInteractivePostCatalog(agents: [AgentPickerItem],
                                               assistant: InteractivePostCatalogAssistant = .available,
                                               focusing templateID: String? = nil) async {
        // Read again in place by Retry, so every path below takes what is known now.
        let known = await CatalogueAgents(agents: agents, dms: directMessages(with: agents))

        let roomName = roomProxy.infoPublisher.value.displayName ?? roomProxy.id
        let room: JoinedRoomProxyProtocol = roomProxy
        let mediaProvider = userSession.mediaProvider
        let appSettings = userSession.userSettings.app
        // AGENT-PLATFORM (1.0.4): the catalogue's people by «People»'s rule (`SpiralAppPostSession.people`).
        let coordinator = InteractivePostCatalogScreenCoordinator(parameters: .init(roomName: roomName,
                                                                                    catalogURL: appSettings.interactiveCatalogURL,
                                                                                    dms: known.dms,
                                                                                    ownUserID: roomProxy.ownUserID,
                                                                                    initialTemplateID: templateID,
                                                                                    assistant: assistant,
                                                                                    hasSeenIntroduction: appSettings.hasSeenInteractivePostIntroduction,
                                                                                    introductionSeen: { appSettings.hasSeenInteractivePostIntroduction = true },
                                                                                    countPeople: {
                                                                                        await room.members().map { SpiralAppPostSession.people(in: $0, ownUserID: room.ownUserID).count }
                                                                                    },
                                                                                    people: SpiralAppPreviewPeople(mediaProvider: mediaProvider) { room }))
        let stackCoordinator = NavigationStackCoordinator()
        // Only ✕ closes it (question 412): a swipe down inside a post being tried closed the whole catalogue.
        stackCoordinator.isInteractiveDismissDisabled = true
        // Held alone, not with `cancellables`: it holds the screen, and the
        // pictures of what ran go with the sheet rather than with the room.
        catalogueActions = coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            switch action {
            // A thread opens ON the catalogue, not instead of it: «back» then
            // returns to the catalogue, as it did not when the catalogue was
            // closed first and the thread opened as its own sheet (operator,
            // 2026-09-25; § 5.61). Publishing closes the whole sheet.
            case .startNew(let description):
                chooseAgent(from: known.agents, onto: stackCoordinator) { [weak self] agent in
                    Task { await self?.presentInteractivePostThread(with: agent, describing: description, onto: stackCoordinator) }
                }
            case .openThread(let thread):
                // AGENT-PLATFORM (1.0.4): no spinner covers «Yours», so a second tap while a thread opens is dropped:
                // it pushed the thread twice, over one DM proxy whose timeline was still being built.
                guard !known.isOpeningThread,
                      let dm = known.dms.first(where: { $0.id == thread.dmRoomID }) else { return }
                known.isOpeningThread = true
                let here = SpiralPublishRoom(id: roomProxy.id, name: roomName)
                Task {
                    defer { known.isOpeningThread = false }
                    await self.presentInteractivePostSheet(dm: dm,
                                                           threadRootEventID: thread.id,
                                                           targetRoomName: roomName,
                                                           publishRoom: here,
                                                           onto: stackCoordinator)
                }
            case .publishTemplate(let template):
                navigationStackCoordinator.setSheetCoordinator(nil)
                Task { await self.publishInteractiveTemplate(template, roomName: roomName) }
            case .changeTemplate(let template):
                chooseAgent(from: known.agents, onto: stackCoordinator) { [weak self] agent in
                    Task {
                        guard let self, let seed = await self.seed(of: template) else { return }
                        await self.presentInteractivePostThread(with: agent, seed: seed, onto: stackCoordinator)
                    }
                }
            case .showAgents:
                // The person's assistant appears on the Agents tab: the server sets it up, nothing in the app makes
                // one, so there is no "created" to come back here on (question 412).
                navigationStackCoordinator.setSheetCoordinator(nil)
                actionsSubject.send(.presentAgentsTab)
            case .retryAgents:
                // Only a link's catalogue can fail to read the agents (decision 129). It reads them again where it
                // is: closed for the read, the room showed bare and a sheet or a call in the gap was covered (B15).
                Task {
                    let (agents, assistant) = await self.readAgentsForCatalogue()
                    known.agents = agents
                    known.dms = await self.directMessages(with: agents)
                    coordinator.agentsRead(assistant, dms: known.dms)
                }
            case .showPost:
                stackCoordinator.push(coordinator.postCoordinator())
            case .showYours:
                stackCoordinator.push(coordinator.yoursCoordinator())
            case .cancel:
                navigationStackCoordinator.setSheetCoordinator(nil)
            }
        }
        
        // Not `coordinator.start()` here: `setRootCoordinator` starts it, and
        // started twice it subscribed twice, so every action ran twice — the
        // thread was pushed two deep and «back» took two taps (§ 5.63).
        stackCoordinator.setRootCoordinator(coordinator)
        presentInteractivePostSheetCoordinator(stackCoordinator)
    }

    /// The agent an assistant path of the catalogue runs with: the one, or —
    /// only once that path is chosen — the one picked on the catalogue's
    /// stack (decision 129: a ready template is shown before any question).
    private func chooseAgent(from agents: [AgentPickerItem],
                             onto stack: NavigationStackCoordinator,
                             then continuation: @escaping (AgentPickerItem) -> Void) {
        if agents.count == 1, let only = agents.first {
            continuation(only)
            return
        }
        guard !agents.isEmpty else { return } // The catalogue shows no assistant path then.

        // Back to the screen the picker was pushed from: the post page, Yours, or the catalogue.
        guard let below = stack.stackCoordinators.last ?? stack.rootCoordinator else { return }
        let picker = AgentPickerScreenCoordinator(parameters: .init(agents: agents))
        picker.actionsPublisher.sink { [weak stack] action in
            stack?.pop(to: below, animated: false)
            if case .selectAgent(let agent) = action {
                continuation(agent)
            }
        }
        .store(in: &cancellables)
        stack.push(picker)
    }

    /// The root's content, written by Rust (`spiralPostRequestContent`, P3b): `body` for any client, the
    /// request for ours — with the app's language, which the thread speaks when the owner's words do not
    /// say («Уно, играем до 500 очков» has no letter only Russian has, and was answered in Ukrainian; § 5.60).
    /// Nil for a blank target.
    static func interactivePostRequestContent(targetRoomID: String,
                                              targetRoomName: String,
                                              members: [(userID: String, name: String)],
                                              language: String = SpiralAppMount.appLanguage,
                                              ownUserID: String) -> String? {
        spiralPostRequestContent(body: UntranslatedL10n.screenRoomInteractivePostRequestBody(targetRoomName),
                                 targetRoomId: targetRoomID,
                                 targetRoomName: targetRoomName,
                                 members: members.map { SpiralRequestMember(userId: $0.userID, name: $0.name) },
                                 language: language,
                                 ownUserId: ownUserID)
    }

    /// The owner's agents, for «Change» on a published post; none without the agent platform. Nil when the read failed:
    /// that is no answer, never "no agents".
    private func readPersonalAgents() async -> [AgentPickerItem]? {
        guard let service = userSession.agentPlatformService else { return [] }
        switch await service.listMyPersonalAgents() {
        case .success(let view):
            return view.agents.map { AgentPickerItem(agentID: $0.id, matrixUserID: $0.matrixUserID, displayName: $0.displayName, activeToolCount: 0) }
        case .failure(let error):
            MXLog.error("[SpiralApp] the agents couldn't be read to change a post: \(error)")
            return nil
        }
    }

    /// The person's agent DMs as their agents' read models give them: the ones the store holds, the rest read now.
    private func readAgentDMs(of agents: [AgentPickerItem]) async -> [SpiralPostAgentDm]? {
        guard let service = userSession.agentPlatformService else { return [] }
        let store = userSession.agentsStore
        return await SpiralAppPostOrigin.agentDMs(of: agents,
                                                  held: { store?.values[.agent(agentID: $0)]?.agent?.readModel },
                                                  read: { await service.fetchAgentReadModel(agentID: $0) })
    }

    /// Code a thread starts from, instead of words (§ 5.56).
    struct InteractiveSeed {
        let title: String
        let aspect: String
        let source: String
        /// What the agent asks beside Draft v1, when the template needs it.
        var asks: String?
    }

    private func seed(of template: SpiralCatalogItem) async -> InteractiveSeed? {
        showLoadingIndicator()
        defer { hideLoadingIndicator() }
        guard let source = await SpiralAppCatalog.source(of: template, from: flowParameters.userSession.userSettings.app.interactiveCatalogURL) else {
            showErrorIndicator()
            return nil
        }
        return InteractiveSeed(title: template.title,
                               aspect: template.aspect,
                               source: source,
                               asks: template.ask)
    }

    /// A catalogue template into this room, as is: no agent, no model (§ 5.56).
    private func publishInteractiveTemplate(_ template: SpiralCatalogItem, roomName: String) async {
        showLoadingIndicator()
        defer { hideLoadingIndicator() }
        guard let files = await SpiralAppCatalog.files(of: template, from: flowParameters.userSession.userSettings.app.interactiveCatalogURL) else {
            showErrorIndicator()
            return
        }
        let room: JoinedRoomProxyProtocol = roomProxy
        let published = await SpiralAppPublisher.publish(template: files.manifestJSON,
                                                         source: files.module,
                                                         title: template.title,
                                                         into: room,
                                                         clientProxy: userSession.clientProxy) { raw in
            await self.sendRaw(raw, into: room, over: self.navigationStackCoordinator)
        }
        switch published {
        case .success(let eventID):
            MXLog.info("[SpiralApp] published template \(template.id) into \(roomProxy.id) as \(eventID)")
            flowParameters.userIndicatorController.submitIndicator(.init(id: "spiral-published-into",
                                                                         type: .toast,
                                                                         title: UntranslatedL10n.screenRoomInteractiveDraftPublishedInto(roomName)))
            // The post lands at the bottom of the chat, as a sent message
            // does (§ 5.84); the sheet is already gone.
            roomScreenCoordinator?.scrollToBottom()
        case .failure(.notNow):
            break // The user said «not now» on the resolve sheet (§ 5.87).
        case .failure(.tooLarge):
            // AGENT-PLATFORM (1.0.4): refused before upload, as on Android.
            flowParameters.userIndicatorController.submitIndicator(.init(id: "spiral-publish-too-large",
                                                                         type: .toast,
                                                                         title: SpiralAppPublisher.tooLargeMessage))
        case .failure(.contentRefused(let refusal)):
            // AGENT-PLATFORM (1.0.4, post budget): Rust refused the content; nothing was sent.
            // AGENT-PLATFORM (1.0.5): «too large» only for `TooLarge`; `NotAPost` is a bug, logged, the ordinary error.
            flowParameters.userIndicatorController.submitIndicator(.init(id: refusal == .TooLarge ? "spiral-publish-too-large" : "spiral-publish-refused",
                                                                         type: .toast,
                                                                         title: SpiralAppPublisher.message(for: refusal)))
        case .failure(let error):
            MXLog.error("[SpiralApp] publishing template \(template.id) failed: \(error)")
            showErrorIndicator()
        }
    }

    /// `description`: what to make, in the person's words — what they searched the catalogue
    /// for and didn't find (question 412). It opens the thread as their first message.
    private func presentInteractivePostThread(with agent: AgentPickerItem,
                                              describing description: String? = nil,
                                              seed: InteractiveSeed? = nil,
                                              live: SpiralLivePost? = nil,
                                              onto stack: NavigationStackCoordinator? = nil) async {
        // AGENT-PLATFORM (1.0.4, SDK spiral.29): a seed that can't go sends nothing, not even the DM or the thread's
        // root: a seed over the encrypted budget was refused by the server after its root went, an orphan each time.
        // AGENT-PLATFORM (1.0.5, large posts): its code is packed here, for its file (`spiralPostSeedPack`).
        var packedSeed: SpiralPackedSeed?
        if let seed {
            switch Self.packSeed(seed) {
            case .success(let packed):
                packedSeed = packed
            case .failure(let refusal):
                flowParameters.userIndicatorController.submitIndicator(.init(id: "spiral-seed-refused", type: .toast, title: refusal.message))
                return
            }
        }
        let request = PostThreadRequest(description: description, seed: seed, packedSeed: packedSeed, live: live)

        showLoadingIndicator()
        defer { hideLoadingIndicator() }

        // AGENT-PLATFORM (1.0.4): the picker's agents are the person's own (`listMyPersonalAgents`), so their DM opens by
        // Message's rule and the app makes none: a DM invite not yet accepted got a second DM, outside the owner DM. An
        // invite opens for the stock Accept (ADR-0017), and nothing is sent.
        // The session builds the store whenever it has the service (`UserSession.init`), so only a session without the
        // platform, which offers no agents to pick, meets this guard.
        guard let store = userSession.agentsStore, let service = userSession.agentPlatformService else {
            showErrorIndicator()
            return
        }
        let dm: JoinedRoomProxyProtocol
        switch await OwnAgentDM.postThreadDM(agentID: agent.agentID, matrixUserID: agent.matrixUserID, store: store, service: service,
                                             clientProxy: userSession.clientProxy, userIndicatorController: flowParameters.userIndicatorController) {
        case .write(let joined):
            dm = joined
        case .invite(let roomID):
            // AGENT-PLATFORM (1.0.5, D11): nothing is sent until the person accepts; the request waits for the invite's
            // flow to end, and goes on into its thread only if the DM is joined then (`continuePostThreadAfterInvite`).
            // No «make the post again» toast: the accept itself carries on (Android the same).
            postThreadAfterInvite = PostThreadAfterInvite(dmRoomID: roomID, request: request)
            navigationStackCoordinator.setSheetCoordinator(nil)
            stateMachine.tryEvent(.startChildFlow(roomID: roomID, via: [], entryPoint: .room))
            return
        case .nothing:
            return
        case .failed:
            showErrorIndicator()
            return
        }

        await startInteractivePostThread(request, in: dm, onto: stack)
    }

    /// What a post's thread is started with, once its agent's DM is known to be written to.
    struct PostThreadRequest {
        let description: String?
        let seed: InteractiveSeed?
        let packedSeed: SpiralPackedSeed?
        let live: SpiralLivePost?
    }

    /// AGENT-PLATFORM (1.0.5, D11): a request waiting on the person's accept of its agent's DM invite.
    struct PostThreadAfterInvite {
        let dmRoomID: String
        let request: PostThreadRequest
    }

    /// AGENT-PLATFORM (1.0.5, D11, operator 2026-12-21: «Одразу в потік»): the invite's flow has ended. Accepted, the
    /// request goes on into its thread as if the DM had been joined all along, and a DM that doesn't come down the sync
    /// says the error rather than dropping the request unseen; left, or an accept that failed, nothing is sent, as before.
    private func continuePostThreadAfterInvite(of roomID: String, accepted: Bool) {
        guard let pending = postThreadAfterInvite, pending.dmRoomID == roomID else { return }
        postThreadAfterInvite = nil
        guard accepted else {
            MXLog.info("[SpiralApp] the agent's DM \(roomID) was left without an accept; the post's request isn't sent")
            return
        }
        Task {
            showLoadingIndicator()
            defer { hideLoadingIndicator() }
            // The child's wait for the sync may have run out on a slow link: one more, as after any join.
            userSession.clientProxy.roomsToAwait.insert(roomID)
            guard case .joined(let dm) = await userSession.clientProxy.roomForIdentifier(roomID) else {
                MXLog.error("[SpiralApp] the agent's DM \(roomID) was accepted but isn't joined on the device; the post's request isn't sent")
                showErrorIndicator()
                return
            }
            await startInteractivePostThread(pending.request, in: dm, onto: nil)
        }
    }

    private func startInteractivePostThread(_ request: PostThreadRequest, in dm: JoinedRoomProxyProtocol, onto stack: NavigationStackCoordinator?) async {
        let (description, seed, live) = (request.description, request.seed, request.live)

        // Members, not messages — the chat's text stays on the phone. And
        // people, not the agent: it is who the post is for (§ 5.64).
        // AGENT-PLATFORM (1.0.5): read before the seed's upload, so a roster that can't be read leaves no file behind.
        guard let members = await requestMembers() else {
            showErrorIndicator()
            return
        }

        // AGENT-PLATFORM (1.0.5, large posts): the seed's code goes up as an encrypted file once the DM is known to be
        // written to (an invite above uploads nothing) and before anything is sent (1.0.4's rule), and the file is
        // checked then too: a stop here leaves a file nobody names, never a root or a root without its seed.
        var seedFile: SeedFile?
        if let packedSeed = request.packedSeed {
            guard let file = await uploadSeed(packedSeed) else {
                flowParameters.userIndicatorController.submitIndicator(.init(id: "spiral-seed-refused", type: .toast,
                                                                             title: UntranslatedL10n.screenRoomInteractivePostCodeNotSent))
                return
            }
            seedFile = file
        }

        let roomName = roomProxy.infoPublisher.value.displayName ?? roomProxy.id

        guard let json = Self.interactivePostRequestContent(targetRoomID: roomProxy.id, targetRoomName: roomName,
                                                            members: members, ownUserID: roomProxy.ownUserID) else {
            showErrorIndicator()
            return
        }

        let rootEventID: String
        switch await sendRaw(json, into: dm, over: stack ?? navigationStackCoordinator) {
        case .sent(let eventID):
            rootEventID = eventID
        case .notNow:
            return // The user said «not now» on the resolve sheet (§ 5.87).
        case .failed:
            showErrorIndicator()
            return
        }

        // The live post first, then the code: a seed the agent has to repair
        // is then repaired knowing the post has been played (§ 5.55).
        let marker = live.flatMap { live in
            live.markerContent(action: "editing",
                               body: UntranslatedL10n.screenRoomInteractivePostMarkerEditing(seed?.title ?? "", live.roomName),
                               threadRootEventID: rootEventID)
        }
        let seedContent = seed.flatMap { seed in seedFile.flatMap { Self.seedContent(seed, file: $0, threadRootEventID: rootEventID) } }
        let post = [marker, seedContent].compactMap(\.self)
        let words = description.flatMap { Self.descriptionContent($0, threadRootEventID: rootEventID) }
        // A thread missing its code or the person's words would wait for nothing: say which, and what to do.
        let isPostSent = await Self.isThreadPostSent(sent: Self.sendThreadOpeners(post, into: dm), seed: seed, seedContent: seedContent)
        let isWordsSent = await Self.sendThreadOpeners(words.map { [$0] } ?? [], into: dm)
        if let notice = Self.threadOpenerNotice(isPostSent: isPostSent, isWordsSent: isWordsSent) {
            flowParameters.userIndicatorController.submitIndicator(.init(title: notice))
        }

        await presentInteractivePostSheet(dm: dm, threadRootEventID: rootEventID, targetRoomName: roomName, onto: stack)
    }

    /// The room's people as a thread's root names them («People»'s rule, as the post's own roster). Nil when the server's
    /// roster couldn't be read and the one in hand has no one but the person: a root naming only them would make a post
    /// for the wrong people (as Android's `requestMembers`).
    private func requestMembers() async -> [(userID: String, name: String)]? {
        let read = await roomProxy.updateMembers()
        let people = SpiralAppPostSession.people(in: roomProxy.membersPublisher.value, ownUserID: roomProxy.ownUserID)
        if case .failure(let error) = read, people.count <= 1 {
            MXLog.error("[SpiralApp] the room's people couldn't be read for a thread's root: \(error)")
            return nil
        }
        return people.map { (userID: $0.userID, name: $0.disambiguatedDisplayName ?? $0.displayName ?? $0.userID) }
    }

    /// Why a seed can't go, before anything is sent.
    enum SeedRefusal: Error, Equatable {
        /// Past what fits the agent's thread: its code (`SourceTooLarge`) or its words (`TooLarge`).
        case tooLarge
        /// No code, or anything else Rust refuses.
        case notSent

        /// What the person is told. No code is the line a seed refused after its root said: the post didn't reach the agent.
        var message: String {
            switch self {
            case .tooLarge: UntranslatedL10n.screenRoomInteractivePostChangeTooLarge
            case .notSent: UntranslatedL10n.screenRoomInteractivePostCodeNotSent
            }
        }
    }

    /// The seed's code uploaded, and the server it is on: what its content names.
    struct SeedFile: Equatable {
        let sha256: String
        let fileJSON: String
        let ownServer: String
    }

    /// AGENT-PLATFORM (1.0.5, large posts): `seed`'s code packed for its file (`spiralPostSeedPack`), once Rust will
    /// write a seed of its words on any root (`spiralPostSeedCheck`, asked with the values `seedContent` writes);
    /// before anything is uploaded or sent.
    static func packSeed(_ seed: InteractiveSeed) -> Result<SpiralPackedSeed, SeedRefusal> {
        do {
            let packed = try spiralPostSeedPack(source: seed.source)
            try spiralPostSeedCheck(body: seedBody(seed), title: seed.title, aspect: seed.aspect, asks: seed.asks)
            return .success(packed)
        } catch SpiralSeedRefusal.SourceTooLarge(let byteCount) {
            MXLog.error("[SpiralApp] the thread's code is \(byteCount) bytes, past what a seed carries; nothing was sent")
            return .failure(.tooLarge)
        } catch SpiralSeedRefusal.TooLarge {
            MXLog.error("[SpiralApp] the thread's seed is over the encrypted budget; nothing was sent")
            return .failure(.tooLarge)
        } catch {
            MXLog.error("[SpiralApp] the thread's code was refused before sending: \(error)")
            return .failure(.notSent)
        }
    }

    /// AGENT-PLATFORM (1.0.5, large posts): the seed's packed code uploaded as an encrypted file, the way a post's is,
    /// and checked as the seed will name it (`spiralPostSeedFileCheck`, on the user ID's server). Nil when it didn't go.
    private func uploadSeed(_ packed: SpiralPackedSeed) async -> SeedFile? {
        guard let ownServer = userSession.clientProxy.userIDServerName else {
            MXLog.error("[SpiralApp] the seed's file has no server to name")
            return nil
        }
        guard case .success(let upload) = await SpiralAppPublisher.upload(packed.packed, clientProxy: userSession.clientProxy) else {
            MXLog.error("[SpiralApp] the seed's file didn't upload; nothing was sent")
            return nil
        }
        return Self.seedFile(sha256: packed.sha256, fileJSON: upload.fileJson, ownServer: ownServer)
    }

    /// The upload's file as a seed names it, once Rust takes it (`spiralPostSeedFileCheck`); nil when it doesn't.
    static func seedFile(sha256: String, fileJSON: String, ownServer: String) -> SeedFile? {
        do {
            try spiralPostSeedFileCheck(fileJson: fileJSON, ownServer: ownServer)
            return SeedFile(sha256: sha256, fileJSON: fileJSON, ownServer: ownServer)
        } catch {
            MXLog.error("[SpiralApp] the seed's file was refused: \(error); nothing was sent")
            return nil
        }
    }

    /// Whether the post's openers went: every one sent, and the seed asked for was written. Rust refuses a seed with no
    /// code or past its encrypted budget, `MAX_POST_CONTENT_BYTES` (`spiralPostSeedContent`); `packSeed` asked
    /// that before the root went, so here it is code that didn't go, as a failed send is.
    static func isThreadPostSent(sent: Bool, seed: InteractiveSeed?, seedContent: String?) -> Bool {
        if seed != nil, seedContent == nil {
            MXLog.error("[SpiralApp] the thread's code was refused before sending")
            return false
        }
        return sent
    }

    /// What the person is told when part of a thread's opening didn't go: the post (its code or the live post's marker)
    /// can only be started again from the post; their words can be typed again in the thread. Nil when all went.
    static func threadOpenerNotice(isPostSent: Bool, isWordsSent: Bool) -> String? {
        if !isPostSent {
            UntranslatedL10n.screenRoomInteractivePostCodeNotSent
        } else if !isWordsSent {
            UntranslatedL10n.screenRoomInteractivePostDescriptionNotSent
        } else {
            nil
        }
    }

    /// The thread's first messages after its root, in order. False when one didn't go: the thread still
    /// opens, with what did, and the caller tells the person.
    static func sendThreadOpeners(_ contents: [String], into dm: JoinedRoomProxyProtocol) async -> Bool {
        var isComplete = true
        for content in contents {
            if case .failure(let error) = await dm.sendSpiralRawEventReturningEventID(type: "m.room.message", content: content, transactionID: nil) {
                MXLog.error("[SpiralApp] a thread's opening message didn't send: \(error)")
                isComplete = false
            }
        }
        return isComplete
    }

    /// An Interactive Post's raw send (§ 5.87): when encryption refuses a
    /// verified user's devices or identity, the resolve sheet asks the user
    /// over `stack`, and the send is made again once they agree and the sheet
    /// has gone; its own result is the outcome (1.0.4, agreed with Android).
    private func sendRaw(_ content: String,
                         into room: JoinedRoomProxyProtocol,
                         over stack: NavigationStackCoordinator) async -> RawSendOutcome<String> {
        await RawSendResolution.send(roomProxy: room,
                                     present: { failure, resolver in
                                         // The modal spinner would sit over the sheet and take its taps.
                                         hideLoadingIndicator()
                                         presentResolveSendFailure(failure: failure, resolver: resolver, on: stack)
                                     },
                                     resending: { showLoadingIndicator() },
                                     appearanceDeadline: resolveSheetAppearanceDeadline,
                                     attempt: { await room.sendSpiralRawEventReturningEventID(type: "m.room.message", content: content, transactionID: nil) })
    }

    /// «📦 Starting from «…»» in the thread, carrying the code's file as `com.spiral.seed`: the agent answers it
    /// with that code as Draft v1. Rust writes it (`spiralPostSeedContent`) and adds the «📦 »; nil past the
    /// encrypted budget, Rust's `MAX_POST_CONTENT_BYTES`, or for a file it doesn't take.
    static func seedContent(_ seed: InteractiveSeed, file: SeedFile, threadRootEventID: String) -> String? {
        spiralPostSeedContent(threadRoot: threadRootEventID,
                              inReplyTo: threadRootEventID,
                              body: seedBody(seed),
                              title: seed.title,
                              aspect: seed.aspect,
                              sha256: file.sha256,
                              fileJson: file.fileJSON,
                              ownServer: file.ownServer,
                              asks: seed.asks)
    }

    /// AGENT-PLATFORM (1.0.4, SDK spiral.29): the seed's text before Rust's «📦 », the same for its check and its content.
    private static func seedBody(_ seed: InteractiveSeed) -> String {
        UntranslatedL10n.screenRoomInteractivePostSeed(seed.title)
    }

    /// The person's own words in the thread, as if typed there; nil when there are none (`spiralPostThreadText`).
    static func descriptionContent(_ description: String, threadRootEventID: String) -> String? {
        spiralPostThreadText(threadRoot: threadRootEventID, inReplyTo: threadRootEventID, text: description)
    }

    /// «Change» on a published post: back to the thread it was made in (§ 5.55).
    ///
    /// The post's manifest names that thread (`origin`), inside what its
    /// digest covers. A note goes into the thread first — «📌 Changing …» with
    /// `com.spiral.live_post` — so the agent knows the post is live and keeps
    /// its state, and the thread's drafts offer to update THIS post in place.
    /// The code a thread about a published post starts from. The agent edits
    /// source, so a catalogue template published compiled (question 374)
    /// starts from the catalogue's source; one the catalogue no longer has,
    /// from the module it was published with, which is all there is. Nil
    /// when the catalogue couldn't be read.
    private func seedSource(of artifact: SpiralAppArtifact) async -> String? {
        let module = String(decoding: artifact.source, as: UTF8.self)
        // AGENT-PLATFORM (1.0.5): the manifest as Rust read it (`spiralPostOpen`).
        guard artifact.isCompiled, let appID = artifact.manifest.appId, appID.hasPrefix("tpl-") else {
            return module
        }
        let catalogURL = flowParameters.userSession.userSettings.app.interactiveCatalogURL
        switch await SpiralAppCatalog.resolve(String(appID.dropFirst(4)), from: catalogURL) {
        case .template(let template):
            return await SpiralAppCatalog.source(of: template, from: catalogURL)
        case .unknown, .needsNewerApp:
            return module
        case .unavailable:
            return nil
        }
    }

    private func presentInteractivePostEditor(eventID: String, post: SpiralAppPost, title: String) async {
        showLoadingIndicator()
        defer { hideLoadingIndicator() }

        let clientProxy = userSession.clientProxy
        let store = SpiralAppArtifactStore { await clientProxy.spiralPostArtifact(source: $0) }
        let artifact: SpiralAppArtifact
        switch await store.artifact(for: post) {
        case .success(let fetched):
            artifact = fetched
        case .failure(.notFound):
            // AGENT-PLATFORM (1.0.5, D10): the card's own line; no retry brings the file back.
            MXLog.error("[SpiralApp] the file of \(eventID) is gone from the server: not changing it")
            flowParameters.userIndicatorController.submitIndicator(.init(title: UntranslatedL10n.screenRoomInteractivePostFileGone))
            return
        case .failure:
            MXLog.error("[SpiralApp] could not load the artifact of \(eventID) to change it")
            showErrorIndicator()
            return
        }
        // AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): only a post this build would run seeds a thread from
        // its code, by the same verdict its row mounts by (Rust's `spiralPostMountVerdict`, its event's runtime).
        guard case .mount = artifact.mountVerdict(.event(post.runtime)) else {
            MXLog.error("[SpiralApp] \(eventID) is not one this build runs: not changing it")
            showErrorIndicator()
            return
        }
        let roomName = roomProxy.infoPublisher.value.displayName ?? roomProxy.id
        let live = SpiralLivePost(roomID: roomProxy.id, eventID: eventID, roomName: roomName)
        // AGENT-PLATFORM (1.0.4, SDK spiral.27): a manifest is written by whoever made the post, so Rust decides whether
        // its origin is the post's generation thread before the Editing marker, a message in the person's name, goes
        // anywhere (`SpiralAppPostOrigin`). The person's agents are read once, and for an origin their DMs from their read
        // models (spiral.28); a failed read is no answer (agents-tab B11).
        let change = await SpiralAppPostOrigin.change(origin: artifact.origin, // AGENT-PLATFORM (1.0.5): Rust's reading
                                                      readAgents: { await self.readPersonalAgents() },
                                                      readAgentDMs: { await self.readAgentDMs(of: $0) },
                                                      marker: { origin in
                                                          live.markerContent(action: "editing",
                                                                             body: UntranslatedL10n.screenRoomInteractivePostMarkerEditing(title, roomName),
                                                                             threadRootEventID: origin.threadRootEventID)
                                                      },
                                                      clientProxy: userSession.clientProxy)
        let agent: AgentPickerItem
        switch change {
        case .thread(let dm, let rootEventID):
            await presentInteractivePostSheet(dm: dm, threadRootEventID: rootEventID, targetRoomName: roomName)
            return
        case .failed:
            showErrorIndicator()
            return
        case .noAgent:
            flowParameters.userIndicatorController.submitIndicator(.init(id: "spiral-no-origin",
                                                                         type: .toast,
                                                                         title: UntranslatedL10n.screenRoomInteractivePostNoOrigin))
            return
        case .newThread(let only):
            // Made before it knew its thread, or its origin isn't the person's thread: start one from its own code,
            // and its drafts update it all the same (§ 5.56).
            agent = only
        }
        guard let source = await seedSource(of: artifact) else {
            showErrorIndicator()
            return
        }
        let seed = InteractiveSeed(title: title, aspect: artifact.manifest.aspect, source: source)
        await presentInteractivePostThread(with: agent, seed: seed, live: live)
    }

    /// The generation thread: pushed onto `stack` when the catalogue opened
    /// it, so «back» returns there; else in a sheet of its own over this room.
    private func presentInteractivePostSheet(dm: JoinedRoomProxyProtocol,
                                             threadRootEventID: String,
                                             targetRoomName: String,
                                             publishRoom: SpiralPublishRoom? = nil,
                                             onto stack: NavigationStackCoordinator? = nil) async {
        let timelineItemFactory = RoomTimelineItemFactory(userID: userSession.clientProxy.userID,
                                                          attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: PermalinkBuilder(userSettings: userSession.userSettings)),
                                                          stateEventStringBuilder: RoomStateEventStringBuilder(userID: userSession.clientProxy.userID))

        // AGENT-PLATFORM (1.0.4): a thread's timeline reads the DM's live timeline (lane AU's markers), whose provider is
        // built only by subscribing it; no room flow opened this DM, so «Fill it in with the agent» trapped every time.
        // The timeline only: the room's `subscribeForUpdates` sets the sliding sync subscriptions to this DM alone and
        // drops the room under the sheet. Its guard holds for calls one after another; two calls interleaving on one
        // proxy would each build a provider. None do: `.openThread` is serialised by `isOpeningThread`, and the other
        // paths get a fresh proxy.
        await dm.timeline.subscribeForUpdates()

        guard case let .success(timelineController) = await flowParameters.timelineControllerFactory.buildThreadTimelineController(threadRootEventID: threadRootEventID,
                                                                                                                                   initialFocussedEventID: nil,
                                                                                                                                   roomProxy: dm,
                                                                                                                                   timelineItemFactory: timelineItemFactory,
                                                                                                                                   mediaProvider: userSession.mediaProvider) else {
            MXLog.error("[SpiralApp] could not build the generation thread's timeline")
            showErrorIndicator()
            return
        }

        let completionSuggestionService = CompletionSuggestionService(roomProxy: dm,
                                                                      roomListPublisher: userSession.clientProxy.staticRoomSummaryProvider.roomListPublisher.eraseToAnyPublisher())
        let composerDraftService = ComposerDraftService(roomProxy: dm,
                                                        timelineItemfactory: timelineItemFactory,
                                                        threadRootEventID: threadRootEventID)

        let coordinator = ThreadTimelineScreenCoordinator(parameters: .init(userSession: userSession,
                                                                            roomProxy: dm,
                                                                            focussedEventID: nil,
                                                                            timelineController: timelineController,
                                                                            mediaPlayerProvider: MediaPlayerProvider(),
                                                                            emojiProvider: flowParameters.emojiProvider,
                                                                            linkMetadataProvider: flowParameters.linkMetadataProvider,
                                                                            completionSuggestionService: completionSuggestionService,
                                                                            appMediator: flowParameters.appMediator,
                                                                            analytics: flowParameters.analytics,
                                                                            composerDraftService: composerDraftService,
                                                                            timelineControllerFactory: flowParameters.timelineControllerFactory,
                                                                            userIndicatorController: flowParameters.userIndicatorController,
                                                                            spiralPublishRoom: publishRoom))

        // The stack the thread is shown on: the catalogue's, or a sheet of
        // its own.
        let host = stack ?? NavigationStackCoordinator()

        coordinator.actions.sink { [weak self, weak host] action in
            guard let self else { return }
            switch action {
            case .presentResolveSendFailure(let failure, let resolver):
                // § 5.87: a draft published raw, or a message of the
                // thread's own that the queue wedged — over the thread.
                guard let host else {
                    resolver.notShown() // AGENT-PLATFORM (1.0.4): nowhere to ask is a failure, never a send waiting for ever
                    return
                }
                presentResolveSendFailure(failure: failure, resolver: resolver, on: host)
            case .interactivePostPublished(let roomID, let outcome):
                navigationStackCoordinator.setSheetCoordinator(nil)
                // AGENT-PLATFORM (1.0.4): an update says «Updated in …»; it made no new post.
                flowParameters.userIndicatorController.submitIndicator(.init(id: "spiral-published-into",
                                                                             type: .toast,
                                                                             title: outcome.toastTitle(roomName: targetRoomName)))
                // Published into THIS room: it lands at the bottom, as a
                // sent message does (§ 5.84).
                if roomID == roomProxy.id {
                    roomScreenCoordinator?.scrollToBottom()
                }
            case .presentExpressionPicker(_, _, let continuation):
                continuation.finish() // Not offered from the sheet; nothing waits for a pick.
                MXLog.info("[SpiralApp] generation sheet ignores the expression picker")
            case .presentRoomMemberDetails, .presentMessageForwarding, .presentReportContent,
                 .presentMediaUploadPicker, .presentMediaUploadPreviewScreen, .presentLocationPicker, .presentLocationViewer,
                 .presentLiveLocationViewer, .presentPollForm:
                // The generation thread is for words and drafts; the rest of
                // a thread's surface is not offered from the sheet.
                MXLog.info("[SpiralApp] generation sheet ignores \(action)")
            case .spiralMovesPaused(let paused):
                // AGENT-PLATFORM (1.0.4, SDK spiral.28): the thread's timeline already said it over the sheet; the
                // banner, where «Review» is, waits on the agent DM's room screen when this flow shows that DM.
                if dm.id == roomProxy.id {
                    roomScreenCoordinator?.showSpiralMovesPaused(paused)
                }
            }
        }
        .store(in: &cancellables)

        if stack != nil {
            host.push(coordinator)
        } else {
            host.setRootCoordinator(coordinator)
            presentInteractivePostSheetCoordinator(host)
        }
    }

    private func presentReportContent(for itemID: TimelineItemIdentifier, from senderID: String) {
        guard let eventID = itemID.eventID else {
            fatalError()
        }
        
        let stackCoordinator = NavigationStackCoordinator()
        let parameters = ReportContentScreenCoordinatorParameters(eventID: eventID,
                                                                  senderID: senderID,
                                                                  roomProxy: roomProxy,
                                                                  clientProxy: userSession.clientProxy,
                                                                  userIndicatorController: flowParameters.userIndicatorController,
                                                                  agentsStore: userSession.agentsStore)
        let coordinator = ReportContentScreenCoordinator(parameters: parameters)
        
        coordinator.actions
            .sink { [weak self, weak stackCoordinator] action in
                guard let self else { return }
                
                closeSheet(stackCoordinator) // AGENT-PLATFORM (1.0.5): its own, not whatever is up
                
                switch action {
                case .cancel:
                    break
                case .finish:
                    flowParameters.userIndicatorController.submitIndicator(UserIndicator(title: L10n.commonReportSubmitted, icon: \.check))
                }
            }
            .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        formOfTheChat = stackCoordinator // AGENT-PLATFORM (1.0.5)
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissReportContent)
        }
    }
    
    private func presentMediaUploadPickerWithMode(_ mode: MediaPickerScreenMode,
                                                  caption: NSAttributedString,
                                                  timelineController: TimelineControllerProtocol,
                                                  animated: Bool) {
        let stackCoordinator = NavigationStackCoordinator()
        
        let mediaPickerCoordinator = MediaPickerScreenCoordinator(mode: mode,
                                                                  userIndicatorController: flowParameters.userIndicatorController,
                                                                  orientationManager: flowParameters.appMediator.windowManager) { [weak self] action in
            guard let self else {
                return
            }
            switch action {
            case .cancel:
                navigationStackCoordinator.setSheetCoordinator(nil)
            case .selectedMediaAtURLs(let urls):
                stateMachine.tryEvent(.presentMediaUploadPreview(mediaURLs: urls, caption: caption),
                                      userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
            }
        }
        
        stackCoordinator.setRootCoordinator(mediaPickerCoordinator)
        
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            if case .mediaUploadPicker = self?.stateMachine.state {
                self?.stateMachine.tryEvent(.dismissMediaUploadPicker)
            }
        }
    }
    
    private func presentMediaUploadPreviewScreen(for mediaURLs: [URL],
                                                 caption: NSAttributedString?,
                                                 timelineController: TimelineControllerProtocol,
                                                 animated: Bool) {
        let title: String? = if mediaURLs.count == 1 {
            mediaURLs.first?.lastPathComponent
        } else {
            nil
        }
        
        let parameters = MediaUploadPreviewScreenCoordinatorParameters(mediaURLs: mediaURLs,
                                                                       caption: caption,
                                                                       title: title,
                                                                       mediaUploadingPreprocessor: MediaUploadingPreprocessor(userSettings: userSession.userSettings),
                                                                       mediaSenders: [timelineController],
                                                                       clientProxy: userSession.clientProxy,
                                                                       userIndicatorController: flowParameters.userIndicatorController)
        
        let mediaUploadPreviewScreenCoordinator = MediaUploadPreviewScreenCoordinator(parameters: parameters)
        
        mediaUploadPreviewScreenCoordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .dismiss:
                    navigationStackCoordinator.setSheetCoordinator(nil)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.setSheetCoordinator(mediaUploadPreviewScreenCoordinator, animated: animated) { [weak self] in
            self?.stateMachine.tryEvent(.dismissMediaUploadPreview)
        }
    }
    
    private func presentExpressionPicker(mode: ExpressionPickerScreenMode,
                                         selectedEmojis: Set<String>,
                                         expressionPickerContinuation: ExpressionPickerScreenContinuation,
                                         animated: Bool) {
        let params = ExpressionPickerScreenCoordinatorParameters(mode: mode,
                                                                 selectedEmojis: selectedEmojis,
                                                                 emojiProvider: flowParameters.emojiProvider,
                                                                 imagePackProvider: userSession.clientProxy.imagePackProvider(roomID: roomProxy.id),
                                                                 mediaProvider: userSession.mediaProvider,
                                                                 continuation: expressionPickerContinuation)
        let coordinator = ExpressionPickerScreenCoordinator(parameters: params)
        
        coordinator.actions.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .dismiss:
                navigationStackCoordinator.setSheetCoordinator(nil)
            }
        }
        .store(in: &cancellables)
        
        navigationStackCoordinator.setSheetCoordinator(coordinator, animated: animated) { [weak self] in
            self?.stateMachine.tryEvent(.dismissExpressionPicker)
        }
    }
    
    private func presentMapNavigator(interactionMode: LocationSharingInteractionMode,
                                     timelineController: TimelineControllerProtocol,
                                     animated: Bool) {
        let stackCoordinator = NavigationStackCoordinator()
        
        let params = LocationSharingScreenCoordinatorParameters(interactionMode: interactionMode,
                                                                mapURLBuilder: userSession.userSettings.account.mapTilerConfiguration.publisher.value,
                                                                roomProxy: roomProxy,
                                                                timelineController: timelineController,
                                                                userSession: userSession,
                                                                appMediator: flowParameters.appMediator,
                                                                analytics: flowParameters.analytics,
                                                                userIndicatorController: flowParameters.userIndicatorController)
        let coordinator = LocationSharingScreenCoordinator(parameters: params)
        
        coordinator.actions.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .close:
                self.navigationStackCoordinator.setSheetCoordinator(nil)
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator, animated: animated) { [weak self] in
            self?.stateMachine.tryEvent(.dismissMapNavigator)
        }
    }
    
    private func presentPollForm(mode: PollFormMode, timelineController: TimelineControllerProtocol) {
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = PollFormScreenCoordinator(parameters: .init(mode: mode,
                                                                      timelineController: timelineController,
                                                                      analytics: flowParameters.analytics,
                                                                      userIndicatorController: flowParameters.userIndicatorController))
        stackCoordinator.setRootCoordinator(coordinator)
        
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .close:
                    navigationStackCoordinator.setSheetCoordinator(nil)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissPollForm)
        }
    }
    
    private func presentRoomPollsHistory(animated: Bool) async {
        let userID = userSession.clientProxy.userID
        
        let timelineItemFactory = RoomTimelineItemFactory(userID: userID,
                                                          attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                           permalinkBuilder: PermalinkBuilder(userSettings: userSession.userSettings)),
                                                          stateEventStringBuilder: RoomStateEventStringBuilder(userID: userID))
        
        let timelineController = flowParameters.timelineControllerFactory.buildTimelineController(roomProxy: roomProxy,
                                                                                                  initialFocussedEventID: nil,
                                                                                                  timelineItemFactory: timelineItemFactory,
                                                                                                  mediaProvider: userSession.mediaProvider)
        
        let parameters = RoomPollsHistoryScreenCoordinatorParameters(pollInteractionHandler: PollInteractionHandler(analyticsService: flowParameters.analytics,
                                                                                                                    timelineController: timelineController,
                                                                                                                    votes: .of(roomProxy)), // AGENT-PLATFORM (1.0.5): one order for every screen.
                                                                     roomProxy: roomProxy, // AGENT-PLATFORM (1.0.5)
                                                                     timelineController: timelineController,
                                                                     userIndicatorController: flowParameters.userIndicatorController)
        let coordinator = RoomPollsHistoryScreenCoordinator(parameters: parameters)
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .editPoll(let pollStartID, let poll):
                    stateMachine.tryEvent(.presentPollForm(mode: .edit(eventID: pollStartID, poll: poll)),
                                          userInfo: EventUserInfo(animated: animated, timelineController: timelineController))
                case .presentResolveSendFailure(let failure, let resolver):
                    // AGENT-PLATFORM (1.0.5): a refused vote or end, over the polls list, outside the room's state
                    // machine (its polls history state takes no sheet).
                    presentResolveSendFailure(failure: failure, resolver: resolver, on: navigationStackCoordinator)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissPollsHistory)
        }
    }
    
    private func presentRoomImagePacks() async {
        let packs = switch await userSession.clientProxy.imagePackProvider(roomID: roomProxy.id)?.roomImagePacks() {
        case .success(let packs): packs
        case .failure, .none: [ImagePack]()
        }
        
        let coordinator = RoomImagePacksScreenCoordinator(parameters: .init(packs: packs, mediaProvider: userSession.mediaProvider))
        coordinator.actionsPublisher
            .sink { [weak self] action in
                switch action {
                case .selectPack(let pack):
                    self?.stateMachine.tryEvent(.presentImagePackDetails(pack))
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissImagePacks)
        }
    }
    
    private func presentImagePackDetails(_ pack: ImagePack) {
        let coordinator = ImagePackScreenCoordinator(parameters: .init(pack: pack, mediaProvider: userSession.mediaProvider))
        navigationStackCoordinator.push(coordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissImagePackDetails)
        }
    }
    
    private func presentMessageForwarding(with forwardingPayload: MessageForwardingPayload) {
        let roomSummaryProvider = userSession.clientProxy.alternateRoomSummaryProvider
        
        let stackCoordinator = NavigationStackCoordinator()
        
        let parameters = MessageForwardingScreenCoordinatorParameters(forwardingPayload: forwardingPayload,
                                                                      userSession: userSession,
                                                                      roomSummaryProvider: roomSummaryProvider,
                                                                      userIndicatorController: flowParameters.userIndicatorController)
        let coordinator = MessageForwardingScreenCoordinator(parameters: parameters)
        
        coordinator.actions.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .dismiss:
                navigationStackCoordinator.setSheetCoordinator(nil)
            case .sent(let roomIDs):
                navigationStackCoordinator.setSheetCoordinator(nil)
                clearMessageSelection()
                processPostMessageForwardingTo(rooms: roomIDs)
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissMessageForwarding)
        }
    }
    
    /// Ends the message selection now that the forwarding has completed. Only one timeline can be selecting at a time.
    private func clearMessageSelection() {
        roomScreenCoordinator?.clearMessageSelection()
        childThreadScreenCoordinators.forEach { $0.clearMessageSelection() }
    }
    
    private func presentNotificationSettingsScreen() {
        let parameters = RoomNotificationSettingsScreenCoordinatorParameters(notificationSettingsProxy: userSession.clientProxy.notificationSettings,
                                                                             roomProxy: roomProxy,
                                                                             displayAsUserDefinedRoomSettings: false)
        
        let coordinator = RoomNotificationSettingsScreenCoordinator(parameters: parameters)
        coordinator.actions.sink { [weak self] actions in
            switch actions {
            case .presentGlobalNotificationSettingsScreen:
                self?.stateMachine.tryEvent(.presentGlobalNotificationSettingsScreen)
            }
        }
        .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissNotificationSettingsScreen)
        }
    }
    
    private func presentGlobalNotificationSettingsScreen() {
        let stackCoordinator = NavigationStackCoordinator()
        let parameters = NotificationSettingsScreenCoordinatorParameters(navigationStackCoordinator: stackCoordinator,
                                                                         userSession: userSession,
                                                                         userNotificationCenter: UNUserNotificationCenter.current(),
                                                                         userIndicatorController: flowParameters.userIndicatorController,
                                                                         isModallyPresented: true)
        let coordinator = NotificationSettingsScreenCoordinator(parameters: parameters)
        coordinator.actions.sink { [weak self] action in
            switch action {
            case .close:
                self?.navigationStackCoordinator.setSheetCoordinator(nil)
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissGlobalNotificationSettingsScreen)
        }
    }
    
    private func presentInviteUsersScreen(flow: InviteUsersFlow = .existingRoom) {
        let stackCoordinator = NavigationStackCoordinator()
        
        let roomType: InviteUsersScreenRoomType = switch flow {
        case .existingRoom: .existingRoom(roomProxy: roomProxy)
        case .newRoom(let mandatoryInvitee): .draft(mandatoryInvitees: [mandatoryInvitee])
        }
        
        let inviteParameters = InviteUsersScreenCoordinatorParameters(userSession: userSession,
                                                                      roomType: roomType,
                                                                      isSkippable: false,
                                                                      userDiscoveryService: UserDiscoveryService(clientProxy: userSession.clientProxy),
                                                                      userIndicatorController: flowParameters.userIndicatorController)
        
        let coordinator = InviteUsersScreenCoordinator(parameters: inviteParameters)
        stackCoordinator.setRootCoordinator(coordinator)
        
        coordinator.actions.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .dismiss:
                navigationStackCoordinator.setSheetCoordinator(nil)
            case .openRoom(let roomID):
                guard case .newRoom = flow else { return }
                navigationStackCoordinator.setSheetCoordinator(nil)
                stateMachine.tryEvent(.startChildFlow(roomID: roomID, via: [], entryPoint: .room))
            }
        }
        .store(in: &cancellables)
        
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissInviteUsersScreen)
        }
    }
    
    private func presentRolesAndPermissionsScreen() {
        let parameters = RoomRolesAndPermissionsFlowCoordinatorParameters(roomProxy: roomProxy,
                                                                          mediaProvider: userSession.mediaProvider,
                                                                          navigationStackCoordinator: navigationStackCoordinator,
                                                                          userIndicatorController: flowParameters.userIndicatorController,
                                                                          analytics: flowParameters.analytics)
        let coordinator = RoomRolesAndPermissionsFlowCoordinator(parameters: parameters)
        coordinator.actionsPublisher.sink { [weak self] action in
            switch action {
            case .complete:
                self?.stateMachine.tryEvent(.dismissRolesAndPermissionsScreen)
            }
        }
        .store(in: &cancellables)
        
        rolesAndPermissionsFlowCoordinator = coordinator
        coordinator.start()
    }
    
    // AGENT-PLATFORM (Brief 0066 § 5.87): takes the resolver (was a send
    // handle) and tells it when the sheet goes, so a raw send that waits on
    // the user's answer learns it was cancelled.
    private func presentResolveSendFailure(failure: TimelineItemSendFailure.VerifiedUser, resolver: VerifiedUserSendFailureResolver) {
        presentResolveSendFailure(failure: failure, resolver: resolver, on: navigationStackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissResolveSendFailure)
        }
    }
    
    /// AGENT-PLATFORM (§ 5.87): the same sheet on any stack — the
    /// Interactive Post catalogue is a sheet of its own, and a failure that
    /// happens in it is shown over it, outside the room's state machine.
    private func presentResolveSendFailure(failure: TimelineItemSendFailure.VerifiedUser,
                                           resolver: VerifiedUserSendFailureResolver,
                                           on stack: NavigationStackCoordinator,
                                           dismissed: @escaping () -> Void = { }) {
        Self.presentResolveSendFailure(failure: failure,
                                       resolver: resolver,
                                       userIndicatorController: flowParameters.userIndicatorController,
                                       on: stack,
                                       dismissed: dismissed)
            .store(in: &cancellables)
    }
    
    /// AGENT-PLATFORM (1.0.4): the sheet on `stack`; `dismissed` once it is gone, however it went.
    /// The returned subscription takes it down when its screen asks. The question's deadline
    /// (`RawSendResolution.appearanceDeadline`) takes it down too, while it is still the stack's sheet: no ghost sheet.
    static func presentResolveSendFailure(failure: TimelineItemSendFailure.VerifiedUser,
                                          resolver: VerifiedUserSendFailureResolver,
                                          userIndicatorController: UserIndicatorControllerProtocol,
                                          on stack: NavigationStackCoordinator,
                                          dismissed: @escaping () -> Void) -> AnyCancellable {
        // Element's resolve screen stops the app when a refusal names no one (its view model's init). The SDK
        // doesn't produce one today; on every route here (a raw send, a post's paused moves, the send queue) such a
        // refusal builds no sheet and ends the question as not shown.
        guard !failure.affectedUserIDs.isEmpty else {
            MXLog.error("[SpiralApp] a verified-user refusal named no one; no resolve sheet")
            resolver.notShown()
            dismissed()
            return AnyCancellable { }
        }
        let coordinator = ResolveVerifiedUserSendFailureScreenCoordinator(parameters: .init(failure: failure,
                                                                                            resolver: resolver,
                                                                                            userIndicatorController: userIndicatorController))
        let subscription = takeDownSheet(coordinator, from: stack, when: coordinator.actionsPublisher.map { _ in () }.eraseToAnyPublisher())
        stack.setSheetCoordinator(coordinator) {
            resolver.finished()
            dismissed()
        }
        resolver.setTakeDown { [weak stack, weak coordinator] in
            guard let stack, let coordinator, stack.sheetCoordinator === coordinator else { return }
            MXLog.error("The resolve sheet never appeared; taking it down")
            stack.setSheetCoordinator(nil)
        }
        return subscription
    }
    
    /// AGENT-PLATFORM (1.0.4): takes `sheet` down from `stack` when `dismiss` fires, only while it is still the
    /// stack's sheet. A late answer from a sheet already gone (a swipe, or a post's resolve released at its send bound
    /// and returning later) must not take down the sheet that replaced it: a retry's, or a draft's.
    static func takeDownSheet(_ sheet: any CoordinatorProtocol,
                              from stack: NavigationStackCoordinator,
                              when dismiss: AnyPublisher<Void, Never>) -> AnyCancellable {
        dismiss.sink { [weak stack, weak sheet] in
            guard let stack, let sheet, stack.sheetCoordinator === sheet else { return }
            stack.setSheetCoordinator(nil)
        }
    }
    
    private func presentSecurityAndPrivacyScreen() {
        let coordinator = SecurityAndPrivacyScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                                                userSession: userSession,
                                                                                userIndicatorController: flowParameters.userIndicatorController))
        
        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .displayEditAddressScreen:
                presentEditAddressScreen()
            case .dismiss:
                navigationStackCoordinator.pop()
            case .displayManageAuthorizedSpacesScreen(let selection):
                stateMachine.tryEvent(.presentManageAuthorizedSpacesScreen, userInfo: EventUserInfo(animated: true, authorizedSpacesSelection: selection))
            }
        }
        .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissSecurityAndPrivacyScreen)
        }
    }
    
    private func presentManageAuthorizedSpacesScreen(selection: AuthorizedSpacesSelection) {
        let navigationStack = NavigationStackCoordinator()
        let coordinator = ManageAuthorizedSpacesScreenCoordinator(parameters: .init(authorizedSpacesSelection: selection,
                                                                                    mediaProvider: flowParameters.userSession.mediaProvider))
        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .dismiss:
                navigationStackCoordinator.setSheetCoordinator(nil)
            }
        }
        .store(in: &cancellables)
        
        navigationStack.setRootCoordinator(coordinator)
        navigationStackCoordinator.setSheetCoordinator(navigationStack) { [weak self] in
            self?.stateMachine.tryEvent(.dismissedManageAuthorizedSpacesScreen)
        }
    }
    
    private func presentEditAddressScreen() {
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = EditRoomAddressScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                                             clientProxy: userSession.clientProxy,
                                                                             userIndicatorController: flowParameters.userIndicatorController))
        
        coordinator.actionsPublisher.sink { [weak self] action in
            switch action {
            case .dismiss:
                self?.navigationStackCoordinator.setSheetCoordinator(nil)
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator)
    }
    
    private func presentReportRoom() {
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = ReportRoomScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                                        userIndicatorController: flowParameters.userIndicatorController))
        
        coordinator.actionsPublisher.sink { [weak self, weak stackCoordinator] action in
            guard let self else { return }
            switch action {
            case .dismiss(let shouldLeaveRoom):
                if shouldLeaveRoom {
                    stateMachine.tryEvent(.dismissFlow)
                }
                closeSheet(stackCoordinator) // AGENT-PLATFORM (1.0.5): its own, not whatever is up
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        formOfTheChat = stackCoordinator // AGENT-PLATFORM (1.0.5)
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissReportRoomScreen)
        }
    }
    
    private func presentDeclineAndBlockScreen(userID: String) {
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = DeclineAndBlockScreenCoordinator(parameters: .init(userID: userID,
                                                                             roomID: roomID,
                                                                             clientProxy: userSession.clientProxy,
                                                                             userIndicatorController: flowParameters.userIndicatorController,
                                                                             agentsStore: userSession.agentsStore))
        coordinator.actionsPublisher.sink { [weak self, weak stackCoordinator] action in
            guard let self else { return }
            switch action {
            case .dismiss(let hasDeclined):
                if hasDeclined {
                    stateMachine.tryEvent(.dismissFlow)
                }
                closeSheet(stackCoordinator) // AGENT-PLATFORM (1.0.5): its own, not whatever is up
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        formOfTheChat = stackCoordinator // AGENT-PLATFORM (1.0.5)
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissDeclineAndBlockScreen)
        }
    }
    
    private func processPostMessageForwardingTo(rooms roomIDs: [String]) {
        // Only open forwarding target room if single.
        guard roomIDs.count == 1, let roomID = roomIDs.last else {
            return
        }
        
        stateMachine.tryEvent(.startChildFlow(roomID: roomID, via: [], entryPoint: .room))
    }
    
    // MARK: - Other flows
    
    private func startChildFlow(for roomID: String, via: [String], entryPoint: RoomFlowCoordinatorEntryPoint) {
        let coordinator = RoomFlowCoordinator(roomID: roomID,
                                              isChildFlow: true,
                                              navigationStackCoordinator: navigationStackCoordinator,
                                              flowParameters: flowParameters)
        // AGENT-PLATFORM (1.0.5, D11): only the invite a post waits on ends on its accept; any other child drops the wait.
        coordinator.endsOnJoin = postThreadAfterInvite?.dmRoomID == roomID
        if !coordinator.endsOnJoin {
            postThreadAfterInvite = nil
        }
        coordinator.actions.sink { [weak self, weak coordinator] action in
            guard let self else { return }
            
            switch action {
            case .presentCallScreen(let roomProxy, let isVoiceCall):
                actionsSubject.send(.presentCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
            case .presentAIConsentSettings: // AGENT-PLATFORM (decision 150)
                actionsSubject.send(.presentAIConsentSettings)
            case .presentAgentsTab: // AGENT-PLATFORM (question 412)
                actionsSubject.send(.presentAgentsTab)
            case .verifyUser(let userID):
                actionsSubject.send(.verifyUser(userID: userID))
            case .continueWithSpaceFlow(let spaceRoomListProxy):
                stateMachine.tryEvent(.startSpaceFlow, userInfo: EventUserInfo(animated: true, spaceRoomListProxy: spaceRoomListProxy))
            case .finished:
                let hasAcceptedInvite = coordinator?.hasAcceptedInvite == true // AGENT-PLATFORM (1.0.5, D11)
                stateMachine.tryEvent(.dismissChildFlow)
                continuePostThreadAfterInvite(of: roomID, accepted: hasAcceptedInvite) // AGENT-PLATFORM (1.0.5, D11)
            }
        }
        .store(in: &cancellables)
        
        childRoomFlowCoordinator = coordinator
        switch entryPoint {
        case .room:
            coordinator.handleAppRoute(.room(roomID: roomID, via: via), animated: true)
        case .eventID(let eventID):
            coordinator.handleAppRoute(.event(eventID: eventID, roomID: roomID, via: via), animated: true)
        case .roomDetails:
            coordinator.handleAppRoute(.roomDetails(roomID: roomID), animated: true)
        case .share(let payload):
            coordinator.handleAppRoute(.share(payload), animated: true)
        case .transferOwnership:
            coordinator.handleAppRoute(.transferOwnership(roomID: roomID), animated: true)
        case .catalogTemplate(let templateID): // AGENT-PLATFORM (decision 111)
            coordinator.handleAppRoute(.catalogTemplate(templateID: templateID, roomID: roomID), animated: true)
        case .thread:
            fatalError("This entry point is not allowed for child flows")
        }
    }
    
    private func startPinnedEventsTimelineFlow() {
        let stackCoordinator = NavigationStackCoordinator()
        
        let flowCoordinator = PinnedEventsTimelineFlowCoordinator(roomProxy: roomProxy,
                                                                  navigationStackCoordinator: stackCoordinator,
                                                                  flowParameters: flowParameters)
        
        flowCoordinator.actionsPublisher.sink { [weak self] action in
            guard let self else {
                return
            }
            
            switch action {
            case .finished:
                navigationStackCoordinator.setSheetCoordinator(nil)
            case .displayUser(let userID):
                navigationStackCoordinator.setSheetCoordinator(nil)
                stateMachine.tryEvent(.startMembersFlow(entryPoint: .roomMember(userID: userID)))
            case .forwardedMessageToRooms(let roomIDs):
                navigationStackCoordinator.setSheetCoordinator(nil)
                processPostMessageForwardingTo(rooms: roomIDs)
            case .spiralMovesPaused(let paused): // AGENT-PLATFORM (1.0.4, SDK spiral.28): the room's banner says so.
                roomScreenCoordinator?.showSpiralMovesPaused(paused)
            case .displayRoomScreenWithFocussedPin(let eventID, let threadRootEventID):
                navigationStackCoordinator.setSheetCoordinator(nil)
                if let threadRootEventID {
                    stateMachine.tryEvent(.presentRoom(presentationAction: .thread(rootEventID: threadRootEventID, focusEvent: .init(eventID: eventID, shouldSetPin: true))))
                } else {
                    stateMachine.tryEvent(.presentRoom(presentationAction: .eventFocus(.init(eventID: eventID, shouldSetPin: true))))
                }
            }
        }
        .store(in: &cancellables)
        
        pinnedEventsTimelineFlowCoordinator = flowCoordinator
        
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.tryEvent(.dismissPinnedEventsTimeline)
        }
        
        flowCoordinator.start()
    }
    
    private func startMediaEventsTimelineFlow() async {
        let flowCoordinator = MediaEventsTimelineFlowCoordinator(roomProxy: roomProxy,
                                                                 navigationStackCoordinator: navigationStackCoordinator,
                                                                 flowParameters: flowParameters)
        
        flowCoordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .viewInRoomTimeline(let itemID):
                guard let eventID = itemID.eventID else {
                    MXLog.error("Unable to present room timeline for event \(itemID)")
                    
                    return
                }
                stateMachine.tryEvent(.presentRoom(presentationAction: .eventFocus(.init(eventID: eventID, shouldSetPin: false))),
                                      userInfo: EventUserInfo(animated: false)) // No animation so the timeline visible when the preview animates away.
            case .finished:
                stateMachine.tryEvent(.dismissMediaEventsTimeline)
            case .displayMessageForwarding(let forwardingPayload):
                stateMachine.tryEvent(.presentMessageForwarding(forwardingPayload: forwardingPayload))
            }
        }
        .store(in: &cancellables)
        
        mediaEventsTimelineFlowCoordinator = flowCoordinator
        
        flowCoordinator.start()
    }
    
    private func startSpaceFlow(spaceRoomListProxy: SpaceRoomListProxyProtocol, animated: Bool) {
        let coordinator = SpaceFlowCoordinator(entryPoint: .space(spaceRoomListProxy),
                                               spaceServiceProxy: userSession.clientProxy.spaceService,
                                               isChildFlow: true,
                                               navigationStackCoordinator: navigationStackCoordinator,
                                               flowParameters: flowParameters)
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .presentCallScreen(let roomProxy, let isVoiceCall):
                    actionsSubject.send(.presentCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
                case .presentAIConsentSettings: // AGENT-PLATFORM (decision 150)
                    actionsSubject.send(.presentAIConsentSettings)
                case .presentAgentsTab: // AGENT-PLATFORM (question 412)
                    actionsSubject.send(.presentAgentsTab)
                case .verifyUser(let userID):
                    actionsSubject.send(.verifyUser(userID: userID))
                case .finished:
                    stateMachine.tryEvent(.finishedSpaceFlow)
                }
            }
            .store(in: &cancellables)
        
        spaceFlowCoordinator = coordinator
        
        coordinator.start(animated: animated)
    }
    
    private func startMembersFlow(entryPoint: RoomMembersFlowCoordinatorEntryPoint, animated: Bool) {
        let flowCoordinator = RoomMembersFlowCoordinator(entryPoint: entryPoint,
                                                         roomProxy: roomProxy,
                                                         navigationStackCoordinator: navigationStackCoordinator,
                                                         flowParameters: flowParameters,
                                                         showOriginRoom: { [weak self] in self?.showTimeline(ifRoomID: $0) ?? false })
        
        flowCoordinator.actions.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .finished:
                stateMachine.tryEvent(.stopMembersFlow)
            case .presentCallScreen(let roomProxy, let isVoiceCall):
                actionsSubject.send(.presentCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
            case .presentAIConsentSettings: // AGENT-PLATFORM (decision 150)
                actionsSubject.send(.presentAIConsentSettings)
            case .presentAgentsTab: // AGENT-PLATFORM (question 412)
                actionsSubject.send(.presentAgentsTab)
            case .verifyUser(let userID):
                actionsSubject.send(.verifyUser(userID: userID))
            }
        }
        .store(in: &cancellables)
        
        flowCoordinator.start(animated: animated)
        membersFlowCoordinator = flowCoordinator
    }
    
    private static let loadingIndicatorID = "\(RoomFlowCoordinator.self)-Loading"
    
    private func showLoadingIndicator(delay: Duration? = nil,
                                      title: String = L10n.commonLoading,
                                      message: String? = nil) {
        flowParameters.userIndicatorController.submitIndicator(.init(id: Self.loadingIndicatorID,
                                                                     type: .modal(progress: .indeterminate,
                                                                                  interactiveDismissDisabled: false,
                                                                                  allowsInteraction: false),
                                                                     title: title,
                                                                     message: message,
                                                                     persistent: true),
                                                               delay: delay)
    }
    
    private func hideLoadingIndicator() {
        flowParameters.userIndicatorController.retractIndicatorWithId(Self.loadingIndicatorID)
    }
    
    private func showErrorIndicator() {
        flowParameters.userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
    }
}

/// AGENT-PLATFORM (1.0.3, B15): what an open catalogue knows of the person's agents, read again in place by its Retry.
private final class CatalogueAgents {
    var agents: [AgentPickerItem]
    var dms: [JoinedRoomProxyProtocol]
    /// A thread from «Yours» is being opened (1.0.4).
    var isOpeningThread = false
    
    init(agents: [AgentPickerItem], dms: [JoinedRoomProxyProtocol]) {
        self.agents = agents
        self.dms = dms
    }
}

/// AGENT-PLATFORM (1.0.4, SDK spiral.28): the identity confirmation opened over a room by «Review» on a post's paused
/// moves: its sheet's stack and what it observes, all released with it.
private final class SpiralIdentityReview {
    let stack = NavigationStackCoordinator()
    var cancellables = Set<AnyCancellable>()
    var resetFlow: EncryptionResetFlowCoordinator?
}
