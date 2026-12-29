//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation

// AGENT-PLATFORM (Brief 0067): `CallKitServiceMock` replaces the retired `ElementCallServiceMock`.
@testable import Spiral
import Testing

@MainActor
struct ChatsTabFlowCoordinatorTests {
    var clientProxy: ClientProxyMock!
    var timelineControllerFactory: TimelineControllerFactoryMock!
    var chatsTabFlowCoordinator: ChatsTabFlowCoordinator!
    var splitCoordinator: NavigationSplitCoordinator!
    var notificationService: NotificationServiceMock!
    var userIndicatorController: UserIndicatorControllerMock! // AGENT-PLATFORM (decision 111)
    var userSession: UserSessionMock! // AGENT-PLATFORM: the agent platform is added per test
    let stateMachineFactory = PublishedStateMachineFactory()
    var securityState: CurrentValueSubject<SessionSecurityState, Never>? // AGENT-PLATFORM (1.0.5): an identity review's
    
    var detailCoordinator: CoordinatorProtocol? {
        splitCoordinator.detailCoordinator
    }
    
    var detailNavigationStack: NavigationStackCoordinator? {
        detailCoordinator as? NavigationStackCoordinator
    }
    
    init() async throws {
        // AGENT-PLATFORM (decision 111): a catalogue on disk for the catalogue links.
        let userSettings = try AppSettings.volatile(catalogURL: AppSettings.catalogueFixture(index: SpiralAppCatalogTests.index)).userSettings(for: "hi@bob")
        
        clientProxy = ClientProxyMock(.init(userID: "hi@bob", roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(.mockRooms)))))
        timelineControllerFactory = TimelineControllerFactoryMock(.init())
        
        splitCoordinator = NavigationSplitCoordinator(placeholderCoordinator: PlaceholderScreenCoordinator(hideBrandChrome: false))
        
        notificationService = NotificationServiceMock(.init())
        userIndicatorController = UserIndicatorControllerMock()
        
        userSession = UserSessionMock(.init(clientProxy: clientProxy, userSettings: userSettings, notificationService: notificationService))
        let flowParameters = CommonFlowParameters(userSession: userSession,
                                                  availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  callKitService: CallKitServiceMock(.init()),
                                                  timelineControllerFactory: timelineControllerFactory,
                                                  emojiProvider: EmojiProvider(userSettings: userSession.userSettings),
                                                  linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                                  appMediator: AppMediatorMock(.init()),
                                                  analytics: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  stateMachineFactory: stateMachineFactory,
                                                  signOutDeletedAccount: { _ in }) // AGENT-PLATFORM (1.0.4 R1)
        chatsTabFlowCoordinator = ChatsTabFlowCoordinator(navigationSplitCoordinator: splitCoordinator,
                                                          flowParameters: flowParameters)
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: nil) }
        chatsTabFlowCoordinator.start()
        try await deferred.fulfill()
    }
    
    @Test("The room route presents the room, and the room list route closes it")
    mutating func roomPresentation() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        try await process(route: .roomList, expectedState: .roomList(detailState: nil))
        #expect(detailNavigationStack?.rootCoordinator == nil)
        #expect(detailCoordinator == nil)
        
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        try await process(route: .room(roomID: "2", via: []), expectedState: .roomList(detailState: .room(roomID: "2")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        try await process(route: .roomList, expectedState: .roomList(detailState: nil))
        #expect(detailNavigationStack?.rootCoordinator == nil)
        #expect(detailCoordinator == nil)
        
        #expect(notificationService.removeDeliveredMessageNotificationsForReceivedInvocations == ["1", "1", "2"])
    }
    
    @Test("The room alias route presents the room the alias resolves to")
    mutating func roomAliasPresentation() async throws {
        clientProxy.resolveRoomAliasReturnValue = .success(.init(roomId: "1", servers: []))
        
        try await process(route: .roomAlias("#alias:matrix.org"), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        try await process(route: .roomList, expectedState: .roomList(detailState: nil))
        #expect(detailNavigationStack?.rootCoordinator == nil)
        #expect(detailCoordinator == nil)
        
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        clientProxy.resolveRoomAliasReturnValue = .success(.init(roomId: "2", servers: []))
        
        try await process(route: .room(roomID: "2", via: []), expectedState: .roomList(detailState: .room(roomID: "2")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        try await process(route: .roomList, expectedState: .roomList(detailState: nil))
        #expect(detailNavigationStack?.rootCoordinator == nil)
        #expect(detailCoordinator == nil)
        
        #expect(notificationService.removeDeliveredMessageNotificationsForReceivedInvocations == ["1", "1", "2"])
    }
    
    @Test("The room details route presents the room's details, and the room list route closes them")
    mutating func roomDetailsPresentation() async throws {
        try await process(route: .roomDetails(roomID: "1"), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomDetailsScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        try await process(route: .roomList, expectedState: .roomList(detailState: nil))
        #expect(detailNavigationStack?.rootCoordinator == nil)
        #expect(detailCoordinator == nil)
    }
    
    @Test("Presenting another room replaces the details of the previous one")
    mutating func stackUnwinding() async throws {
        try await process(route: .roomDetails(roomID: "1"), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomDetailsScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        try await process(route: .room(roomID: "2", via: []), expectedState: .roomList(detailState: .room(roomID: "2")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
    }
    
    @Test("The room details route for the details already shown changes nothing")
    mutating func noOp() async throws {
        try await process(route: .roomDetails(roomID: "1"), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomDetailsScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        let unexpectedFulfillment = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { _ in true }
        chatsTabFlowCoordinator.handleAppRoute(.roomDetails(roomID: "1"), animated: true)
        try await unexpectedFulfillment.fulfill()
        
        #expect(detailNavigationStack?.rootCoordinator is RoomDetailsScreenCoordinator)
        #expect(detailCoordinator != nil)
    }
    
    @Test("The room details route for another room replaces the details shown")
    mutating func switchToDifferentDetails() async throws {
        try await process(route: .roomDetails(roomID: "1"), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomDetailsScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        try await process(route: .roomDetails(roomID: "2"), expectedState: .roomList(detailState: .room(roomID: "2")))
        #expect(detailNavigationStack?.rootCoordinator is RoomDetailsScreenCoordinator)
        #expect(detailCoordinator != nil)
    }
    
    @Test("The room details route for the room shown pushes its details above it")
    mutating func pushDetails() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        let unexpectedFulfillment = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { _ in true }
        chatsTabFlowCoordinator.handleAppRoute(.roomDetails(roomID: "1"), animated: true)
        try await unexpectedFulfillment.fulfill()
        
        let detailStack = try #require(detailNavigationStack)
        let deferredPush = deferFulfillment(detailStack.observe(\.stackCoordinators.count)) { $0 == 1 }
        try await deferredPush.fulfill()
        
        #expect(detailStack.rootCoordinator is RoomScreenCoordinator)
        #expect(detailStack.stackCoordinators.first is RoomDetailsScreenCoordinator)
    }
    
    @Test("The room route for the room whose details are shown replaces them with the room")
    mutating func replaceDetailsWithTimeline() async throws {
        try await process(route: .roomDetails(roomID: "1"), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomDetailsScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
    }
    
    @Test("The user profile route closes the room and presents the profile as a sheet")
    mutating func userProfileClearsStack() async throws {
        try await process(route: .roomDetails(roomID: "1"), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomDetailsScreenCoordinator)
        #expect(detailCoordinator != nil)
        #expect(splitCoordinator.sheetCoordinator == nil)
        
        try await process(route: .userProfile(userID: "alice"), expectedState: .userProfileScreen)
        #expect(detailNavigationStack?.rootCoordinator == nil)
        let sheetStackCoordinator = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator, "There should be a navigation stack presented as a sheet.")
        #expect(sheetStackCoordinator.rootCoordinator is UserProfileScreenCoordinator)
    }
    
    @Test("The room route replaces the whole room stack, including pushed child rooms")
    mutating func roomClearsStack() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailNavigationStack?.stackCoordinators.isEmpty == true)
        #expect(detailCoordinator != nil)
        
        chatsTabFlowCoordinator.handleAppRoute(.childRoom(roomID: "2", via: []), animated: true)
        let detailStack = try #require(detailNavigationStack)
        let deferredPush = deferFulfillment(detailStack.observe(\.stackCoordinators.count)) { $0 == 1 }
        try await deferredPush.fulfill()
        
        #expect(detailStack.rootCoordinator is RoomScreenCoordinator)
        #expect(detailStack.stackCoordinators.first is RoomScreenCoordinator)
        
        try await process(route: .room(roomID: "3", via: []), expectedState: .roomList(detailState: .room(roomID: "3")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailNavigationStack?.stackCoordinators.isEmpty == true)
        #expect(detailCoordinator != nil)
    }
    
    @Test("Event routes focus their event, pushing child events and replacing the room for other events")
    mutating func eventRoutes() async throws {
        // A regular event route should set its room as the root of the stack and focus on the event.
        try await process(route: .event(eventID: "1", roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailNavigationStack?.stackCoordinators.isEmpty == true)
        #expect(detailCoordinator != nil)
        #expect(timelineControllerFactory.buildTimelineControllerRoomProxyInitialFocussedEventIDTimelineItemFactoryMediaProviderCallsCount == 1)
        #expect(timelineControllerFactory.buildTimelineControllerRoomProxyInitialFocussedEventIDTimelineItemFactoryMediaProviderReceivedArguments?.initialFocussedEventID == "1")
        
        // A child event route should push a new room screen onto the stack and focus on the event.
        chatsTabFlowCoordinator.handleAppRoute(.childEvent(eventID: "2", roomID: "2", via: []), animated: true)
        let detailStack = try #require(detailNavigationStack)
        let deferredPush = deferFulfillment(detailStack.observe(\.stackCoordinators.count)) { $0 == 1 }
        try await deferredPush.fulfill()
        
        #expect(detailStack.rootCoordinator is RoomScreenCoordinator)
        #expect(detailStack.stackCoordinators.count == 1)
        #expect(detailStack.stackCoordinators.first is RoomScreenCoordinator)
        #expect(timelineControllerFactory.buildTimelineControllerRoomProxyInitialFocussedEventIDTimelineItemFactoryMediaProviderCallsCount == 2)
        #expect(timelineControllerFactory.buildTimelineControllerRoomProxyInitialFocussedEventIDTimelineItemFactoryMediaProviderReceivedArguments?.initialFocussedEventID == "2")
        
        // A subsequent regular event route should clear the stack and set the new room as the root of the stack.
        try await process(route: .event(eventID: "3", roomID: "3", via: []), expectedState: .roomList(detailState: .room(roomID: "3")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailNavigationStack?.stackCoordinators.isEmpty == true)
        #expect(detailCoordinator != nil)
        #expect(timelineControllerFactory.buildTimelineControllerRoomProxyInitialFocussedEventIDTimelineItemFactoryMediaProviderCallsCount == 3)
        #expect(timelineControllerFactory.buildTimelineControllerRoomProxyInitialFocussedEventIDTimelineItemFactoryMediaProviderReceivedArguments?.initialFocussedEventID == "3")
        
        // A regular event route for the same room should set a new instance of the room as the root of the stack.
        try await process(route: .event(eventID: "4", roomID: "3", via: []), expectedState: .roomList(detailState: .room(roomID: "3")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailNavigationStack?.stackCoordinators.isEmpty == true)
        #expect(detailCoordinator != nil)
        #expect(timelineControllerFactory.buildTimelineControllerRoomProxyInitialFocussedEventIDTimelineItemFactoryMediaProviderCallsCount == 4)
        #expect(timelineControllerFactory.buildTimelineControllerRoomProxyInitialFocussedEventIDTimelineItemFactoryMediaProviderReceivedArguments?.initialFocussedEventID == "4",
                "A new timeline should be created for the same room ID, so that the screen isn't stale while loading.")
    }
    
    @Test("Sharing media to a room opens the room with an upload preview")
    mutating func shareMediaRouteWithRoom() async throws {
        try await process(route: .event(eventID: "1", roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        
        let sharePayload: ShareExtensionPayload = .mediaFiles(roomID: "2", mediaFiles: [.init(url: .picturesDirectory, suggestedName: nil)])
        try await process(route: .share(sharePayload),
                          expectedState: .roomList(detailState: .room(roomID: "2")))
        
        let deferredSheet = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try await deferredSheet.fulfill()
        
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(splitCoordinator.sheetCoordinator is MediaUploadPreviewScreenCoordinator)
    }
    
    @Test("Sharing text to a room opens the room without an upload preview")
    mutating func shareTextRouteWithRoom() async throws {
        try await process(route: .event(eventID: "1", roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        
        let sharePayload: ShareExtensionPayload = .text(roomID: "2", text: "Important text")
        try await process(route: .share(sharePayload),
                          expectedState: .roomList(detailState: .room(roomID: "2")))
        
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(splitCoordinator.sheetCoordinator == nil, "The media upload sheet shouldn't be shown when sharing text.")
    }
    
    // MARK: - AGENT-PLATFORM: catalogue links (decision 111)
    
    /// A template the catalogue has asks which chat it goes to; the chat
    /// picked opens with the catalogue link as its entry point.
    @Test
    mutating func aCatalogueLinkAsksWhichChat() async throws {
        let deferredSheet = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try await process(route: .catalogTemplate(templateID: "poll", roomID: nil), expectedState: .catalogRoomList(templateID: "poll"))
        try await deferredSheet.fulfill()
        #expect((splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator is SpiralChatPickerScreenCoordinator)
        
        // What the picker's confirm sends, once the picker is gone.
        let deferredDismissal = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: nil) }
        splitCoordinator.setSheetCoordinator(nil)
        try await deferredDismissal.fulfill()
        try await process(route: .catalogTemplate(templateID: "poll", roomID: "2"), expectedState: .roomList(detailState: .room(roomID: "2")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
    }
    
    /// Gone from the catalogue: a toast, no picker.
    @Test
    mutating func aLinkToATemplateTheCatalogueLacksAsksNothing() async throws {
        try await processCatalogueLinkExpectingToast(templateID: "nosuch", toast: UntranslatedL10n.screenRoomInteractivePostLinkNotInCatalogue)
    }
    
    /// For a runtime this build predates: update, not gone (decision 96).
    @Test
    mutating func aLinkToATemplateForANewerBuildAsksForAnUpdate() async throws {
        try await processCatalogueLinkExpectingToast(templateID: "later", toast: UntranslatedL10n.screenRoomInteractivePostLinkNeedsUpdate)
    }
    
    // MARK: - AGENT-PLATFORM: dead alias links (re-walk R8)
    
    /// A `/c/` link to an alias no chat holds says so, the way a dead
    /// catalogue link does — not silence, and not "unknown error".
    @Test
    mutating func aLinkToAnAliasNobodyHoldsSaysSo() async throws {
        clientProxy.resolveRoomAliasReturnValue = .failure(.failedResolvingRoomAlias)
        try await processExpectingToast(route: .roomAlias("#nope:spiral.md"), toast: UntranslatedL10n.screenRoomAliasLinkNotFound)
    }
    
    /// A lookup that failed is not a dead link.
    @Test
    mutating func aFailedAliasLookupIsAnError() async throws {
        clientProxy.resolveRoomAliasReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        try await processExpectingToast(route: .roomAlias("#room:spiral.md"), toast: L10n.errorUnknown)
    }
    
    /// AGENT-PLATFORM (end-stage review, 2026-11-14): a chat asked for on an agent's page in a profile's sheet, by its
    /// Message or an activity row, opens in Chats as the profile's own Message does; the sheet and the page's flow go.
    @Test
    mutating func aChatFromAnAgentsPageInAProfileOpensInChats() async throws {
        try await process(route: .userProfile(userID: "alice"), expectedState: .userProfileScreen)
        // The platform the agent's page needs, added once the profile has read the session.
        let agentPlatformService = AgentPlatformServiceMock()
        agentPlatformService.fetchAgentUsageAgentIDReturnValue = .failure(.serverError(status: 503))
        agentPlatformService.listMyPersonalAgentsReturnValue = AgentsRead.agents(count: 1).result // the chat it opens
        agentPlatformService.fetchRoomToolsRoomIDReturnValue = .success(.init(roomID: "1", agents: []))
        userSession.agentPlatformService = agentPlatformService
        userSession.agentsStore = AgentsStore.standalone(service: agentPlatformService)
        let sheetStack = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        let pushed = deferFulfillment(sheetStack.observe(\.stackCoordinators.count)) { $0 == 1 }
        chatsTabFlowCoordinator.startAgentRowFlow(row: .usage, card: AgentProfileMock.assistant, on: sheetStack)
        try await pushed.fulfill()
        #expect(chatsTabFlowCoordinator.agentRowFlowCoordinator != nil)
        
        let selected = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "1")) }
        #expect(chatsTabFlowCoordinator.showRoomFromProfile(roomID: "1"))
        try await selected.fulfill()
        
        #expect(splitCoordinator.sheetCoordinator == nil)
        #expect(!(sheetStack.stackCoordinators.last is RoomScreenCoordinator), "nothing pushed inside the sheet")
        let end = Date().addingTimeInterval(1)
        while chatsTabFlowCoordinator.agentRowFlowCoordinator != nil, Date() < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(chatsTabFlowCoordinator.agentRowFlowCoordinator == nil)
    }
    
    private func processCatalogueLinkExpectingToast(templateID: String, toast: String) async throws {
        try await processExpectingToast(route: .catalogTemplate(templateID: templateID, roomID: nil), toast: toast)
    }
    
    private func processExpectingToast(route: AppRoute, toast: String) async throws {
        let titles = PassthroughSubject<String, Never>()
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in titles.send(indicator.title) }
        var states: [ChatsTabFlowCoordinatorStateMachine.State] = []
        let cancellable = stateMachineFactory.chatsTabFlowStatePublisher.sink { states.append($0) }
        defer { cancellable.cancel() }
        let deferredToast = deferFulfillment(titles) { $0 == toast }
        
        chatsTabFlowCoordinator.handleAppRoute(route, animated: true)
        try await deferredToast.fulfill()
        
        #expect(states.isEmpty, "no chat picker, no room")
        #expect(splitCoordinator.sheetCoordinator == nil)
    }
    
    @Test("Clearing the route closes the flow's sheet and the open room")
    mutating func clearRoute() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        try await process(route: .transferOwnership(roomID: "2"), expectedState: .transferOwnershipScreen(detailState: .room(roomID: "1")))
        let deferredSheet = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try await deferredSheet.fulfill()
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        
        chatsTabFlowCoordinator.clearRoute(animated: false)
        
        #expect(splitCoordinator.sheetCoordinator == nil)
        #expect(detailCoordinator == nil)
    }
    
    @Test("Clearing the route with the room directory open closes it, and the room can be opened again")
    mutating func clearRouteFromRoomDirectory() async throws {
        clientProxy.roomDirectorySearchProxyReturnValue = RoomDirectorySearchProxyMock(.init(results: []))
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        let stateMachine = try #require(stateMachineFactory.chatsTabFlowStateMachine)
        stateMachine.processEvent(.showRoomDirectorySearchScreen)
        #expect(stateMachine.state == .roomDirectorySearchScreen(detailState: .room(roomID: "1")))
        #expect(splitCoordinator.fullScreenCoverCoordinator is RoomDirectorySearchScreenCoordinator)
        
        chatsTabFlowCoordinator.clearRoute(animated: false)
        
        #expect(stateMachine.state == .roomList(detailState: nil))
        #expect(splitCoordinator.fullScreenCoverCoordinator == nil)
        #expect(detailCoordinator == nil)
        
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
    }
    
    // MARK: - AGENT-PLATFORM (1.0.5): a kept sheet over a route
    
    @Test("A route to a chat opens it under the recovery key, which stays until its own Done")
    mutating func aRouteOpensAChatUnderTheRecoveryKey() async throws {
        let (hook, keyStack) = try await showRecoveryKey()
        
        try await processUnderKeptSheet(route: .room(roomID: "1", via: []), expectedState: .recoveryKeyScreen(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(splitCoordinator.sheetCoordinator === keyStack)
        
        try await processUnderKeptSheet(route: .event(eventID: "$1", roomID: "2", via: []), expectedState: .recoveryKeyScreen(detailState: .room(roomID: "2")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(splitCoordinator.sheetCoordinator === keyStack)
        
        try await process(route: .roomList, expectedState: .recoveryKeyScreen(detailState: nil))
        try await waitFor { detailCoordinator == nil }
        #expect(splitCoordinator.sheetCoordinator === keyStack)
        
        try await processUnderKeptSheet(route: .room(roomID: "1", via: []), expectedState: .recoveryKeyScreen(detailState: .room(roomID: "1")))
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "1")) }
        try #require(hook.screens.last).actionsSubject.send(.complete)
        try await deferred.fulfill()
        #expect(splitCoordinator.sheetCoordinator == nil)
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator, "the chat under it stays")
    }
    
    @Test("A route to a chat opens it under the identity reset, which stays")
    mutating func aRouteOpensAChatUnderTheIdentityReset() async throws {
        let stateMachine = try #require(stateMachineFactory.chatsTabFlowStateMachine)
        stateMachine.processEvent(.startEncryptionResetFlow)
        let resetStack = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>.modalRefusesToBeClosedByACall(resetStack))
        
        try await processUnderKeptSheet(route: .room(roomID: "1", via: []), expectedState: .encryptionResetFlow(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(splitCoordinator.sheetCoordinator === resetStack)
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "1")) }
        splitCoordinator.setSheetCoordinator(nil)
        try await deferred.fulfill()
    }
    
    @Test("A route that needs a sheet of its own waits for the recovery key, and shows once it closes")
    mutating func aProfileRouteWaitsForTheRecoveryKey() async throws {
        let (hook, keyStack) = try await showRecoveryKey()
        
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(500)) { $0 != .recoveryKeyScreen(detailState: nil) }
        chatsTabFlowCoordinator.handleAppRoute(.userProfile(userID: "alice"), animated: true)
        try await failure.fulfill()
        #expect(splitCoordinator.sheetCoordinator === keyStack)
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .userProfileScreen }
        try #require(hook.screens.last).actionsSubject.send(.complete)
        try await deferred.fulfill()
        try await waitFor { (splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator is UserProfileScreenCoordinator }
    }
    
    @Test("A newer route, or clearing the route, drops the one waiting for the recovery key, which stays")
    mutating func aWaitingRouteIsDropped() async throws {
        let (hook, keyStack) = try await showRecoveryKey()
        
        chatsTabFlowCoordinator.handleAppRoute(.userProfile(userID: "alice"), animated: true)
        try await processUnderKeptSheet(route: .room(roomID: "1", via: []), expectedState: .recoveryKeyScreen(detailState: .room(roomID: "1")))
        chatsTabFlowCoordinator.handleAppRoute(.catalogTemplate(templateID: "poll", roomID: nil), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        chatsTabFlowCoordinator.clearRoute(animated: false)
        try await waitFor { detailCoordinator == nil }
        #expect(splitCoordinator.sheetCoordinator === keyStack)
        #expect(stateMachineFactory.chatsTabFlowStateMachine?.state == .recoveryKeyScreen(detailState: nil))
        
        let closed = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: nil) }
        try #require(hook.screens.last).actionsSubject.send(.complete)
        try await closed.fulfill()
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(600)) { $0 != .roomList(detailState: nil) }
        try await failure.fulfill()
        #expect(splitCoordinator.sheetCoordinator == nil)
    }
    
    @Test("The recovery key's Done closes its own sheet only, not one that replaced it")
    mutating func theRecoveryKeyClosesOnlyItsOwnSheet() async throws {
        let (hook, _) = try await showRecoveryKey()
        let other = NavigationStackCoordinator()
        other.setRootCoordinator(BlankFormCoordinator())
        splitCoordinator.setSheetCoordinator(other)
        
        try #require(hook.screens.last).actionsSubject.send(.complete)
        #expect(splitCoordinator.sheetCoordinator === other)
    }
    
    @Test("The identity reset's end and Cancel close their own sheet only, not one that replaced it", arguments: [true, false])
    mutating func theResetClosesOnlyItsOwnSheet(completes: Bool) throws {
        try #require(stateMachineFactory.chatsTabFlowStateMachine).processEvent(.startEncryptionResetFlow)
        let chatsTab = try #require(chatsTabFlowCoordinator)
        let resetFlow = try #require(Mirror(reflecting: chatsTab).descendant("encryptionResetFlowCoordinator") as? EncryptionResetFlowCoordinator)
        let resetActions = try #require(Mirror(reflecting: resetFlow).descendant("actionsSubject") as? PassthroughSubject<EncryptionResetFlowCoordinatorAction, Never>)
        let resetStack = try #require(splitCoordinator.sheetCoordinator) // Alive, so only its identity tells them apart.
        let other = NavigationStackCoordinator()
        other.setRootCoordinator(BlankFormCoordinator())
        splitCoordinator.setSheetCoordinator(other)
        
        resetActions.send(completes ? .resetComplete : .cancel)
        #expect(splitCoordinator.sheetCoordinator === other)
        withExtendedLifetime(resetStack) { }
    }
    
    @Test("The feedback form stays over a route to a chat, and closes only its own sheet")
    mutating func theFeedbackFormIsKept() async throws {
        let stateMachine = try #require(stateMachineFactory.chatsTabFlowStateMachine)
        stateMachine.processEvent(.feedbackScreen)
        let formStack = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        let form = try #require(formStack.rootCoordinator as? BugReportScreenCoordinator)
        
        try await processUnderKeptSheet(route: .room(roomID: "1", via: []), expectedState: .feedbackScreen(detailState: .room(roomID: "1")))
        #expect(splitCoordinator.sheetCoordinator === formStack)
        
        let other = NavigationStackCoordinator()
        other.setRootCoordinator(BlankFormCoordinator())
        splitCoordinator.setSheetCoordinator(other)
        let viewModel = try #require(Mirror(reflecting: form).descendant("viewModel") as? BugReportScreenViewModelProtocol)
        viewModel.context.send(viewAction: .cancel)
        try await Task.sleep(for: .milliseconds(100))
        #expect(splitCoordinator.sheetCoordinator === other)
    }
    
    @Test("A space opens and closes under the recovery key")
    mutating func aSpaceOpensUnderTheRecoveryKey() async throws {
        let (_, keyStack) = try await showRecoveryKey()
        let stateMachine = try #require(stateMachineFactory.chatsTabFlowStateMachine)
        
        let spaceRoomListProxy = SpaceRoomListProxyMock(.init(spaceServiceRoom: SpaceServiceRoom.mock(isSpace: true)))
        stateMachine.processEvent(.startSpaceFlow, userInfo: .init(animated: false, spaceRoomListProxy: spaceRoomListProxy))
        #expect(stateMachine.state == .recoveryKeyScreen(detailState: .space))
        #expect(detailCoordinator != nil)
        
        stateMachine.processEvent(.deselectRoom)
        #expect(stateMachine.state == .recoveryKeyScreen(detailState: .space), "a room's late dismissal doesn't close the space")
        
        stateMachine.processEvent(.finishedSpaceFlow)
        #expect(stateMachine.state == .recoveryKeyScreen(detailState: nil))
        #expect(detailCoordinator == nil)
        #expect(splitCoordinator.sheetCoordinator === keyStack)
    }
    
    @Test("A child room opens under the recovery key, which stays")
    mutating func aChildRoomOpensUnderTheRecoveryKey() async throws {
        let (_, keyStack) = try await showRecoveryKey()
        try await processUnderKeptSheet(route: .room(roomID: "1", via: []), expectedState: .recoveryKeyScreen(detailState: .room(roomID: "1")))
        
        chatsTabFlowCoordinator.handleAppRoute(.childRoom(roomID: "2", via: []), animated: true)
        try await waitFor { detailNavigationStack?.stackCoordinators.last is RoomScreenCoordinator }
        #expect(detailNavigationStack?.stackCoordinators.last is RoomScreenCoordinator)
        #expect(splitCoordinator.sheetCoordinator === keyStack)
    }
    
    @Test("A share, a catalogue link and a change of owner wait for the recovery key")
    mutating func routesWithASheetOfTheirOwnWait() async throws {
        let (_, keyStack) = try await showRecoveryKey()
        let routes: [AppRoute] = [.share(.text(roomID: "2", text: "Text")),
                                  .catalogTemplate(templateID: "poll", roomID: nil),
                                  .catalogTemplate(templateID: "poll", roomID: "2"),
                                  .transferOwnership(roomID: "2")]
        for route in routes {
            let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { $0 != .recoveryKeyScreen(detailState: nil) }
            chatsTabFlowCoordinator.handleAppRoute(route, animated: true)
            try await failure.fulfill()
            #expect(splitCoordinator.sheetCoordinator === keyStack, "\(route)")
            #expect(detailCoordinator == nil, "\(route)")
        }
    }
    
    // MARK: - AGENT-PLATFORM (1.0.5): a sheet the open chat keeps over a route
    
    /// The routes a notification or a link brings: another chat, the same one, an event, a thread, a profile, the
    /// list, the chat's details and a member. The last one, another chat, is the one that runs.
    private static let routesUnderAChatsKeptSheet: [AppRoute] = [.room(roomID: "1", via: []),
                                                                 .event(eventID: "$1", roomID: "2", via: []),
                                                                 .thread(roomID: "1", threadRootEventID: "$root", focusEventID: nil),
                                                                 .userProfile(userID: "@alice:matrix.org"),
                                                                 .roomList,
                                                                 .roomDetails(roomID: "1"),
                                                                 .roomMemberDetails(userID: "@alice:matrix.org"),
                                                                 .room(roomID: "2", via: [])]
    
    @Test("Every route waits under a sheet the open chat keeps, which stays with its chat; the last runs once it closes",
          arguments: ChatKeptSheet.allCases)
    mutating func everyRouteWaitsUnderAChatsKeptSheet(kind: ChatKeptSheet) async throws {
        let (sheet, finish) = try await showChatKeptSheet(kind)
        // Weak: a flow kept alive here would end itself once replaced, as the app's own never does.
        weak var roomFlow = try currentRoomFlow()
        weak var chat = detailNavigationStack?.rootCoordinator
        
        for route in Self.routesUnderAChatsKeptSheet {
            let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(200)) { $0 != .roomList(detailState: .room(roomID: "1")) }
            chatsTabFlowCoordinator.handleAppRoute(route, animated: true)
            try await failure.fulfill()
            #expect(splitCoordinator.sheetCoordinator === sheet, "\(route) closed the \(kind)")
            #expect(try currentRoomFlow() === roomFlow, "\(route) replaced the chat under the \(kind)")
            #expect(detailNavigationStack?.rootCoordinator === chat, "\(route) moved the chat under the \(kind)")
        }
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
        try finish()
        try await deferred.fulfill()
        try await waitFor { detailNavigationStack?.rootCoordinator is RoomScreenCoordinator && detailNavigationStack?.rootCoordinator !== chat }
        #expect(splitCoordinator.sheetCoordinator == nil)
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { $0 != .roomList(detailState: .room(roomID: "2")) }
        try await failure.fulfill()
    }
    
    @Test("A newer route replaces the one waiting for the chat's kept sheet; only the newest runs")
    mutating func aNewerRouteReplacesTheOneWaitingForTheChatsSheet() async throws {
        let (_, finish) = try await showChatKeptSheet(.reportMessage)
        chatsTabFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        chatsTabFlowCoordinator.handleAppRoute(.room(roomID: "3", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "3")) }
        try finish()
        try await deferred.fulfill()
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(600)) { $0 != .roomList(detailState: .room(roomID: "3")) }
        try await failure.fulfill()
    }
    
    @Test("Clearing the route leaves the chat open under its kept sheet, and drops a route waiting for it")
    mutating func clearingTheRouteKeepsTheChatUnderItsKeptSheet() async throws {
        let (sheet, finish) = try await showChatKeptSheet(.identityReset)
        weak var roomFlow = try currentRoomFlow()
        chatsTabFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        chatsTabFlowCoordinator.clearRoute(animated: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(splitCoordinator.sheetCoordinator === sheet)
        #expect(try currentRoomFlow() === roomFlow)
        #expect(stateMachineFactory.chatsTabFlowStateMachine?.state == .roomList(detailState: .room(roomID: "1")))
        
        try finish()
        try await waitFor { splitCoordinator.sheetCoordinator == nil }
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(600)) { $0 != .roomList(detailState: .room(roomID: "1")) }
        try await failure.fulfill()
    }
    
    @Test("A sheet of the chat's that isn't kept (the identity chooser alone) still closes on a route, which runs at once")
    mutating func aChatsSheetThatIsntKeptClosesOnARoute() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        let review = try await showIdentityReview()
        #expect(!NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>.modalRefusesToBeClosedByACall(review))
        
        try await process(route: .room(roomID: "2", via: []), expectedState: .roomList(detailState: .room(roomID: "2")))
        try await waitFor { splitCoordinator.sheetCoordinator == nil }
    }
    
    /// One rule (the operator, 2026-12-21): a route waits only behind what a call keeps. The chats' own reports aren't.
    @Test("A route closes the chats' own reports, a room's and an invite's sender, as a call does", arguments: [true, false])
    mutating func aRouteClosesTheChatsOwnReports(reportsARoom: Bool) async throws {
        let stateMachine = try #require(stateMachineFactory.chatsTabFlowStateMachine)
        let shown = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        stateMachine.processEvent(reportsARoom ? .presentReportRoomScreen(roomID: "1") : .presentDeclineAndBlockScreen(userID: "@bob:matrix.org", roomID: "1"))
        try await shown.fulfill()
        let sheet = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(!NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>.modalRefusesToBeClosedByACall(sheet))
        
        try await process(route: .room(roomID: "2", via: []), expectedState: .roomList(detailState: .room(roomID: "2")))
        try await waitFor { splitCoordinator.sheetCoordinator == nil }
    }
    
    @Test("A route doesn't wait behind the open chat's Report the room: the form closes and the route runs")
    mutating func aRouteClosesTheChatsReportOfTheRoom() async throws {
        try await process(route: .roomDetails(roomID: "1"), expectedState: .roomList(detailState: .room(roomID: "1")))
        let shown = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try currentRoomFlow().stateMachine.tryEvent(.presentReportRoomScreen)
        try await shown.fulfill()
        let sheet = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(sheet.rootCoordinator is ReportRoomScreenCoordinator)
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
        chatsTabFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await deferred.fulfill()
        try await waitFor { splitCoordinator.sheetCoordinator == nil }
    }
    
    @Test("A route doesn't wait behind the open invite's Decline and block: the form closes and the route runs")
    mutating func aRouteClosesTheChatsDeclineAndBlock() async throws {
        clientProxy.roomForIdentifierClosure = { roomID in
            roomID == "1" ? .invited(InvitedRoomProxyMock(.init(id: "1"))) : .joined(JoinedRoomProxyMock(.init(id: roomID)))
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { roomID, _ in .success(RoomPreviewProxyMock.invited(roomID: roomID)) }
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        let shown = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try currentRoomFlow().stateMachine.tryEvent(.presentDeclineAndBlockScreen(userID: "@bob:matrix.org"))
        try await shown.fulfill()
        let sheet = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(sheet.rootCoordinator is DeclineAndBlockScreenCoordinator)
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
        chatsTabFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await deferred.fulfill()
        try await waitFor { splitCoordinator.sheetCoordinator == nil }
    }
    
    @Test("A chat that ends under its kept sheet takes the sheet with it, and the route that waited runs")
    mutating func aChatEndingUnderItsKeptSheetLetsTheWaitingRouteRun() async throws {
        _ = try await showChatKeptSheet(.reportMessage)
        chatsTabFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
        try currentRoomFlow().stateMachine.tryEvent(.dismissFlow) // As the room's membership turning `.left` or `.banned` does.
        try await deferred.fulfill()
        try await waitFor { detailNavigationStack?.rootCoordinator is RoomScreenCoordinator }
        #expect(splitCoordinator.sheetCoordinator == nil, "the ended chat's sheet stayed")
    }
    
    @Test("A room opened inside the chat that ends under its kept sheet takes the sheet with it; the route that waited runs")
    mutating func aChildChatEndingUnderItsKeptSheetLetsTheWaitingRouteRun() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        let parent = try currentRoomFlow()
        parent.handleAppRoute(.childRoom(roomID: "2", via: []), animated: false)
        try await waitFor { Mirror(reflecting: parent).descendant("childRoomFlowCoordinator", "some") != nil }
        let child = try #require(Mirror(reflecting: parent).descendant("childRoomFlowCoordinator", "some") as? RoomFlowCoordinator)
        try await waitFor { detailNavigationStack?.stackCoordinators.last is RoomScreenCoordinator }
        let shown = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        child.stateMachine.tryEvent(.presentReportContent(itemID: .randomEvent, senderID: "@bob:matrix.org"))
        try await shown.fulfill()
        chatsTabFlowCoordinator.handleAppRoute(.room(roomID: "3", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(stateMachineFactory.chatsTabFlowStateMachine?.state == .roomList(detailState: .room(roomID: "1")), "the route didn't wait")
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "3")) }
        child.stateMachine.tryEvent(.dismissFlow) // As the room's membership turning `.left` or `.banned` does.
        try await deferred.fulfill()
        #expect(splitCoordinator.sheetCoordinator == nil, "the ended chat's sheet stayed")
    }
    
    @Test("The chats' own Decline and block, cancelled, leaves the invite's preview open beside the list")
    mutating func theChatsOwnDeclineCancelledLeavesThePreview() async throws {
        let screen = try await showChatsOwnReport(reportsARoom: false, beside: "2")
        let preview = detailCoordinator
        
        try #require(Mirror(reflecting: screen).descendant("actionsSubject") as? PassthroughSubject<DeclineAndBlockScreenCoordinatorAction, Never>)
            .send(.dismiss(hasDeclined: false))
        try await waitFor { splitCoordinator.sheetCoordinator == nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(stateMachineFactory.chatsTabFlowStateMachine?.state == .roomList(detailState: .room(roomID: "2")))
        #expect(detailCoordinator === preview, "the preview closed")
    }
    
    @Test("The review back on its chooser is no longer kept: the route that waited runs and closes it")
    mutating func aRouteRunsOnceTheReviewIsBackOnItsChooser() async throws {
        let (sheet, _) = try await showChatKeptSheet(.recoveryKey)
        chatsTabFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(stateMachineFactory.chatsTabFlowStateMachine?.state == .roomList(detailState: .room(roomID: "1")))
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
        sheet.pop() // Back from the recovery key.
        try await deferred.fulfill()
        try await waitFor { splitCoordinator.sheetCoordinator == nil }
    }
    
    @Test("A kept sheet replaced by another kept one while a route waits: the route waits for the new one")
    mutating func aRouteWaitsForAKeptSheetThatReplacedTheOneItWaitedFor() async throws {
        _ = try await showChatKeptSheet(.reportMessage)
        chatsTabFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        let otherKept = NavigationStackCoordinator()
        otherKept.setRootCoordinator(RecoveryKeyScreenStub())
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(600)) { $0 != .roomList(detailState: .room(roomID: "1")) }
        splitCoordinator.setSheetCoordinator(otherKept)
        try await failure.fulfill()
        #expect(splitCoordinator.sheetCoordinator === otherKept)
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
        splitCoordinator.setSheetCoordinator(nil)
        try await deferred.fulfill()
    }
    
    /// The check for the chat beside the list ran while the form's own state was still up, so it never matched.
    @Test("The chats' own report, confirmed, closes the chat beside the list for the room it left or declined",
          arguments: [true, false])
    mutating func theChatsOwnReportClosesTheChatItEnded(reportsARoom: Bool) async throws {
        let screen = try await showChatsOwnReport(reportsARoom: reportsARoom, beside: "2")
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: nil) }
        if reportsARoom {
            try #require(Mirror(reflecting: screen).descendant("actionsSubject") as? PassthroughSubject<ReportRoomScreenCoordinatorAction, Never>)
                .send(.dismiss(shouldLeaveRoom: true))
        } else {
            try #require(Mirror(reflecting: screen).descendant("actionsSubject") as? PassthroughSubject<DeclineAndBlockScreenCoordinatorAction, Never>)
                .send(.dismiss(hasDeclined: true))
        }
        try await deferred.fulfill()
        try await waitFor { detailCoordinator == nil && splitCoordinator.sheetCoordinator == nil }
    }
    
    @Test("The chats' own reports close only their own sheet, not one that replaced it", arguments: [true, false])
    mutating func theChatsOwnReportsCloseOnlyThemselves(reportsARoom: Bool) async throws {
        let stateMachine = try #require(stateMachineFactory.chatsTabFlowStateMachine)
        let shown = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        stateMachine.processEvent(reportsARoom ? .presentReportRoomScreen(roomID: "1") : .presentDeclineAndBlockScreen(userID: "@bob:matrix.org", roomID: "1"))
        try await shown.fulfill()
        let sheet = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        let screen = sheet.rootCoordinator
        let other = NavigationStackCoordinator()
        other.setRootCoordinator(BlankFormCoordinator())
        splitCoordinator.setSheetCoordinator(other)
        
        try Self.dismissReport(screen)
        #expect(splitCoordinator.sheetCoordinator === other)
    }
    
    // MARK: - Private
    
    /// AGENT-PLATFORM (1.0.5): chat `roomID` open beside the list (the split on iPad), and the chats' own report for that
    /// room over it, from the list's menu. Returns the report's screen.
    private func showChatsOwnReport(reportsARoom: Bool, beside roomID: String) async throws -> any CoordinatorProtocol {
        try await process(route: .room(roomID: roomID, via: []), expectedState: .roomList(detailState: .room(roomID: roomID)))
        let stateMachine = try #require(stateMachineFactory.chatsTabFlowStateMachine)
        let shown = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        stateMachine.processEvent(reportsARoom ? .presentReportRoomScreen(roomID: roomID) : .presentDeclineAndBlockScreen(userID: "@bob:matrix.org", roomID: roomID))
        try await shown.fulfill()
        let sheet = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        return try #require(sheet.rootCoordinator)
    }
    
    /// AGENT-PLATFORM (1.0.5): the recovery key screen from the chats' banner, its Done in the test's hands.
    private func showRecoveryKey() async throws -> (RecoveryKeyScreenStubHook, NavigationStackCoordinator) {
        let hook = RecoveryKeyScreenStubHook()
        userSession.userHooks = UserHooks(recoveryKeyScreenHook: hook)
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .recoveryKeyScreen(detailState: nil) }
        try #require(stateMachineFactory.chatsTabFlowStateMachine).processEvent(.showRecoveryKeyScreen)
        try await deferred.fulfill()
        let keyStack = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(keyStack.rootCoordinator is RecoveryKeyScreenStub)
        return (hook, keyStack)
    }
    
    /// AGENT-PLATFORM (1.0.5): chat "1" open, and a sheet it keeps over a route;
    /// `finish` is the sheet's own way out (Done, Cancel, the reset's end).
    private mutating func showChatKeptSheet(_ kind: ChatKeptSheet) async throws -> (NavigationStackCoordinator, () throws -> Void) {
        try await process(route: .room(roomID: "1", via: []), expectedState: .roomList(detailState: .room(roomID: "1")))
        let roomFlow = try currentRoomFlow()
        let sheet: NavigationStackCoordinator
        let finish: () throws -> Void
        
        switch kind {
        case .reportMessage:
            let shown = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
            roomFlow.stateMachine.tryEvent(.presentReportContent(itemID: .randomEvent, senderID: "@bob:matrix.org"))
            try await shown.fulfill()
            sheet = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
            let screen = sheet.rootCoordinator
            finish = { try Self.dismissReport(screen) }
        case .recoveryKey:
            let hook = RecoveryKeyScreenStubHook()
            userSession.userHooks = UserHooks(recoveryKeyScreenHook: hook)
            sheet = try await showIdentityReview()
            let chooser = try #require(sheet.rootCoordinator as? IdentityConfirmationScreenCoordinator)
            chooser.contextForTesting.send(viewAction: .recoveryKey)
            try await waitFor { sheet.stackCoordinators.last is RecoveryKeyScreenStub }
            finish = { try #require(hook.screens.last).actionsSubject.send(.complete) }
        case .identityReset:
            clientProxy.resetIdentityReturnValue = .success(nil) // no interactive authentication: the reset just finishes
            sheet = try await showIdentityReview()
            let chooser = try #require(sheet.rootCoordinator as? IdentityConfirmationScreenCoordinator)
            chooser.resetForTesting()
            try await waitFor { sheet.sheetCoordinator != nil }
            #expect((sheet.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator is EncryptionResetScreenCoordinator)
            let resetFlow = try #require(Mirror(reflecting: roomFlow).descendant("spiralIdentityReview", "some", "resetFlow") as? EncryptionResetFlowCoordinator)
            let resetActions = try #require(Mirror(reflecting: resetFlow).descendant("actionsSubject") as? PassthroughSubject<EncryptionResetFlowCoordinatorAction, Never>)
            finish = { resetActions.send(.resetComplete) }
        }
        
        #expect(NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>.modalRefusesToBeClosedByACall(sheet), "the \(kind) isn't kept")
        return (sheet, finish)
    }
    
    /// AGENT-PLATFORM (1.0.5): the open chat's identity review, from its banner for a post's paused move, on the chooser.
    private mutating func showIdentityReview() async throws -> NavigationStackCoordinator {
        let security = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .unverified, recoveryState: .enabled))
        securityState = security
        userSession.sessionSecurityStatePublisher = security.asCurrentValuePublisher()
        let room = try #require(detailNavigationStack?.rootCoordinator as? RoomScreenCoordinator)
        room.showSpiralMovesPaused(.sessionNotVerified)
        let shown = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        room.reviewSpiralMovesPausedForTesting()
        try await shown.fulfill()
        let review = try #require(splitCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(review.rootCoordinator is IdentityConfirmationScreenCoordinator)
        return review
    }
    
    private func currentRoomFlow() throws -> RoomFlowCoordinator {
        let chatsTab = try #require(chatsTabFlowCoordinator)
        return try #require(Mirror(reflecting: chatsTab).descendant("roomFlowCoordinator") as? RoomFlowCoordinator)
    }
    
    /// AGENT-PLATFORM (1.0.5): the report's own Cancel, whichever report `screen` is. Taken before its sheet goes: a
    /// sheet's stack lets its screens go once it is replaced.
    private static func dismissReport(_ screen: (any CoordinatorProtocol)?) throws {
        switch screen {
        case let screen as ReportContentScreenCoordinator:
            try #require(Mirror(reflecting: screen).descendant("viewModel") as? ReportContentScreenViewModelProtocol).context.send(viewAction: .cancel)
        case let screen as ReportRoomScreenCoordinator:
            try #require(Mirror(reflecting: screen).descendant("viewModel") as? ReportRoomScreenViewModelProtocol).context.send(viewAction: .dismiss)
        case let screen as DeclineAndBlockScreenCoordinator:
            try #require(Mirror(reflecting: screen).descendant("viewModel") as? DeclineAndBlockScreenViewModelProtocol).context.send(viewAction: .dismiss)
        default:
            Issue.record("Not a report: \(String(describing: screen))")
        }
    }
    
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
    
    /// AGENT-PLATFORM (1.0.5): as `process`, for a chat opening under a kept sheet.
    private func processUnderKeptSheet(route: AppRoute, expectedState: ChatsTabFlowCoordinatorStateMachine.State) async throws {
        let previousDetailRootCoordinator = splitCoordinator.detailRootCoordinator
        let previousDetailRootCoordinatorID = previousDetailRootCoordinator.map { ObjectIdentifier($0) }
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == expectedState }
        chatsTabFlowCoordinator.handleAppRoute(route, animated: true)
        try await deferred.fulfill()
        let deferredDetail = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil && $0 != previousDetailRootCoordinatorID }
        try await deferredDetail.fulfill()
        withExtendedLifetime(previousDetailRootCoordinator) { }
    }
    
    private func process(route: AppRoute, expectedState: ChatsTabFlowCoordinatorStateMachine.State) async throws {
        // Keep the previous root coordinator alive while waiting, otherwise a newly presented
        // coordinator could be allocated at the same address and be mistaken for it below.
        let previousDetailRootCoordinator = splitCoordinator.detailRootCoordinator
        let previousDetailRootCoordinatorID = previousDetailRootCoordinator.map { ObjectIdentifier($0) }
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == expectedState }
        chatsTabFlowCoordinator.handleAppRoute(route, animated: true)
        try await deferred.fulfill()
        
        // The state machine's state changes before the coordinators have updated the stack,
        // so also wait for the navigation side effect implied by the expected state.
        switch expectedState {
        case .roomList(detailState: .some(.room)):
            let deferredDetail = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil && $0 != previousDetailRootCoordinatorID }
            try await deferredDetail.fulfill()
        case .roomList(detailState: nil):
            let deferredDetail = deferFulfillment(splitCoordinator.observe(\.detailCoordinatorID)) { $0 == nil }
            try await deferredDetail.fulfill()
        case .userProfileScreen:
            let deferredDetail = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 == nil }
            try await deferredDetail.fulfill()
            
            let deferredSheet = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
            try await deferredSheet.fulfill()
        default:
            break
        }
        
        withExtendedLifetime(previousDetailRootCoordinator) { }
    }
}

/// AGENT-PLATFORM (1.0.5): the recovery key screen, marked as the real one is, with its Done in the test's hands.
private final class RecoveryKeyScreenStub: SecureBackupRecoveryKeyCoordinatorProtocol, HoldsItsModalAboveACall {
    let actionsSubject = PassthroughSubject<SecureBackupRecoveryKeyScreenCoordinatorAction, Never>()
    var actions: AnyPublisher<SecureBackupRecoveryKeyScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
}

private final class RecoveryKeyScreenStubHook: RecoveryKeyScreenHookProtocol, @unchecked Sendable {
    @MainActor private(set) var screens: [RecoveryKeyScreenStub] = []
    
    @MainActor func makeCoordinator(parameters: SecureBackupRecoveryKeyScreenCoordinatorParameters, isCheckingKey: Bool) -> any SecureBackupRecoveryKeyCoordinatorProtocol {
        let screen = RecoveryKeyScreenStub()
        screens.append(screen)
        return screen
    }
}

/// AGENT-PLATFORM (1.0.5): the sheets an open chat keeps over a route.
enum ChatKeptSheet: CaseIterable, CustomTestStringConvertible {
    /// The identity review from a post's paused move, on the recovery key.
    case recoveryKey
    /// The same review, on the identity reset.
    case identityReset
    /// Report a message.
    case reportMessage
    
    var testDescription: String {
        switch self {
        case .recoveryKey: "recovery key"
        case .identityReset: "identity reset"
        case .reportMessage: "message report"
        }
    }
}
