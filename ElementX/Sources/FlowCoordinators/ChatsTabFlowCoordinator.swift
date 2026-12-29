//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AnalyticsEvents
import Combine
import MatrixRustSDK
import SwiftUI

enum ChatsTabFlowCoordinatorAction {
    case switchToChatsTab
    case showChatBackupSettings
    case sessionVerification(SessionVerificationScreenFlow)
    case showCallScreen(roomProxy: JoinedRoomProxyProtocol, isVoiceCall: Bool)
    case showAIConsentSettings // AGENT-PLATFORM (decision 150)
    case showAgentsTab // AGENT-PLATFORM (question 412)
    case fromProfile(PushedProfileAction) // AGENT-PLATFORM (1.0.5): from a profile inside Start chat's sheet.
    case hideCallScreenOverlay
    case addAccount
}

class ChatsTabFlowCoordinator: FlowCoordinatorProtocol {
    private let navigationSplitCoordinator: NavigationSplitCoordinator
    private let flowParameters: CommonFlowParameters
    
    private var userSession: UserSessionProtocol {
        flowParameters.userSession
    }
    
    private let stateMachine: ChatsTabFlowCoordinatorStateMachine
    
    private var roomFlowCoordinator: RoomFlowCoordinator?
    // periphery:ignore - retaining purpose
    private var spaceFlowCoordinator: SpaceFlowCoordinator?
    // AGENT-PLATFORM (Brief 0083, question 359): one of the owner's rows, from an agent's profile in a sheet.
    private(set) var agentRowFlowCoordinator: AgentRowFlowCoordinator? // AGENT-PLATFORM: read by the tests
    
    private var bugReportFlowCoordinator: BugReportFlowCoordinator?
    // periphery:ignore - retaining purpose
    private var encryptionResetFlowCoordinator: EncryptionResetFlowCoordinator?
    // periphery:ignore - retaining purpose
    private var startChatFlowCoordinator: StartChatFlowCoordinator?
    
    private var cancellables = Set<AnyCancellable>()
    
    /// AGENT-PLATFORM (1.0.5): a route waiting for a kept sheet to close: one that needs a sheet of its own under the
    /// chats' ``keptSheet``, any route under the open chat's ``keptSheetOfTheChat``.
    private var routeWaitingForKeptSheet: WaitingRoute?
    private struct WaitingRoute { // AGENT-PLATFORM (1.0.5)
        let id = UUID()
        let route: AppRoute
        let animated: Bool
        /// The sheet it waits for to go.
        weak var keptSheet: (any CoordinatorProtocol)?
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening): the route being handled, from its first step to its last: it goes on after
    /// each wait only while it is still this one. Whatever drops a waiting route drops it too (`dropRoutesOnTheirWay`).
    private var routeOnItsWay: UUID?
    
    private let sidebarNavigationStackCoordinator: NavigationStackCoordinator
    
    private let selectedRoomSubject = CurrentValueSubject<String?, Never>(nil)
    private let searchContext: SearchScreenViewModelType.Context? // AGENT-PLATFORM (Brief 0083, question 343)
    
    private let actionsSubject: PassthroughSubject<ChatsTabFlowCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<ChatsTabFlowCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(navigationSplitCoordinator: NavigationSplitCoordinator,
         searchContext: SearchScreenViewModelType.Context? = nil, // AGENT-PLATFORM (Brief 0083, question 343)
         flowParameters: CommonFlowParameters) {
        self.searchContext = searchContext
        stateMachine = flowParameters.stateMachineFactory.makeChatsTabFlowStateMachine()
        self.navigationSplitCoordinator = navigationSplitCoordinator
        self.flowParameters = flowParameters
        
        sidebarNavigationStackCoordinator = NavigationStackCoordinator(navigationSplitCoordinator: navigationSplitCoordinator)
        navigationSplitCoordinator.setSidebarCoordinator(sidebarNavigationStackCoordinator)
        
        setupStateMachine()
        setupObservers()
    }
    
    func start(animated: Bool) {
        stateMachine.processEvent(.start)
        // AGENT-PLATFORM (412): a catalogue template's post is titled in the reader's language from the titles the
        // last catalogue read kept (`SpiralAppTemplateTitles`); read it once per session, so a reader who never
        // opens the catalogue has them too.
        if !ProcessInfo.isRunningTests {
            let catalogURL = flowParameters.userSession.userSettings.app.interactiveCatalogURL
            Task.detached(priority: .utility) { _ = await SpiralAppCatalog.fetch(from: catalogURL) }
        }
    }
    
    // periphery:ignore - AGENT-PLATFORM (1.0.5): `ChatOnScreen` answers for every tab; kept for upstream syncs.
    func isDisplayingRoomScreen(withRoomID roomID: String) -> Bool {
        stateMachine.isDisplayingRoomScreen(withRoomID: roomID)
    }
    
    // MARK: - FlowCoordinatorProtocol
    
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool) {
        MXLog.info("Handling app route: \(appRoute)")
        
        Task {
            await asyncHandleAppRoute(appRoute, animated: animated)
        }
    }
    
    func clearRoute(animated: Bool) {
        dropRoutesOnTheirWay() // AGENT-PLATFORM (1.0.5)
        // AGENT-PLATFORM (1.0.5): the chat stays with its kept sheet, whose buttons need the chat's flow.
        if keptSheetOfTheChat != nil {
            MXLog.info("Leaving the chat open under the sheet it keeps up.")
            return
        }
        if keptSheet == nil { // AGENT-PLATFORM (1.0.5)
            navigationSplitCoordinator.setSheetCoordinator(nil, animated: animated)
        }
        
        if case .roomDirectorySearchScreen = stateMachine.state {
            // AGENT-PLATFORM (1.0.2): the cover's dismissal sends the event, so close the cover itself.
            navigationSplitCoordinator.setFullScreenCoverCoordinator(nil, animated: animated)
            if case .roomDirectorySearchScreen = stateMachine.state {
                stateMachine.processEvent(.dismissedRoomDirectorySearchScreen)
            }
        }
        
        // Last, as the room can only be closed once the state machine is back on the room list.
        roomFlowCoordinator?.clearRoute(animated: animated)
    }
    
    // MARK: - Private
    
    func asyncHandleAppRoute(_ appRoute: AppRoute, animated: Bool) async {
        // AGENT-PLATFORM (1.0.5): the newest route wins over one waiting, or one still on its way. Under the open chat's
        // kept sheet every route waits; under the chats' own, one that needs a sheet of its own does.
        dropRoutesOnTheirWay()
        if let sheet = keptSheetOfTheChat {
            MXLog.info("A route waits for the sheet the open chat keeps up to close.")
            wait(appRoute, animated: animated, for: sheet)
            return
        }
        if let sheet = keptSheet, Self.needsASheetOfItsOwn(appRoute) {
            MXLog.info("A route waits for the sheet the chats keep up to close.")
            wait(appRoute, animated: animated, for: sheet)
            return
        }
        
        let route = UUID() // AGENT-PLATFORM (1.0.5, hardening)
        routeOnItsWay = route
        
        showLoadingIndicator(delay: .seconds(0.5))
        defer { hideLoadingIndicator() }
        
        await clearPresentedSheets(animated: animated)
        guard isStillOnItsWay(route) else { return } // AGENT-PLATFORM (1.0.5, hardening)
        
        switch appRoute {
        case .room(let roomID, let via):
            stateMachine.processEvent(.selectRoom(roomID: roomID, via: via, entryPoint: .room), userInfo: .init(animated: animated))
        case .roomAlias(let alias):
            // AGENT-PLATFORM (1.0.5, hardening): resolved unless dropped meanwhile (`resolveAlias(_:of:)`).
            if let resolved = await resolveAlias(alias, of: route) {
                await asyncHandleAppRoute(.room(roomID: resolved.roomId, via: resolved.servers), animated: animated)
            }
        case .childRoom(let roomID, let via):
            if let roomFlowCoordinator {
                roomFlowCoordinator.handleAppRoute(appRoute, animated: animated)
            } else {
                stateMachine.processEvent(.selectRoom(roomID: roomID, via: via, entryPoint: .room), userInfo: .init(animated: animated))
            }
        case .childRoomAlias(let alias):
            if let resolved = await resolveAlias(alias, of: route) { // AGENT-PLATFORM (1.0.5, hardening)
                await asyncHandleAppRoute(.childRoom(roomID: resolved.roomId, via: resolved.servers), animated: animated)
            }
            
        case .roomDetails(let roomID):
            if case .room(roomID) = stateMachine.state.detailState {
                roomFlowCoordinator?.handleAppRoute(appRoute, animated: animated)
            } else {
                stateMachine.processEvent(.selectRoom(roomID: roomID, via: [], entryPoint: .roomDetails), userInfo: .init(animated: animated))
            }
        case .roomList:
            roomFlowCoordinator?.clearRoute(animated: animated)
        case .roomMemberDetails:
            roomFlowCoordinator?.handleAppRoute(appRoute, animated: animated)
        case .thread(let roomID, let threadRootEventID, let focusEventID):
            stateMachine.processEvent(.selectRoom(roomID: roomID,
                                                  via: [],
                                                  entryPoint: .thread(rootEventID: threadRootEventID,
                                                                      focusEventID: focusEventID)),
                                      userInfo: .init(animated: animated))
        case .event(let eventID, let roomID, let via):
            stateMachine.processEvent(.selectRoom(roomID: roomID, via: via, entryPoint: .eventID(eventID)), userInfo: .init(animated: animated))
        case .eventOnRoomAlias(let eventID, let alias):
            if let resolved = await resolveAlias(alias, of: route) { // AGENT-PLATFORM (1.0.5, hardening)
                await asyncHandleAppRoute(.event(eventID: eventID, roomID: resolved.roomId, via: resolved.servers), animated: animated)
            }
            
        case .childEvent:
            roomFlowCoordinator?.handleAppRoute(appRoute, animated: animated)
        case .childEventOnRoomAlias(let eventID, let alias):
            if let resolved = await resolveAlias(alias, of: route) { // AGENT-PLATFORM (1.0.5, hardening)
                await asyncHandleAppRoute(.childEvent(eventID: eventID, roomID: resolved.roomId, via: resolved.servers), animated: animated)
            }
            
        case .userProfile(let userID):
            stateMachine.processEvent(.showUserProfileScreen(userID: userID), userInfo: .init(animated: animated))
        case .share(let payload):
            guard let roomID = payload.roomID else {
                fatalError("Shares without a room are handled by the root flow.")
            }
            
            stateMachine.processEvent(.selectRoom(roomID: roomID,
                                                  via: [],
                                                  entryPoint: .share(payload)),
                                      userInfo: .init(animated: animated))
        case .transferOwnership(let roomID):
            if case .room(roomID) = stateMachine.state.detailState {
                roomFlowCoordinator?.handleAppRoute(appRoute, animated: animated)
            } else {
                stateMachine.processEvent(.presentTransferOwnershipScreen(roomID: roomID))
            }
        case .chatBackupSettings:
            actionsSubject.send(.showChatBackupSettings)
        case .catalogTemplate(let templateID, let roomID?): // AGENT-PLATFORM (decision 111)
            stateMachine.processEvent(.selectRoom(roomID: roomID, via: [], entryPoint: .catalogTemplate(templateID)),
                                      userInfo: .init(animated: animated))
        case .catalogTemplate(let templateID, nil):
            await handleCatalogLink(templateID: templateID, animated: animated, route: route)
        case .authentication, .oAuthCallback, .inviteLink, .settings, .call, .search, .aiConsentSettings, .phoneNumberSettings, .refusedCall: // AGENT-PLATFORM: .inviteLink (Brief 0073), .aiConsentSettings (decision 150), no .accountProvisioningLink (0083 L1b)
            break // These routes cannot be handled.
        case .approvalDetail, .publicProfile:
            break // AGENT-PLATFORM: handled by AgentsTabFlowCoordinator.
        case .feedPost, .feedNotices:
            break // AGENT-PLATFORM: feed (Brief 0082): handled by FeedTabFlowCoordinator.
        }
    }
    
    private func clearPresentedSheets(animated: Bool) async {
        if navigationSplitCoordinator.sheetCoordinator == nil || keptSheet != nil { // AGENT-PLATFORM (1.0.5)
            return
        }
        
        navigationSplitCoordinator.setSheetCoordinator(nil, animated: animated)
        
        // Prevents system crashes when presenting a sheet if another one was already shown
        try? await Task.sleep(for: .seconds(0.25))
    }
    
    /// AGENT-PLATFORM (1.0.5): the tab's own sheet that a route leaves up, as a call does (the rule is
    /// ``NavigationTabCoordinator/modalRefusesToBeClosedByACall(_:)``): a recovery key, an identity reset or the
    /// feedback form, opened from the chats. A chat a route opens goes under it. Every other sheet closes as before.
    private var keptSheet: (any CoordinatorProtocol)? {
        guard stateMachine.state.keepsItsSheetOverTheRoomList,
              let sheet = navigationSplitCoordinator.sheetCoordinator,
              Self.isKept(sheet) else {
            return nil
        }
        return sheet
    }
    
    /// AGENT-PLATFORM (1.0.5): the open chat's (its room flow's, or a space's) sheet that a route leaves up, by the same
    /// rule as ``keptSheet`` (one rule: what a call leaves up, the operator, 2026-12-21): the identity review while it
    /// shows the recovery key or the reset, Report a message.
    /// The chat's flow owns it, so no route runs under it: one that replaced or closed the chat would leave the sheet
    /// with nothing behind its buttons, and one inside the chat would move what the sheet came from. Every route waits.
    private var keptSheetOfTheChat: (any CoordinatorProtocol)? {
        guard case .roomList(detailState: .some) = stateMachine.state,
              let sheet = navigationSplitCoordinator.sheetCoordinator,
              Self.isKept(sheet) else {
            return nil
        }
        return sheet
    }
    
    /// AGENT-PLATFORM (1.0.5): a route that presents a sheet of its own, which can't show over a kept one: a profile,
    /// the catalogue's chat picker or a template's post, a share, the change of owner.
    private static func needsASheetOfItsOwn(_ appRoute: AppRoute) -> Bool {
        switch appRoute {
        case .userProfile, .catalogTemplate, .share, .transferOwnership: true
        default: false
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): drops the route waiting for the kept sheet and the route still on its way (closing the
    /// sheets before it, resolving its alias, reading the catalogue). A newer route to any tab wins over them; a call
    /// screen coming up and the flow's stop (a switch, a sign-out) end them too. A route on its way when a call is
    /// answered would otherwise open its chat over the call and send the call to its bar (review 2026-12-21).
    func dropRoutesOnTheirWay() {
        routeWaitingForKeptSheet = nil
        routeOnItsWay = nil
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening): whether `route` is still the one on its way, after a wait.
    private func isStillOnItsWay(_ route: UUID) -> Bool {
        guard routeOnItsWay == route else {
            MXLog.info("Dropping a route: a newer route, a call screen or the flow's stop came while it was on its way.")
            return false
        }
        return true
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening): the room an alias route names; `nil` when it can't be resolved, which is said,
    /// or when the route was dropped while it resolved.
    private func resolveAlias(_ alias: String, of route: UUID) async -> ResolvedRoomAlias? {
        let result = await userSession.clientProxy.resolveRoomAlias(alias)
        guard isStillOnItsWay(route) else { return nil }
        switch result {
        case .success(let resolved):
            return resolved
        case .failure(let error):
            showAliasFailure(error) // AGENT-PLATFORM (re-walk R8)
            return nil
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): `appRoute` waits, the only one that does, until `sheet` is no longer the split's sheet.
    private func wait(_ appRoute: AppRoute, animated: Bool, for sheet: any CoordinatorProtocol) {
        let waiting = WaitingRoute(route: appRoute, animated: animated, keptSheet: sheet)
        routeWaitingForKeptSheet = waiting
        watchKeptSheet(for: waiting.id)
    }
    
    /// AGENT-PLATFORM (1.0.5): watches the split's sheet while the route `waitingID` waits for its kept sheet to go,
    /// however it goes (its own button, a swipe where allowed, its flow's end), or to stop being kept (the review back
    /// on its chooser). A newer route, or a drop, ends the watch.
    private func watchKeptSheet(for waitingID: UUID) {
        withObservationTracking {
            if let sheet = navigationSplitCoordinator.sheetCoordinator {
                _ = Self.isKept(sheet)
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let waiting = routeWaitingForKeptSheet, waiting.id == waitingID else { return }
                if let sheet = waiting.keptSheet, navigationSplitCoordinator.sheetCoordinator === sheet, Self.isKept(sheet) {
                    watchKeptSheet(for: waitingID) // Still up, still kept.
                } else {
                    handleRouteWaitingForKeptSheet()
                }
            }
        }
    }
    
    private static func isKept(_ sheet: any CoordinatorProtocol) -> Bool {
        NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>.modalRefusesToBeClosedByACall(sheet)
    }
    
    /// AGENT-PLATFORM (1.0.5): the route that waited, once the kept sheet is gone. It comes a moment later, so the
    /// sheet's dismissal is over before another presents (as `clearPresentedSheets` waits), unless a newer route or a
    /// `clearRoute` came meanwhile. It waits again if a kept sheet is up by then.
    private func handleRouteWaitingForKeptSheet() {
        guard let waiting = routeWaitingForKeptSheet else { return }
        Task { [weak self] in // AGENT-PLATFORM (1.0.5, hardening): a flow stopped meanwhile isn't kept for it.
            try? await Task.sleep(for: .seconds(0.25))
            guard let self, routeWaitingForKeptSheet?.id == waiting.id else { return }
            MXLog.info("The kept sheet closed, handling the route that waited for it.")
            await asyncHandleAppRoute(waiting.route, animated: waiting.animated)
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): a chat (or a space) that ended itself, left or banned from under a sheet it presented,
    /// takes that sheet with it: its buttons would do nothing, and a route waiting for it would wait for ever. On the
    /// room list the split's sheet can only be the chat's; under the chats' own sheet states it is theirs, and stays.
    private func closeTheSheetOfAnEndedChat(from fromState: ChatsTabFlowCoordinatorStateMachine.State) {
        guard case .roomList = fromState, navigationSplitCoordinator.sheetCoordinator != nil else { return }
        MXLog.info("Closing the sheet of a chat that ended.")
        navigationSplitCoordinator.setSheetCoordinator(nil)
    }
    
    /// AGENT-PLATFORM (1.0.5): closes `sheet` only while it is the one up, as `closeSpiralIdentityReview` does.
    private func closeSheet(_ sheet: NavigationStackCoordinator?) {
        guard let sheet, navigationSplitCoordinator.sheetCoordinator === sheet else { return }
        navigationSplitCoordinator.setSheetCoordinator(nil)
    }
    
    // swiftlint:disable:next function_body_length // AGENT-PLATFORM: Spiral's routes on top of upstream's.
    private func setupStateMachine() {
        stateMachine.addTransitionHandler { [weak self] context in
            guard let self else { return }
            
            let userInfo = context.userInfo as? ChatsTabFlowCoordinatorStateMachine.EventUserInfo
            let animated = userInfo?.animated ?? true
            
            switch (context.fromState, context.event, context.toState) {
            case (.initial, .start, .roomList):
                presentHomeScreen()
            // AGENT-PLATFORM (1.0.5): also under a kept sheet (`keepsItsSheetOverTheRoomList`), whose state follows the chat.
            case(let fromState, .selectRoom(let roomID, let via, let entryPoint), _) where fromState.keepsTheRoomList:
                handleSelectRoomTransition(roomID: roomID, via: via, entryPoint: entryPoint, detailState: fromState.detailState, animated: animated)
            case(let fromState, .deselectRoom, _) where fromState.keepsTheRoomList:
                closeTheSheetOfAnEndedChat(from: fromState) // AGENT-PLATFORM (1.0.5)
                dismissRoomFlow(animated: animated)
                
            case(let fromState, .startSpaceFlow, _) where fromState.keepsTheRoomList:
                guard let spaceRoomListProxy = userInfo?.spaceRoomListProxy else { fatalError("A space room list proxy is required.") }
                startSpaceFlow(spaceRoomListProxy: spaceRoomListProxy, animated: animated)
            case (let fromState, .finishedSpaceFlow, _) where fromState.keepsTheRoomList:
                closeTheSheetOfAnEndedChat(from: fromState) // AGENT-PLATFORM (1.0.5)
                dismissSpaceFlow(animated: animated)
                
            case (.roomList, .feedbackScreen, .feedbackScreen):
                bugReportFlowCoordinator = BugReportFlowCoordinator(parameters: .init(flow: .userSession(userSession),
                                                                                      presentationMode: .sheet(sidebarNavigationStackCoordinator),
                                                                                      bugReportService: flowParameters.bugReportService,
                                                                                      bugReportHook: userSession.userHooks.bugReportHook,
                                                                                      userIndicatorController: flowParameters.userIndicatorController))
                bugReportFlowCoordinator?.actionsPublisher.sink { [weak self] action in
                    switch action {
                    case .complete:
                        self?.stateMachine.processEvent(.dismissedFeedbackScreen)
                    }
                }
                .store(in: &cancellables)
                
                bugReportFlowCoordinator?.start()
            case (.feedbackScreen, .dismissedFeedbackScreen, .roomList):
                break
                
            case (.roomList, .showRecoveryKeyScreen, .recoveryKeyScreen):
                presentRecoveryKeyScreen(animated: animated)
            case (.recoveryKeyScreen, .dismissedRecoveryKeyScreen, .roomList):
                break
                
            case (.roomList, .startEncryptionResetFlow, .encryptionResetFlow):
                startEncryptionResetFlow(animated: animated)
            case (.encryptionResetFlow, .finishedEncryptionResetFlow, .roomList):
                encryptionResetFlowCoordinator = nil
                
            case (.roomList, .startStartChatFlow, .startChatFlow):
                startStartChatFlow(animated: animated)
            case (.startChatFlow, .finishedStartChatFlow, .roomList):
                startChatFlowCoordinator = nil
                
            case (.roomList, .showRoomDirectorySearchScreen, .roomDirectorySearchScreen):
                presentRoomDirectorySearch()
            case (.roomDirectorySearchScreen, .dismissedRoomDirectorySearchScreen, .roomList):
                break // AGENT-PLATFORM (1.0.2): sent by the cover's dismissal
                
            case (_, .showUserProfileScreen(let userID), .userProfileScreen):
                presentUserProfileScreen(userID: userID, animated: animated)
            case (.userProfileScreen, .dismissedUserProfileScreen, .roomList):
                break
                
            case (.roomList, .presentReportRoomScreen(let roomID), .reportRoomScreen):
                Task { await self.presentReportRoom(for: roomID) }
            case (.reportRoomScreen, .dismissedReportRoomScreen, .roomList):
                break
                
            case (.roomList, .presentDeclineAndBlockScreen(let userID, let roomID), .declineAndBlockUserScreen):
                presentDeclineAndBlockScreen(userID: userID, roomID: roomID)
            case (.declineAndBlockUserScreen, .dismissedDeclineAndBlockScreen, .roomList):
                break
                
            case (.roomList, .presentTransferOwnershipScreen(let roomID), .transferOwnershipScreen):
                Task { await self.presentTransferOwnershipScreen(roomID: roomID) }
            case (.transferOwnershipScreen, .dismissedTransferOwnershipScreen, .roomList):
                break
                
            // AGENT-PLATFORM (decision 111): Spiral's chat picker, for a catalogue link.
            case (.roomList(let roomListSelectedRoomID), .showCatalogRoomList, .catalogRoomList(let templateID)):
                presentCatalogRoomSelectionScreen(templateID: templateID, clearingRoom: roomListSelectedRoomID != nil, animated: animated)
            case (.catalogRoomList, .dismissedCatalogRoomList, .roomList):
                navigationSplitCoordinator.setSheetCoordinator(nil)
                
            default:
                fatalError("Unknown transition: \(context)")
            }
        }
        
        stateMachine.addTransitionHandler { [weak self] context in
            guard context.toState.keepsTheRoomList else { return } // AGENT-PLATFORM (1.0.5): a kept sheet's states too
            switch context.toState.detailState {
            case .room(let detailStateRoomID):
                self?.selectedRoomSubject.send(detailStateRoomID)
            case .space:
                // We don't show joined spaces in the room list yet so clear the selected room when accepting a space invite.
                self?.selectedRoomSubject.send(nil)
            case nil:
                self?.selectedRoomSubject.send(nil)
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
    
    private func handleSelectRoomTransition(roomID: String, via: [String], entryPoint: RoomFlowCoordinatorEntryPoint, detailState: ChatsTabFlowCoordinatorStateMachine.DetailState?, animated: Bool) {
        if case .room(roomID) = detailState,
           !entryPoint.isEventID, // Don't reuse the existing room so the live timeline is hidden while the detached timeline is loading.
           let roomFlowCoordinator {
            let route: AppRoute = switch entryPoint {
            case .room: .room(roomID: roomID, via: via)
            case .roomDetails: .roomDetails(roomID: roomID)
            case .eventID(let eventID): .event(eventID: eventID, roomID: roomID, via: via) // ignored.
            case .share(let payload): .share(payload)
            case .catalogTemplate(let templateID): .catalogTemplate(templateID: templateID, roomID: roomID) // AGENT-PLATFORM (decision 111)
            case .transferOwnership: .transferOwnership(roomID: roomID)
            case .thread(let rootEventID, let focusEventID): .thread(roomID: roomID, threadRootEventID: rootEventID, focusEventID: focusEventID)
            }
            roomFlowCoordinator.handleAppRoute(route, animated: animated)
        } else {
            if case .space = detailState {
                dismissRoomFlow(animated: animated)
            }
            startRoomFlow(roomID: roomID,
                          via: via,
                          entryPoint: entryPoint,
                          detached: false,
                          animated: animated)
        }
        // AGENT-PLATFORM (Brief 0067): Spiral's call overlay is on the tab bar, so this flow still minimises it (upstream's root flow does).
        actionsSubject.send(.hideCallScreenOverlay) // Turn any active call into a PiP so that navigation from a notification is visible to the user.
    }
    
    private func setupObservers() {
        userSession.clientProxy.actionsPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .receivedDecryptionError(let info):
                    processDecryptionError(info)
                default:
                    break
                }
            }
            .store(in: &cancellables)
    }
    
    private func processDecryptionError(_ info: UnableToDecryptInfo) {
        let timeToDecryptMs: Int
        if let unsignedTimeToDecryptMs = info.timeToDecryptMs {
            timeToDecryptMs = Int(unsignedTimeToDecryptMs)
        } else {
            timeToDecryptMs = -1
        }
        
        let errorName: AnalyticsEvent.Error.Name = switch info.cause {
        case .unknown: .OlmKeysNotSentError
        case .unknownDevice, .unsignedDevice: .ExpectedSentByInsecureDevice
        case .verificationViolation: .ExpectedVerificationViolation
        case .sentBeforeWeJoined: .ExpectedDueToMembership
        case .historicalMessageAndBackupIsDisabled, .historicalMessageAndDeviceIsUnverified: .HistoricalMessage
        case .withheldForUnverifiedOrInsecureDevice: .RoomKeysWithheldForUnverifiedDevice
        case .withheldBySender: .OlmKeysNotSentError
        case .malformed: .UnknownError // TBC: Should we add an error for this?
        }
        
        flowParameters.analytics.trackError(context: nil,
                                            domain: .E2EE,
                                            name: errorName,
                                            timeToDecryptMillis: timeToDecryptMs,
                                            eventLocalAgeMillis: Int(truncatingIfNeeded: info.eventLocalAgeMillis),
                                            isFederated: info.ownHomeserver != info.senderHomeserver,
                                            isMatrixDotOrg: info.ownHomeserver == "matrix.org",
                                            userTrustsOwnIdentity: info.userTrustsOwnIdentity,
                                            wasVisibleToUser: nil)
    }
    
    private func presentHomeScreen() {
        let parameters = HomeScreenCoordinatorParameters(userSession: userSession,
                                                         availableSessionsPublisher: flowParameters.availableSessionsPublisher,
                                                         bugReportService: flowParameters.bugReportService,
                                                         selectedRoomPublisher: selectedRoomSubject.asCurrentValuePublisher(),
                                                         analyticsService: flowParameters.analytics,
                                                         userIndicatorController: flowParameters.userIndicatorController,
                                                         searchContext: searchContext) // AGENT-PLATFORM (Brief 0083, question 343)
        let coordinator = HomeScreenCoordinator(parameters: parameters)
        
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .presentRoom(let roomID):
                    handleAppRoute(.room(roomID: roomID, via: []), animated: true)
                case .detachRoom(let roomID):
                    startRoomFlow(roomID: roomID, via: [], entryPoint: .room, detached: true, animated: true)
                case .presentRoomDetails(let roomID):
                    handleAppRoute(.roomDetails(roomID: roomID), animated: true)
                case .presentReportRoom(let roomID):
                    stateMachine.processEvent(.presentReportRoomScreen(roomID: roomID))
                case .presentSpace(let spaceRoomListProxy):
                    stateMachine.processEvent(.startSpaceFlow, userInfo: .init(animated: true, spaceRoomListProxy: spaceRoomListProxy))
                case .roomLeft(let roomID):
                    if case .roomList(detailState: .room(let detailStateRoomID)) = stateMachine.state,
                       detailStateRoomID == roomID {
                        clearRoute(animated: true)
                    }
                case .presentFeedbackScreen:
                    stateMachine.processEvent(.feedbackScreen)
                case .presentRecoveryKeyScreen:
                    stateMachine.processEvent(.showRecoveryKeyScreen)
                case .presentEncryptionResetScreen:
                    stateMachine.processEvent(.startEncryptionResetFlow)
                case .presentStartChatScreen:
                    stateMachine.processEvent(.startStartChatFlow)
                case .addAccount:
                    actionsSubject.send(.addAccount)
                case .presentDeclineAndBlock(let userID, let roomID):
                    stateMachine.processEvent(.presentDeclineAndBlockScreen(userID: userID, roomID: roomID))
                case .transferOwnership(let roomIdentifier):
                    handleAppRoute(.transferOwnership(roomID: roomIdentifier), animated: true)
                }
            }
            .store(in: &cancellables)
        
        sidebarNavigationStackCoordinator.setRootCoordinator(coordinator)
    }
    
    private func presentReportRoom(for roomID: String) async {
        guard let roomProxyType = await userSession.clientProxy.roomForIdentifier(roomID),
              case let .joined(roomProxy) = roomProxyType else {
            MXLog.error("Failed to get room proxy for room: \(roomID)")
            return
        }
        
        let navigationStackCoordinator = NavigationStackCoordinator()
        let coordinator = ReportRoomScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                                        userIndicatorController: flowParameters.userIndicatorController))
        coordinator.actionsPublisher.sink { [weak self, weak navigationStackCoordinator] action in
            guard let self else { return }
            switch action {
            case .dismiss(let shouldLeaveRoom):
                closeSheet(navigationStackCoordinator) // AGENT-PLATFORM (1.0.5): its own, not whatever is up
                // AGENT-PLATFORM (1.0.5): after the form's close, which puts the state back on the room list; while
                // the form's own state was up the check never matched, and the left room's chat beside it stayed.
                if shouldLeaveRoom,
                   case .roomList(detailState: .room(let detailStateRoomID)) = stateMachine.state,
                   detailStateRoomID == roomID {
                    clearRoute(animated: true)
                }
            }
        }
        .store(in: &cancellables)
        navigationStackCoordinator.setRootCoordinator(coordinator)
        navigationSplitCoordinator.setSheetCoordinator(navigationStackCoordinator) { [weak self] in
            self?.stateMachine.processEvent(.dismissedReportRoomScreen)
        }
    }
    
    private func presentDeclineAndBlockScreen(userID: String, roomID: String) {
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
                closeSheet(stackCoordinator) // AGENT-PLATFORM (1.0.5): its own, not whatever is up
                // AGENT-PLATFORM (1.0.5): the declined invite's preview beside the list goes, as Report the room's
                // left chat does.
                if hasDeclined,
                   case .roomList(detailState: .room(let detailStateRoomID)) = stateMachine.state,
                   detailStateRoomID == roomID {
                    clearRoute(animated: true)
                }
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        navigationSplitCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.processEvent(.dismissedDeclineAndBlockScreen)
        }
    }
    
    private func presentTransferOwnershipScreen(roomID: String) async {
        guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) else {
            return
        }
        // The screen requires listening to the membership state changes
        await roomProxy.subscribeForUpdates()
        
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
                navigationSplitCoordinator.setSheetCoordinator(nil)
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        navigationSplitCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.stateMachine.processEvent(.dismissedTransferOwnershipScreen)
        }
    }
    
    // MARK: Room Flow
    
    private func startRoomFlow(roomID: String,
                               via: [String],
                               entryPoint: RoomFlowCoordinatorEntryPoint,
                               detached: Bool,
                               animated: Bool) {
        let navigationStackCoordinator = NavigationStackCoordinator(navigationSplitCoordinator: detached ? nil : navigationSplitCoordinator)
        
        let coordinator = RoomFlowCoordinator(roomID: roomID,
                                              isChildFlow: false,
                                              navigationStackCoordinator: navigationStackCoordinator,
                                              flowParameters: flowParameters)
        
        coordinator.actions.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .presentCallScreen(let roomProxy, let isVoiceCall):
                actionsSubject.send(.showCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
            case .presentAIConsentSettings: // AGENT-PLATFORM (decision 150)
                actionsSubject.send(.showAIConsentSettings)
            case .presentAgentsTab: // AGENT-PLATFORM (question 412)
                actionsSubject.send(.showAgentsTab)
            case .verifyUser(let userID):
                actionsSubject.send(.sessionVerification(.userInitiator(userID: userID)))
            case .continueWithSpaceFlow(let spaceRoomListProxy):
                stateMachine.processEvent(.startSpaceFlow, userInfo: .init(animated: false, spaceRoomListProxy: spaceRoomListProxy))
            case .finished:
                stateMachine.processEvent(.deselectRoom)
            }
        }
        .store(in: &cancellables)
        
        if detached {
            flowParameters.windowManager.registerCoordinator(navigationStackCoordinator,
                                                             flowCoordinator: coordinator,
                                                             forWindowType: .room(roomID: roomID))
        } else {
            roomFlowCoordinator = coordinator
            navigationSplitCoordinator.setDetailCoordinator(navigationStackCoordinator, animated: animated)
        }
        
        switch entryPoint {
        case .room:
            coordinator.handleAppRoute(.room(roomID: roomID, via: via), animated: animated)
        case .eventID(let eventID):
            coordinator.handleAppRoute(.event(eventID: eventID, roomID: roomID, via: via), animated: animated)
        case .roomDetails:
            coordinator.handleAppRoute(.roomDetails(roomID: roomID), animated: animated)
        case .share(let payload):
            coordinator.handleAppRoute(.share(payload), animated: animated)
        case .catalogTemplate(let templateID): // AGENT-PLATFORM (decision 111)
            coordinator.handleAppRoute(.catalogTemplate(templateID: templateID, roomID: roomID), animated: animated)
        case .transferOwnership:
            coordinator.handleAppRoute(.transferOwnership(roomID: roomID), animated: animated)
        case .thread(let rootEventID, let focusEventID):
            coordinator.handleAppRoute(.thread(roomID: roomID, threadRootEventID: rootEventID, focusEventID: focusEventID), animated: animated)
        }
        
        Task {
            let _ = await userSession.clientProxy.trackRecentlyVisitedRoom(roomID)
            
            userSession.notificationService.removeDeliveredMessageNotifications(for: roomID)
        }
    }
    
    private func dismissRoomFlow(animated: Bool) {
        // THIS MUST BE CALLED *AFTER* THE FLOW HAS TIDIED UP THE STACK OR IT CAN CAUSE A CRASH.
        navigationSplitCoordinator.setDetailCoordinator(nil, animated: animated)
        roomFlowCoordinator = nil
    }
    
    // MARK: Space Flow
    
    private func startSpaceFlow(spaceRoomListProxy: SpaceRoomListProxyProtocol, animated: Bool) {
        let navigationStackCoordinator = NavigationStackCoordinator(navigationSplitCoordinator: navigationSplitCoordinator)
        let coordinator = SpaceFlowCoordinator(entryPoint: .space(spaceRoomListProxy),
                                               spaceServiceProxy: userSession.clientProxy.spaceService,
                                               isChildFlow: false,
                                               navigationStackCoordinator: navigationStackCoordinator,
                                               flowParameters: flowParameters)
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .presentCallScreen(let roomProxy, let isVoiceCall):
                    actionsSubject.send(.showCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
                case .presentAIConsentSettings: // AGENT-PLATFORM (decision 150)
                    actionsSubject.send(.showAIConsentSettings)
                case .presentAgentsTab: // AGENT-PLATFORM (question 412)
                    actionsSubject.send(.showAgentsTab)
                case .verifyUser(let userID):
                    actionsSubject.send(.sessionVerification(.userInitiator(userID: userID)))
                case .finished:
                    stateMachine.processEvent(.finishedSpaceFlow)
                }
            }
            .store(in: &cancellables)
        
        spaceFlowCoordinator = coordinator
        
        navigationSplitCoordinator.setDetailCoordinator(navigationStackCoordinator, animated: animated)
        
        coordinator.start()
    }
    
    private func dismissSpaceFlow(animated: Bool) {
        // Based on dismissRoomFlow, past me was very insistent that this must happen after the flow has tidied the stack 😅.
        navigationSplitCoordinator.setDetailCoordinator(nil, animated: animated)
        roomFlowCoordinator = nil
    }
    
    // MARK: Start Chat
    
    private func startStartChatFlow(animated: Bool) {
        let navigationStackCoordinator = NavigationStackCoordinator()
        let coordinator = StartChatFlowCoordinator(entryPoint: .startChat,
                                                   userDiscoveryService: UserDiscoveryService(clientProxy: userSession.clientProxy),
                                                   navigationStackCoordinator: navigationStackCoordinator,
                                                   flowParameters: flowParameters)
        
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .finished(let result):
                    navigationSplitCoordinator.setSheetCoordinator(nil)
                    
                    switch result {
                    case .room(let roomID):
                        stateMachine.processEvent(.selectRoom(roomID: roomID, via: [], entryPoint: .room))
                    case .space(let spaceRoomListProxy):
                        // This also automatically handles selecting the space.
                        stateMachine.processEvent(.selectRoom(roomID: spaceRoomListProxy.id, via: [], entryPoint: .room))
                    case .cancelled:
                        break
                    }
                case .showRoomDirectory:
                    navigationSplitCoordinator.setSheetCoordinator(nil)
                    stateMachine.processEvent(.showRoomDirectorySearchScreen)
                case .showUserProfile(let userID): // AGENT-PLATFORM (Brief 0073).
                    navigationSplitCoordinator.setSheetCoordinator(nil)
                    handleAppRoute(.userProfile(userID: userID), animated: true)
                case .fromProfile(let action): // AGENT-PLATFORM (1.0.5): the chat or the call shows under the sheet.
                    navigationSplitCoordinator.setSheetCoordinator(nil)
                    actionsSubject.send(.fromProfile(action))
                }
            }
            .store(in: &cancellables)
        
        startChatFlowCoordinator = coordinator
        coordinator.start()
        
        navigationSplitCoordinator.setSheetCoordinator(navigationStackCoordinator, animated: animated) { [weak self] in
            self?.stateMachine.processEvent(.finishedStartChatFlow)
        }
    }
    
    // MARK: Secure backup
    
    private func presentRecoveryKeyScreen(animated: Bool) {
        let sheetNavigationStackCoordinator = NavigationStackCoordinator()
        let parameters = SecureBackupRecoveryKeyScreenCoordinatorParameters(secureBackupController: userSession.clientProxy.secureBackupController,
                                                                            userIndicatorController: flowParameters.userIndicatorController,
                                                                            isModallyPresented: true)
        
        let coordinator = userSession.userHooks.recoveryKeyScreenHook.makeCoordinator(parameters: parameters, isCheckingKey: false)
        coordinator.actions.sink { [weak self, weak sheetNavigationStackCoordinator] action in
            guard let self else { return }
            switch action {
            case .complete:
                closeSheet(sheetNavigationStackCoordinator) // AGENT-PLATFORM (1.0.5): its own, not whatever is up
            }
        }
        .store(in: &cancellables)
        
        sheetNavigationStackCoordinator.setRootCoordinator(coordinator)
        
        navigationSplitCoordinator.setSheetCoordinator(sheetNavigationStackCoordinator, animated: animated) { [weak self] in
            self?.stateMachine.processEvent(.dismissedRecoveryKeyScreen)
        }
    }
    
    private func startEncryptionResetFlow(animated: Bool) {
        let sheetNavigationStackCoordinator = NavigationStackCoordinator()
        let parameters = EncryptionResetFlowCoordinatorParameters(userSession: userSession,
                                                                  appMediator: flowParameters.appMediator,
                                                                  userIndicatorController: flowParameters.userIndicatorController,
                                                                  navigationStackCoordinator: sheetNavigationStackCoordinator,
                                                                  windowManger: flowParameters.windowManager)
        
        let coordinator = EncryptionResetFlowCoordinator(parameters: parameters)
        coordinator.actionsPublisher.sink { [weak self, weak sheetNavigationStackCoordinator] action in
            guard let self else { return }
            switch action {
            case .resetComplete:
                closeSheet(sheetNavigationStackCoordinator) // AGENT-PLATFORM (1.0.5): its own, not whatever is up
            case .cancel:
                closeSheet(sheetNavigationStackCoordinator) // AGENT-PLATFORM (1.0.5)
            case .logoutWithoutConfirmation:
                // Signing out is only offered when resetting is the user's only option, which can't be the case when started from here.
                MXLog.error("Unexpected sign out request from the encryption reset flow.")
                fatalError("The encryption reset flow shouldn't offer signing out when started from the chats tab.")
            }
        }
        .store(in: &cancellables)
        
        coordinator.start()
        encryptionResetFlowCoordinator = coordinator
        
        navigationSplitCoordinator.setSheetCoordinator(sheetNavigationStackCoordinator, animated: animated) { [weak self] in
            self?.stateMachine.processEvent(.finishedEncryptionResetFlow)
        }
    }
    
    // MARK: Room Directory Search
    
    private func presentRoomDirectorySearch() {
        let coordinator = RoomDirectorySearchScreenCoordinator(parameters: .init(userSession: userSession,
                                                                                 userIndicatorController: flowParameters.userIndicatorController))
        
        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .selectAlias(let alias):
                navigationSplitCoordinator.setFullScreenCoverCoordinator(nil)
                handleAppRoute(.roomAlias(alias), animated: true)
            case .selectRoomID(let roomID):
                navigationSplitCoordinator.setFullScreenCoverCoordinator(nil)
                handleAppRoute(.room(roomID: roomID, via: []), animated: true)
            case .dismiss:
                navigationSplitCoordinator.setFullScreenCoverCoordinator(nil)
            }
        }
        .store(in: &cancellables)
        
        // AGENT-PLATFORM (1.0.2, review of 93d0663ef): the state follows the cover however it goes. A call
        // screen coming up closes it too, and the state used to stay on the directory, so no chat opened again.
        navigationSplitCoordinator.setFullScreenCoverCoordinator(coordinator) { [weak self] in
            self?.stateMachine.processEvent(.dismissedRoomDirectorySearchScreen)
        }
    }
    
    // MARK: User Profile
    
    private func presentUserProfileScreen(userID: String, animated: Bool) {
        clearRoute(animated: animated)
        
        let navigationStackCoordinator = NavigationStackCoordinator()
        let parameters = UserProfileScreenCoordinatorParameters(userID: userID,
                                                                isPresentedModally: true,
                                                                userSession: userSession,
                                                                analytics: flowParameters.analytics,
                                                                userIndicatorController: flowParameters.userIndicatorController)
        let coordinator = UserProfileScreenCoordinator(parameters: parameters)
        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .openDirectChat(let roomID):
                navigationSplitCoordinator.setSheetCoordinator(nil)
                stateMachine.processEvent(.selectRoom(roomID: roomID, via: [], entryPoint: .room))
            case .startCall(let roomProxy, let isVoiceCall):
                // A sheet stays above the call screen: without this it covers the call until Done.
                navigationSplitCoordinator.setSheetCoordinator(nil)
                actionsSubject.send(.showCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
            case .dismiss:
                navigationSplitCoordinator.setSheetCoordinator(nil)
            case .openAgentRow(let row, let card): // AGENT-PLATFORM (Brief 0083, question 359)
                startAgentRowFlow(row: row, card: card, on: navigationStackCoordinator)
            }
        }
        .store(in: &cancellables)
        
        navigationStackCoordinator.setRootCoordinator(coordinator, animated: false)
        navigationSplitCoordinator.setSheetCoordinator(navigationStackCoordinator, animated: animated) { [weak self] in
            self?.agentRowFlowCoordinator = nil // AGENT-PLATFORM (Brief 0083, question 359)
            self?.stateMachine.processEvent(.dismissedUserProfileScreen)
        }
    }
    
    /// AGENT-PLATFORM (Brief 0083, question 359): one of the owner's rows of an agent's page, inside the profile's sheet.
    func startAgentRowFlow(row: AgentPageRow, card: AgentSpaceAgentCard, on navigationStackCoordinator: NavigationStackCoordinator) {
        guard let coordinator = AgentRowFlowCoordinator(row: row,
                                                        card: card,
                                                        navigationStackCoordinator: navigationStackCoordinator,
                                                        flowParameters: flowParameters,
                                                        showOriginRoom: { [weak self] in self?.showRoomFromProfile(roomID: $0) ?? false }) else {
            MXLog.warning("ChatsTabFlowCoordinator: no agent platform: cannot open an agent's row")
            flowParameters.userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
            return
        }
        
        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .finished:
                agentRowFlowCoordinator = nil
            case .presentCallScreen(let roomProxy, let isVoiceCall):
                // A sheet stays above the call screen, as for the profile's own Call.
                navigationSplitCoordinator.setSheetCoordinator(nil)
                actionsSubject.send(.showCallScreen(roomProxy: roomProxy, isVoiceCall: isVoiceCall))
            case .presentAIConsentSettings:
                navigationSplitCoordinator.setSheetCoordinator(nil)
                actionsSubject.send(.showAIConsentSettings)
            case .presentAgentsTab: // AGENT-PLATFORM (question 412)
                navigationSplitCoordinator.setSheetCoordinator(nil)
                actionsSubject.send(.showAgentsTab)
            case .verifyUser(let userID):
                navigationSplitCoordinator.setSheetCoordinator(nil)
                actionsSubject.send(.sessionVerification(.userInitiator(userID: userID)))
            }
        }
        .store(in: &cancellables)
        
        agentRowFlowCoordinator = coordinator
        coordinator.start(animated: true)
    }
    
    /// AGENT-PLATFORM (end-stage review, 2026-11-14): a chat asked for on an agent's page in the profile's sheet, by its
    /// Message or an activity row, opens in Chats as the profile's own Message does: the sheet closes, taking the page's
    /// flow with it, and the room is selected. Pushed on the sheet's stack, the chat stayed inside the sheet.
    func showRoomFromProfile(roomID: String) -> Bool {
        navigationSplitCoordinator.setSheetCoordinator(nil)
        stateMachine.processEvent(.selectRoom(roomID: roomID, via: [], entryPoint: .room))
        return true
    }
    
    // MARK: Catalogue links (AGENT-PLATFORM, decision 111)
    
    /// A template the catalogue has asks which chat it goes to; one it
    /// doesn't have, or that this build can't run, says so and asks nothing.
    private func handleCatalogLink(templateID: String, animated: Bool, route: UUID) async {
        let resolved = await SpiralAppCatalog.resolve(templateID, from: flowParameters.userSession.userSettings.app.interactiveCatalogURL)
        guard isStillOnItsWay(route) else { return } // AGENT-PLATFORM (1.0.5, hardening)
        switch resolved {
        case .template:
            stateMachine.processEvent(.showCatalogRoomList(templateID: templateID), userInfo: .init(animated: animated))
        case .needsNewerApp:
            MXLog.info("[SpiralApp] catalogue link to \(templateID) needs a newer build")
            showLinkIndicator(title: UntranslatedL10n.screenRoomInteractivePostLinkNeedsUpdate)
        case .unknown:
            MXLog.info("[SpiralApp] catalogue link to \(templateID), which the catalogue doesn't list")
            showLinkIndicator(title: UntranslatedL10n.screenRoomInteractivePostLinkNotInCatalogue)
        case .unavailable:
            MXLog.error("[SpiralApp] catalogue unavailable for a link to \(templateID)")
            showFailureIndicator()
        }
    }
    
    /// A chat on screen is closed first, as Element's share picker did.
    private func presentCatalogRoomSelectionScreen(templateID: String, clearingRoom: Bool, animated: Bool) {
        Task {
            if clearingRoom {
                clearRoute(animated: animated)
                try? await Task.sleep(for: .seconds(1.5))
            }
            presentCatalogRoomSelectionScreen(templateID: templateID, animated: animated)
        }
    }
    
    private func presentCatalogRoomSelectionScreen(templateID: String, animated: Bool) {
        let stackCoordinator = NavigationStackCoordinator()
        let coordinator = SpiralChatPickerScreenCoordinator(parameters: .init(userSession: userSession,
                                                                              roomSummaryProvider: userSession.clientProxy.alternateRoomSummaryProvider,
                                                                              confirmTitle: L10n.actionContinue))
        
        coordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .dismiss:
                navigationSplitCoordinator.setSheetCoordinator(nil)
            case .confirm(let roomID):
                navigationSplitCoordinator.setSheetCoordinator(nil)
                stateMachine.processEvent(.selectRoom(roomID: roomID, via: [], entryPoint: .catalogTemplate(templateID)),
                                          userInfo: .init(animated: animated))
            }
        }
        .store(in: &cancellables)
        
        stackCoordinator.setRootCoordinator(coordinator)
        
        navigationSplitCoordinator.setSheetCoordinator(stackCoordinator, animated: animated) { [weak self] in
            self?.stateMachine.processEvent(.dismissedCatalogRoomList)
        }
    }
    
    /// AGENT-PLATFORM (re-walk R8): an alias nobody holds is a dead link,
    /// said the way a catalogue link to a gone template is; any other failure
    /// is an error.
    private func showAliasFailure(_ error: ClientProxyError) {
        if case .failedResolvingRoomAlias = error {
            showLinkIndicator(title: UntranslatedL10n.screenRoomAliasLinkNotFound)
        } else {
            showFailureIndicator()
        }
    }
    
    /// AGENT-PLATFORM: a link the app can't open, said in its own words.
    private func showLinkIndicator(title: String) {
        flowParameters.userIndicatorController.submitIndicator(UserIndicator(id: Self.failureIndicatorIdentifier,
                                                                             type: .toast,
                                                                             title: title))
    }
    
    // MARK: Toasts and loading indicators
    
    private static let loadingIndicatorIdentifier = "\(ChatsTabFlowCoordinator.self)-Loading"
    private static let failureIndicatorIdentifier = "\(ChatsTabFlowCoordinator.self)-Failure"
    
    private func showLoadingIndicator(delay: Duration? = nil) {
        flowParameters.userIndicatorController.submitIndicator(UserIndicator(id: Self.loadingIndicatorIdentifier,
                                                                             type: .modal,
                                                                             title: L10n.commonLoading,
                                                                             persistent: true),
                                                               delay: delay)
    }
    
    private func hideLoadingIndicator() {
        flowParameters.userIndicatorController.retractIndicatorWithId(Self.loadingIndicatorIdentifier)
    }
    
    private func showFailureIndicator() {
        flowParameters.userIndicatorController.submitIndicator(UserIndicator(id: Self.failureIndicatorIdentifier,
                                                                             type: .toast,
                                                                             title: L10n.errorUnknown,
                                                                             icon: \.close))
    }
}
