//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks

// AGENT-PLATFORM (Brief 0067): `CallKitServiceMock` replaces the retired `ElementCallServiceMock`.
@testable import Spiral
import Testing

@MainActor
// AGENT-PLATFORM (1.0.4, post budget): the refused raw send tests took it past the limit.
// swiftlint:disable:next type_body_length
final class RoomFlowCoordinatorTests {
    var clientProxy: ClientProxyMock!
    var userSession: UserSessionMock! // AGENT-PLATFORM (1.0.4, SDK spiral.28): its security state, set by a test
    var timelineControllerFactory: TimelineControllerFactoryMock!
    var roomFlowCoordinator: RoomFlowCoordinator!
    var navigationStackCoordinator: NavigationStackCoordinator!
    var agentPlatformService: AgentPlatformServiceMock? // AGENT-PLATFORM (1.0.3, B15)
    var userIndicatorController: UserIndicatorControllerMock! // AGENT-PLATFORM (1.0.4, SDK spiral.29)
    var cancellables = Set<AnyCancellable>()
    
    private let userSettings: UserSettings
    
    init() throws {
        // AGENT-PLATFORM (decision 111): the catalogue a link opens is on disk.
        userSettings = try AppSettings.volatile(catalogURL: AppSettings.catalogueFixture(index: SpiralAppCatalogTests.index)).userSettings(for: "@me:matrix.org")
    }
    
    @Test
    func roomPresentation() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        
        try await clearRoute(expectedActions: [.finished])
        try await waitForStackToClear()
    }
    
    @Test
    func roomDetailsPresentation() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .roomDetails(roomID: "1"))
        #expect(navigationStackCoordinator.rootCoordinator is RoomDetailsScreenCoordinator)
        
        try await clearRoute(expectedActions: [.finished])
        try await waitForStackToClear()
    }
    
    @Test
    func noOp() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .roomDetails(roomID: "1"))
        #expect(navigationStackCoordinator.rootCoordinator is RoomDetailsScreenCoordinator)
        let detailsCoordinator = navigationStackCoordinator.rootCoordinator
        
        try await processNotExpectingNavigation(route: .roomDetails(roomID: "1"))
        
        #expect(navigationStackCoordinator.rootCoordinator is RoomDetailsScreenCoordinator)
        #expect(navigationStackCoordinator.rootCoordinator === detailsCoordinator)
    }
    
    @Test
    func pushDetails() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        try await process(route: .roomDetails(roomID: "1"), expectedStackCount: 1)
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomDetailsScreenCoordinator)
    }
    
    @Test
    func childRoomFlow() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        try await process(route: .childRoom(roomID: "2", via: []), expectedStackCount: 1)
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomScreenCoordinator)
        
        try await process(route: .childRoom(roomID: "3", via: []), expectedStackCount: 2)
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomScreenCoordinator)
        
        try await clearRoute(expectedActions: [.finished])
        try await waitForStackToClear()
    }
    
    /// Tests the child flow teardown in isolation of it's parent.
    @Test
    func childFlowTearDown() async throws {
        setupRoomFlowCoordinator(asChildFlow: true)
        navigationStackCoordinator.setRootCoordinator(BlankFormCoordinator())
        
        try await process(route: .room(roomID: "1", via: []), expectedStackCount: 1)
        try await process(route: .roomDetails(roomID: "1"), expectedStackCount: 2)
        #expect(navigationStackCoordinator.rootCoordinator is BlankFormCoordinator, "A child room flow should push onto the stack, leaving the root alone.")
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomDetailsScreenCoordinator)
        
        try await clearRoute(expectedActions: [.finished])
        #expect(navigationStackCoordinator.rootCoordinator is BlankFormCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.count == 2, "A child room flow should leave its parent to clean up the stack.")
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomScreenCoordinator, "A child room flow should leave its parent to clean up the stack.")
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomDetailsScreenCoordinator, "A child room flow should leave its parent to clean up the stack.")
    }
    
    @Test
    func childRoomMemberDetails() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        try await process(route: .childRoom(roomID: "2", via: []), expectedStackCount: 1)
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomScreenCoordinator)
        
        try await process(route: .roomMemberDetails(userID: RoomMemberProxyMock.mockMe.userID), expectedStackCount: 2)
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomMemberDetailsScreenCoordinator)
    }
    
    @Test
    func childRoomIgnoresDirectDuplicate() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        try await processNotExpectingNavigation(route: .childRoom(roomID: "1", via: []))
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty,
                "A room flow shouldn't present a direct child for the same room.")
        
        try await process(route: .childRoom(roomID: "2", via: []), expectedStackCount: 1)
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomScreenCoordinator)
        
        try await process(route: .childRoom(roomID: "1", via: []), expectedStackCount: 2)
        #expect(navigationStackCoordinator.stackCoordinators.count == 2,
                "Presenting the same room multiple times should be allowed when it's not a direct child of itself.")
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomScreenCoordinator)
    }
    
    @Test
    func roomMembershipInvite() async throws {
        setupRoomFlowCoordinator(roomType: .invited(roomID: "InvitedRoomID"))
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "InvitedRoomID", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is JoinRoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        try await clearRoute(expectedActions: [.finished])
        try await waitForStackToClear()
        
        setupRoomFlowCoordinator(roomType: .invited(roomID: "InvitedRoomID"))
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "InvitedRoomID", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is JoinRoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        // "Join" the room
        clientProxy.roomForIdentifierClosure = { _ in
            .joined(JoinedRoomProxyMock(.init()))
        }
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "InvitedRoomID", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
    }
    
    @Test
    func childRoomMembershipInvite() async throws {
        setupRoomFlowCoordinator(asChildFlow: true, roomType: .invited(roomID: "InvitedRoomID"))
        navigationStackCoordinator.setRootCoordinator(BlankFormCoordinator())
        
        try await processExpectingNewTopCoordinator(route: .room(roomID: "InvitedRoomID", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is BlankFormCoordinator, "A child room flow should push onto the stack, leaving the root alone.")
        #expect(navigationStackCoordinator.stackCoordinators.count == 1)
        #expect(navigationStackCoordinator.stackCoordinators.last is JoinRoomScreenCoordinator)
        
        try await clearRoute(expectedActions: [.finished])
        let deferredDismissal = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count),
                                                 message: "A child room flow should remove the join room screen on dismissal") { $0 == 0 }
        try await deferredDismissal.fulfill()
        
        setupRoomFlowCoordinator(asChildFlow: true, roomType: .invited(roomID: "InvitedRoomID"))
        navigationStackCoordinator.setRootCoordinator(BlankFormCoordinator())
        
        try await processExpectingNewTopCoordinator(route: .room(roomID: "InvitedRoomID", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is BlankFormCoordinator, "A child room flow should push onto the stack, leaving the root alone.")
        #expect(navigationStackCoordinator.stackCoordinators.count == 1)
        #expect(navigationStackCoordinator.stackCoordinators.last is JoinRoomScreenCoordinator)
        
        // "Join" the room
        clientProxy.roomForIdentifierClosure = { _ in
            .joined(JoinedRoomProxyMock(.init()))
        }
        
        try await processExpectingNewTopCoordinator(route: .room(roomID: "InvitedRoomID", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is BlankFormCoordinator, "A child room flow should push onto the stack, leaving the root alone.")
        #expect(navigationStackCoordinator.stackCoordinators.count == 1)
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomScreenCoordinator)
    }
    
    @Test
    func eventRoute() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .event(eventID: "1", roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        try await processNotExpectingNavigation(route: .childEvent(eventID: "2", roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        try await process(route: .childEvent(eventID: "3", roomID: "2", via: []), expectedStackCount: 1)
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.first is RoomScreenCoordinator)
    }
    
    @Test
    func threadedEventRoutes() async throws {
        userSettings.app.threadsEnabled = true
        setupRoomFlowCoordinator()
        
        // Navigate directly to the threaded event
        var configuration = JoinedRoomProxyMockConfiguration(id: "1")
        var roomProxy = JoinedRoomProxyMock(configuration)
        
        var roomInfoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(configuration))
        roomProxy.infoPublisher = roomInfoSubject.asCurrentValuePublisher()
        
        var mockedEvent = TimelineEventSDKMock()
        mockedEvent.threadRootEventIdReturnValue = "1"
        roomProxy.loadOrFetchEventDetailsForReturnValue = .success(mockedEvent)
        
        clientProxy.roomForIdentifierClosure = { _ in
            .joined(roomProxy)
        }
        
        try await process(route: .event(eventID: "2", roomID: "1", via: []), expectedStackCount: 1)
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        try #require(navigationStackCoordinator.stackCoordinators.count == 1) // #require these counts so accessing by index is safe.
        #expect(navigationStackCoordinator.stackCoordinators[0] is ThreadTimelineScreenCoordinator)
        
        // From the thread screen, navigate to another threaded event in the same room, and in the same thread.
        let threadCoordinator = navigationStackCoordinator.stackCoordinators[0] as? ThreadTimelineScreenCoordinator
        try await processNotExpectingNavigation(route: .childEvent(eventID: "3", roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        try #require(navigationStackCoordinator.stackCoordinators.count == 1)
        #expect(navigationStackCoordinator.stackCoordinators[0] is ThreadTimelineScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators[0] === threadCoordinator)
        // Would be nice to test if the focusEvent function has been called but there is no way to mock that.
        
        // From the thread screen, navigate to another threaded event in the same room, but in a different thread.
        mockedEvent = TimelineEventSDKMock()
        mockedEvent.threadRootEventIdReturnValue = "4"
        roomProxy.loadOrFetchEventDetailsForReturnValue = .success(mockedEvent)
        try await process(route: .childEvent(eventID: "5", roomID: "1", via: []), expectedStackCount: 2)
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        try #require(navigationStackCoordinator.stackCoordinators.count == 2)
        #expect(navigationStackCoordinator.stackCoordinators[0] is ThreadTimelineScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators[1] is ThreadTimelineScreenCoordinator)
        
        // From the thread screen, navigate to another threaded event in a different room.
        configuration = JoinedRoomProxyMockConfiguration(id: "2")
        roomProxy = JoinedRoomProxyMock(configuration)
        
        roomInfoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(configuration))
        roomProxy.infoPublisher = roomInfoSubject.asCurrentValuePublisher()
        
        mockedEvent = TimelineEventSDKMock()
        mockedEvent.threadRootEventIdReturnValue = "1"
        roomProxy.loadOrFetchEventDetailsForReturnValue = .success(mockedEvent)
        
        clientProxy.roomForIdentifierClosure = { _ in
            .joined(roomProxy)
        }
        
        try await process(route: .childEvent(eventID: "2", roomID: "2", via: []), expectedStackCount: 4)
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        try #require(navigationStackCoordinator.stackCoordinators.count == 4)
        #expect(navigationStackCoordinator.stackCoordinators[0] is ThreadTimelineScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators[1] is ThreadTimelineScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators[2] is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators[3] is ThreadTimelineScreenCoordinator)
        
        // From the thread screen, navigate to an event of the same room that is not threaded
        mockedEvent = TimelineEventSDKMock()
        mockedEvent.threadRootEventIdReturnValue = nil
        roomProxy.loadOrFetchEventDetailsForReturnValue = .success(mockedEvent)
        
        try await process(route: .childEvent(eventID: "3", roomID: "2", via: []), expectedStackCount: 5)
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        try #require(navigationStackCoordinator.stackCoordinators.count == 5)
        #expect(navigationStackCoordinator.stackCoordinators[0] is ThreadTimelineScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators[1] is ThreadTimelineScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators[2] is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators[3] is ThreadTimelineScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators[4] is RoomScreenCoordinator)
    }
    
    @Test
    func shareMediaRoute() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        let sharePayload: ShareExtensionPayload = .mediaFiles(roomID: "1", mediaFiles: [.init(url: .picturesDirectory, suggestedName: nil)])
        try await processExpectingSheet(route: .share(sharePayload))
        
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        #expect(navigationStackCoordinator.sheetCoordinator is MediaUploadPreviewScreenCoordinator)
        
        try await process(route: .childRoom(roomID: "2", via: []), expectedStackCount: 1)
        let deferredSheetDismissal = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 == nil }
        try await deferredSheetDismissal.fulfill()
        
        try await processExpectingSheet(route: .share(sharePayload))
        
        let deferredPop = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 0 }
        try await deferredPop.fulfill()
        #expect(navigationStackCoordinator.sheetCoordinator is MediaUploadPreviewScreenCoordinator)
    }
    
    @Test
    func shareTextRoute() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        let sharePayload: ShareExtensionPayload = .text(roomID: "1", text: "Important text")
        try await processNotExpectingNavigation(route: .share(sharePayload))
        
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        
        #expect(navigationStackCoordinator.sheetCoordinator == nil, "The media upload sheet shouldn't be shown when sharing text.")
        
        try await process(route: .childRoom(roomID: "2", via: []), expectedStackCount: 1)
        #expect(navigationStackCoordinator.sheetCoordinator == nil)
        
        try await process(route: .share(sharePayload), expectedStackCount: 0)
        #expect(navigationStackCoordinator.sheetCoordinator == nil, "The media upload sheet shouldn't be shown when sharing text.")
    }
    
    @Test
    func leavingRoom() async throws {
        setupRoomFlowCoordinator()
        
        var configuration = JoinedRoomProxyMockConfiguration()
        let roomProxy = JoinedRoomProxyMock(configuration)
        
        let roomInfoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(configuration))
        roomProxy.infoPublisher = roomInfoSubject.asCurrentValuePublisher()
        
        clientProxy.roomForIdentifierClosure = { _ in
            .joined(roomProxy)
        }
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        
        let fulfillment = deferFulfillment(roomFlowCoordinator.actions) { action in
            action == .finished
        }
        
        configuration.membership = .left
        roomInfoSubject.send(RoomInfoProxyMock(configuration))
        
        try await fulfillment.fulfill()
    }
    
    // MARK: - AGENT-PLATFORM: catalogue links (decision 111)
    
    /// The chat picked for a catalogue link opens, then the catalogue on the
    /// link's template — for anyone (decision 129): the agents decide only
    /// whether the assistant's paths show, and what a template that needs
    /// one says otherwise. A failed read is not "no agents", and an agent
    /// still being provisioned is not "create one".
    @Test(arguments: [(AgentsRead.agents(count: 1), InteractivePostCatalogAssistant.available),
                      (AgentsRead.agents(count: 2), .available), // no "who builds it" before the template
                      (AgentsRead.agents(count: 0, status: .inProgress), .settingUp), // a fresh account
                      (AgentsRead.agents(count: 0, status: .idle), .none), // declined AI: no agent made
                      (AgentsRead.agents(count: 0, status: .ready), .none),
                      (AgentsRead.failure, .unknown), // a network failure
                      (AgentsRead.noPlatform, .unknown)])
    func aCatalogueLinkOpensTheCatalogueForAnyone(agents: AgentsRead, assistant: InteractivePostCatalogAssistant) async throws {
        setupRoomFlowCoordinator(agentsRead: agents)
        
        let deferredSheet = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try await processExpectingNewRootCoordinator(route: .catalogTemplate(templateID: "poll", roomID: "1"))
        try await deferredSheet.fulfill()
        
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        let catalogue = try #require((navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator as? InteractivePostCatalogScreenCoordinator)
        #expect(catalogue.assistant == assistant)
    }
    
    /// «Create an agent» on a post the agent fills in: the catalogue closes and the Agents tab opens, where the
    /// person's assistant is set up by the server — nothing in the app makes one to come back from (question 412).
    @Test
    func createAgentClosesTheCatalogueForTheAgentsTab() async throws {
        setupRoomFlowCoordinator(agentsRead: .agents(count: 0, status: .idle))
        let deferredSheet = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try await processExpectingNewRootCoordinator(route: .catalogTemplate(templateID: "poll", roomID: "1"))
        try await deferredSheet.fulfill()
        let catalogue = try #require((navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator as? InteractivePostCatalogScreenCoordinator)
        #expect(catalogue.assistant == .none)
        
        let deferredAction = deferFulfillment(roomFlowCoordinator.actions) { $0 == .presentAgentsTab }
        let deferredClosed = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 == nil }
        catalogue.viewModel.context.send(viewAction: .showAgents)
        try await deferredAction.fulfill()
        try await deferredClosed.fulfill()
    }
    
    /// Retry after a failed read of the agents reads them again with the catalogue open: closed for the read, the
    /// room showed bare for up to a minute and a call answered meanwhile got the catalogue on top (1.0.3, B15).
    @Test
    func retryReadsTheAgentsAgainWithTheCatalogueOpen() async throws {
        setupRoomFlowCoordinator(agentsRead: .failure)
        let deferredSheet = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try await processExpectingNewRootCoordinator(route: .catalogTemplate(templateID: "poll", roomID: "1"))
        try await deferredSheet.fulfill()
        let sheet = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        let catalogue = try #require(sheet.rootCoordinator as? InteractivePostCatalogScreenCoordinator)
        #expect(catalogue.assistant == .unknown)
        
        agentPlatformService?.listMyPersonalAgentsReturnValue = AgentsRead.agents(count: 1).result
        let deferredNotClosed = deferFailure(navigationStackCoordinator.observe(\.sheetCoordinatorID), timeout: .milliseconds(300)) { $0 == nil }
        let deferredRead = deferFulfillment(catalogue.viewModel.context.observe(\.viewState.assistant)) { $0 == .available }
        catalogue.viewModel.context.send(viewAction: .retryAgents)
        #expect(catalogue.viewModel.context.viewState.isReadingAgents)
        try await deferredRead.fulfill()
        try await deferredNotClosed.fulfill()
        
        #expect(navigationStackCoordinator.sheetCoordinator === sheet)
        #expect(!catalogue.viewModel.context.viewState.isReadingAgents)
    }
    
    /// Already in the room: the catalogue opens over it.
    @Test
    func aCatalogueLinkForTheRoomOnScreenOpensTheCatalogue() async throws {
        setupRoomFlowCoordinator(agentsRead: .agents(count: 1))
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        
        try await processExpectingSheet(route: .catalogTemplate(templateID: "poll", roomID: "1"))
        #expect((navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator is InteractivePostCatalogScreenCoordinator)
    }
    
    /// A link for another chat is the chats tab's, not this room's.
    @Test
    func aCatalogueLinkForAnotherRoomIsIgnored() async throws {
        setupRoomFlowCoordinator(agentsRead: .agents(count: 1))
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        
        let deferredNoSheet = deferFailure(navigationStackCoordinator.observe(\.sheetCoordinatorID), timeout: .milliseconds(300)) { $0 != nil }
        roomFlowCoordinator.handleAppRoute(.catalogTemplate(templateID: "poll", roomID: "2"), animated: true)
        roomFlowCoordinator.handleAppRoute(.catalogTemplate(templateID: "poll", roomID: nil), animated: true)
        try await deferredNoSheet.fulfill()
    }

    /// «Fill it in with the agent» opens the template's thread in the agent's DM, which no room flow opened: the thread's
    /// timeline reads the DM's live one, so that timeline is subscribed before the thread's is built (1.0.4: it trapped).
    @Test("Filling a template in with the agent subscribes the DM's timeline before building its thread")
    func fillInSubscribesTheDMTimeline() async throws {
        setupCatalogueWithAgentDM()
        let threadBuilt = recordThreadBuilds { ($0.timeline as? TimelineProxyMock)?.subscribeForUpdatesCalled ?? false }
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()
        
        let deferredBuilt = deferFulfillment(threadBuilt) { _ in true }
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        #expect(try await deferredBuilt.fulfill())
    }
    
    /// The DM is never subscribed as a room: that sets sliding sync's room subscriptions to the DM alone, and the room
    /// under the sheet stopped getting its messages live.
    @Test("Opening a thread from the catalogue leaves the room subscriptions alone")
    func fillInLeavesTheRoomSubscriptionsAlone() async throws {
        let dm = setupCatalogueWithAgentDM()
        let threadBuilt = recordThreadBuilds { _ in true }
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()
        
        let deferredBuilt = deferFulfillment(threadBuilt) { _ in true }
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        try await deferredBuilt.fulfill()
        #expect(!dm.subscribeForUpdatesCalled)
    }
    
    /// A thread from «Yours» reuses the catalogue's DM proxy, which nothing subscribed either.
    @Test("Opening a thread from «Yours» subscribes the DM's timeline before building the thread")
    func openThreadSubscribesTheDMTimeline() async throws {
        setupCatalogueWithAgentDM()
        let threadBuilt = recordThreadBuilds { ($0.timeline as? TimelineProxyMock)?.subscribeForUpdatesCalled ?? false }
        let catalogue = try await openCatalogue()
        
        let deferredBuilt = deferFulfillment(threadBuilt) { _ in true }
        catalogue.viewModel.context.send(viewAction: .openThread(Self.yoursThread))
        #expect(try await deferredBuilt.fulfill())
    }
    
    /// No spinner covers «Yours»: a second tap while the first thread opens pushed it twice.
    @Test("A second tap on a «Yours» thread while the first one opens is ignored")
    func aSecondOpenThreadInFlightIsIgnored() async throws {
        setupCatalogueWithAgentDM()
        let threadBuilt = recordThreadBuilds { _ in true }
        let catalogue = try await openCatalogue()
        
        let deferredFirst = deferFulfillment(threadBuilt) { _ in true }
        catalogue.viewModel.context.send(viewAction: .openThread(Self.yoursThread))
        catalogue.viewModel.context.send(viewAction: .openThread(Self.yoursThread))
        try await deferredFirst.fulfill()
        
        let deferredNoSecond = deferFailure(threadBuilt, timeout: .milliseconds(300)) { _ in true }
        try await deferredNoSecond.fulfill()
        #expect(timelineControllerFactory.buildThreadTimelineControllerThreadRootEventIDInitialFocussedEventIDRoomProxyTimelineItemFactoryMediaProviderCallsCount == 1)
        
        // Once the first open has finished, a later tap opens the thread again.
        let deferredAgain = deferFulfillment(threadBuilt) { _ in true }
        catalogue.viewModel.context.send(viewAction: .openThread(Self.yoursThread))
        try await deferredAgain.fulfill()
        #expect(timelineControllerFactory.buildThreadTimelineControllerThreadRootEventIDInitialFocussedEventIDRoomProxyTimelineItemFactoryMediaProviderCallsCount == 2)
    }
    
    /// AGENT-PLATFORM (1.0.4, SDK spiral.29): a seed over the encrypted budget is refused before anything goes: no DM
    /// opened, no request root (the server's 413 on the seed left an orphan root in the DM each time).
    @Test("«Change» on code over the encrypted budget sends nothing and says so")
    func aSeedOverTheBudgetSendsNoRoot() async throws {
        let dm = setupCatalogueWithAgentDM()
        let threadBuilt = recordThreadBuilds { _ in true }
        let toasts = recordToasts()
        let catalogue = try await openCatalogue()
        // AGENT-PLATFORM (1.0.5, SDK spiral.7): a seed's code goes in its own file, up to `spiralPostSeedSourceMaxBytes`.
        let source = "export default function App() { return null }\n// " + String(repeating: "x", count: Int(spiralPostSeedSourceMaxBytes()))
        let poll = try await catalogueTemplateWithSource(source)
        
        let deferredToast = deferFulfillment(toasts) { $0 == UntranslatedL10n.screenRoomInteractivePostChangeTooLarge }
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        try await deferredToast.fulfill()
        
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0, "no root, no seed")
        #expect(!clientProxy.directRoomOrPendingInviteForUserIDCalled, "the DM isn't even looked for")
        #expect(agentPlatformService?.fetchAgentReadModelAgentIDCalled == false, "nor the agent's page read")
        #expect(agentPlatformService?.inviteOwnerToAgentDMAgentIDCalled == false, "nor the platform asked")
        #expect(!clientProxy.createRoomCalled)
        try await deferFailure(threadBuilt, timeout: .milliseconds(300)) { _ in true }.fulfill()
    }
    
    /// No code is refused the same way, with the line a seed Rust didn't write used to give after its root went.
    @Test("«Change» on a post with no code sends nothing")
    func aSeedWithNoCodeSendsNoRoot() async throws {
        let dm = setupCatalogueWithAgentDM()
        let toasts = recordToasts()
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource("  \n ")
        
        let deferredToast = deferFulfillment(toasts) { $0 == UntranslatedL10n.screenRoomInteractivePostCodeNotSent }
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        try await deferredToast.fulfill()
        
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0)
        #expect(!clientProxy.directRoomOrPendingInviteForUserIDCalled)
        #expect(agentPlatformService?.fetchAgentReadModelAgentIDCalled == false)
        #expect(agentPlatformService?.inviteOwnerToAgentDMAgentIDCalled == false)
    }
    
    /// «Change» on a published post with no origin thread starts one from the post's own code: over the budget, nothing
    /// goes, neither the DM lookup, the request root nor the Editing marker.
    @Test("«Change» on a post with no origin and code over the budget sends nothing")
    func changingAPostOverTheBudgetSendsNothing() async throws {
        let dm = setupCatalogueWithAgentDM()
        let toasts = recordToasts()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        let manifestJSON = #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","capabilities":[]}"#
        let source = "export default () => null;\n// " + String(repeating: "x", count: Int(spiralPostSeedSourceMaxBytes()))
        let packed = SpiralAppTestContainer.pack(manifestJSON: manifestJSON, entry: "app.jsx", source: source)
        clientProxy.spiralPostArtifactSourceReturnValue = .success(packed)
        let post = SpiralAppPost(InteractivePostContent(body: "Табло", appId: "gen-abc", runtime: "1", title: "Табло", aspect: "1:1",
                                                        stateChannel: "matrix", sha256: spiralPostDigest(packed: packed),
                                                        url: "mxc://spiral.md/post", fileJson: nil))
        let deferredToast = deferFulfillment(toasts) { $0 == UntranslatedL10n.screenRoomInteractivePostChangeTooLarge }
        room.changeInteractivePostForTesting(eventID: "$post", post: post, title: "Табло")
        try await deferredToast.fulfill()
        
        #expect(clientProxy.spiralPostArtifactSourceCallsCount == 1, "the post's own code was read")
        #expect(!clientProxy.directRoomOrPendingInviteForUserIDCalled, "the DM isn't even looked for")
        #expect(agentPlatformService?.fetchAgentReadModelAgentIDCalled == false, "nor the agent's page read")
        #expect(agentPlatformService?.inviteOwnerToAgentDMAgentIDCalled == false, "nor the platform asked")
        #expect(!clientProxy.createRoomCalled)
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0, "no root, no Editing marker, no seed")
    }
    
    /// AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): only a post this build would run seeds a thread from its
    /// code, by its row's verdict (Rust's `spiralPostMountVerdict`): one asking for a capability outside the nine, or
    /// written for a newer runtime, says the error and opens, sends and looks for nothing.
    @Test("«Change» on a post whose verdict doesn't mount says the error and sends nothing", arguments: [
        #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","capabilities":["state.future.read"]}"#,
        #"{"app_id":"gen-abc","runtime":"9","entry":"app.jsx","capabilities":[]}"#
    ])
    func changingAPostWhoseVerdictDoesNotMountSendsNothing(manifestJSON: String) async throws {
        let dm = setupCatalogueWithAgentDM()
        let toasts = recordToasts()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        let packed = SpiralAppTestContainer.pack(manifestJSON: manifestJSON, entry: "app.jsx", source: "export default () => null;")
        try #require(!packed.isEmpty)
        clientProxy.spiralPostArtifactSourceReturnValue = .success(packed)
        let post = SpiralAppPost(InteractivePostContent(body: "Табло", appId: "gen-abc", runtime: "1", title: "Табло", aspect: "1:1",
                                                        stateChannel: "matrix", sha256: spiralPostDigest(packed: packed),
                                                        url: "mxc://spiral.md/post", fileJson: nil))

        let deferredToast = deferFulfillment(toasts) { $0 == L10n.errorUnknown }
        room.changeInteractivePostForTesting(eventID: "$post", post: post, title: "Табло")
        try await deferredToast.fulfill()

        #expect(clientProxy.spiralPostArtifactSourceCallsCount == 1, "the post's own code was read")
        #expect(!clientProxy.directRoomOrPendingInviteForUserIDCalled, "the DM isn't even looked for")
        #expect(agentPlatformService?.fetchAgentReadModelAgentIDCalled == false)
        expectNothingSentOrMade(into: dm)
    }

    /// AGENT-PLATFORM (1.0.5, large posts): the seed's file goes up once the DM is found and before anything is sent;
    /// when it doesn't, nothing is: no request root, no seed (1.0.4's rule for a seed that can't go).
    @Test("«Change» whose code's file doesn't upload sends nothing and says so")
    func aSeedWhoseFileDoesNotUploadSendsNothing() async throws {
        let dm = setupCatalogueWithAgentDM()
        clientProxy.uploadEncryptedMediaReturnValue = .failure(.invalidMedia)
        let toasts = recordToasts()
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()

        let deferredToast = deferFulfillment(toasts) { $0 == UntranslatedL10n.screenRoomInteractivePostCodeNotSent }
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        try await deferredToast.fulfill()

        #expect(clientProxy.uploadEncryptedMediaCallsCount == 1)
        expectNothingSentOrMade(into: dm)
    }

    /// AGENT-PLATFORM (1.0.5, large posts): the DM is looked up before the seed's file goes up, so a DM that is still an
    /// invite, where nothing is sent, uploads no file either.
    @Test("«Change» while the agent's DM is still an invite uploads no file")
    func aSeedForADMStillAnInviteUploadsNothing() async throws {
        let dm = setupCatalogueWithAgentDM()
        setupAgentDMInvite()
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()

        let deferredJoinScreen = deferJoinScreen()
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        try await deferredJoinScreen.fulfill()

        #expect(!clientProxy.uploadEncryptedMediaCalled, "no file for a thread that doesn't start")
        expectNothingSentOrMade(into: dm)
    }

    /// A file on another server than the person's is refused before anything goes, as a failed upload is.
    @Test("«Change» whose code's file isn't on the person's server sends nothing")
    func aSeedFileOnAnotherServerSendsNothing() async throws {
        let dm = setupCatalogueWithAgentDM()
        clientProxy.userIDServerName = "elsewhere.org"
        let toasts = recordToasts()
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()

        let deferredToast = deferFulfillment(toasts) { $0 == UntranslatedL10n.screenRoomInteractivePostCodeNotSent }
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        try await deferredToast.fulfill()

        expectNothingSentOrMade(into: dm)
    }

    /// Within the budget the thread opens as before: the request's root first, then the seed on it.
    @Test("«Change» on code within the budget sends the root, then the seed")
    func aSeedWithinTheBudgetSendsTheRootThenTheSeed() async throws {
        let dm = setupCatalogueWithAgentDM()
        let threadBuilt = recordThreadBuilds { _ in true }
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()
        
        let deferredBuilt = deferFulfillment(threadBuilt) { _ in true }
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        try await deferredBuilt.fulfill()
        
        let sent = dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedInvocations.map(\.content)
        try #require(sent.count == 2)
        #expect(!sent[0].contains("com.spiral.seed"), "the request's root first")
        #expect(sent[1].contains("com.spiral.seed"))
        #expect(sent[1].contains("$root"), "the seed is on that root")
    }

    /// AGENT-PLATFORM (1.0.4): the person hasn't accepted their agent's DM invite yet. A new post's thread used to make a
    /// second DM with the agent; now the catalogue closes and the invite opens on the join screen, for the stock Accept
    /// (ADR-0017), and nothing is sent, made or joined.
    @Test("A new post while the agent's DM is still an invite opens the invite and sends nothing")
    func aNewPostWhileTheAgentsDMIsAnInviteOpensTheInvite() async throws {
        let dm = setupCatalogueWithAgentDM()
        setupAgentDMInvite()
        let log = recordIndicators()
        let catalogue = try await openCatalogue()

        let deferredJoinScreen = deferJoinScreen()
        catalogue.viewModel.context.send(viewAction: .startNew(description: "A poll"))
        try await deferredJoinScreen.fulfill()

        #expect(navigationStackCoordinator.sheetCoordinator == nil, "the catalogue closed")
        expectNothingSentOrMade(into: dm)
        // AGENT-PLATFORM (1.0.5, D11): no «make the post again» toast; the accept carries on (the PostInvite tests).
        #expect(log.toastTitles.isEmpty)
        let shown = log.events.filter { $0 == "show:\(Self.loadingID)" }.count
        #expect(shown > 0)
        #expect(log.events.filter { $0 == "hide:\(Self.loadingID)" }.count == shown, "no spinner left over the join screen")
    }
    
    /// «+» → Interactive post with two agents: the picked agent's DM is still an invite, so it opens and nothing is sent.
    @Test("A post from the agent picker while the agent's DM is still an invite opens the invite")
    func aPickedAgentWhoseDMIsAnInviteOpensTheInvite() async throws {
        let dm = setupCatalogueWithAgentDM()
        agentPlatformService?.listMyPersonalAgentsReturnValue = AgentsRead.agents(count: 2).result
        setupAgentDMInvite()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        
        let deferredPicker = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        room.presentInteractivePostAgentPickerForTesting()
        try await deferredPicker.fulfill()
        let picker = try #require((navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator as? AgentPickerScreenCoordinator)
        
        let log = recordIndicators()
        let deferredJoinScreen = deferJoinScreen()
        picker.selectAgentForTesting(id: "a1")
        try await deferredJoinScreen.fulfill()
        
        #expect(navigationStackCoordinator.sheetCoordinator == nil)
        expectNothingSentOrMade(into: dm)
        #expect(log.toastTitles.isEmpty) // AGENT-PLATFORM (1.0.5, D11): the accept carries on, no toast
    }
    
    /// «Change» on a published post with no origin thread: the agent's DM is still an invite, so it opens, and neither
    /// the request's root, the Editing marker nor the seed goes.
    @Test("«Change» on a post while the agent's DM is still an invite opens the invite")
    func changingAPostWhileTheAgentsDMIsAnInviteOpensTheInvite() async throws {
        let dm = setupCatalogueWithAgentDM()
        setupAgentDMInvite()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        let manifestJSON = #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","capabilities":[]}"#
        let packed = SpiralAppTestContainer.pack(manifestJSON: manifestJSON, entry: "app.jsx", source: "export default () => null;")
        clientProxy.spiralPostArtifactSourceReturnValue = .success(packed)
        let post = SpiralAppPost(InteractivePostContent(body: "Табло", appId: "gen-abc", runtime: "1", title: "Табло", aspect: "1:1",
                                                        stateChannel: "matrix", sha256: spiralPostDigest(packed: packed),
                                                        url: "mxc://spiral.md/post", fileJson: nil))
        
        let log = recordIndicators()
        let deferredJoinScreen = deferJoinScreen()
        room.changeInteractivePostForTesting(eventID: "$post", post: post, title: "Табло")
        try await deferredJoinScreen.fulfill()
        
        expectNothingSentOrMade(into: dm)
        #expect(log.toastTitles.isEmpty) // AGENT-PLATFORM (1.0.5, D11): the accept carries on, no toast
    }

    /// A DM lookup that fails is no answer: the error is said, and nothing is sent or made.
    @Test("A new post whose DM lookup fails says so and sends nothing")
    func aNewPostWhoseDMLookupFailsSendsNothing() async throws {
        let dm = setupCatalogueWithAgentDM()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .failure(.sdkError(ClientProxyMockError.generic)) }
        let toasts = recordToasts()
        let catalogue = try await openCatalogue()

        let deferredToast = deferFulfillment(toasts) { $0 == L10n.errorUnknown }
        catalogue.viewModel.context.send(viewAction: .startNew(description: "A poll"))
        try await deferredToast.fulfill()

        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0)
        #expect(!clientProxy.createRoomCalled)
    }

    /// AGENT-PLATFORM (1.0.4, post budget): a catalogue template whose post is past the encrypted budget is refused by
    /// Rust before its send: the person is told so and nothing goes into the room (the server answered 413 before).
    @Test("A template over the encrypted budget says so and sends nothing")
    func aTemplateOverTheBudgetSendsNothing() async throws {
        setupRoomFlowCoordinator()
        let room = JoinedRoomProxyMock(.init(id: "1", name: "Група"))
        room.loadOrFetchEventDetailsForReturnValue = .success(TimelineEventSDKMock())
        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .success("$post")
        let roomForIdentifier = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            guard identifier == "1" else { return await roomForIdentifier?(identifier) }
            return .joined(room)
        }
        clientProxy.uploadEncryptedMediaReturnValue = .success(EncryptedUpload(mxcUri: "mxc://spiral.md/x",
                                                                               fileJson: #"{"url":"mxc://spiral.md/x","key":{"k":"secret"},"iv":"i","hashes":{"sha256":"h"},"v":"v2"}"#))
        let toasts = recordToasts()
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()
        try #"{"app_id":"tpl-poll","runtime":"1","entry":"app.jsx","capabilities":[]}"#
            .write(to: userSettings.app.interactiveCatalogURL.appending(path: poll.manifest), atomically: true, encoding: .utf8)
        let big = SpiralCatalogItem(id: poll.id, title: String(repeating: "x", count: Int(spiralPostContentMaxBytes()) / 2 + 1),
                                    description: poll.description, ask: poll.ask, aspect: poll.aspect, runtime: poll.runtime,
                                    source: poll.source, module: poll.module, moduleSha256: poll.moduleSha256, manifest: poll.manifest,
                                    still: poll.still, facts: poll.facts, isNew: poll.isNew)

        let deferredToast = deferFulfillment(toasts) { $0 == UntranslatedL10n.screenRoomInteractivePostPublishTooLarge }
        catalogue.viewModel.context.send(viewAction: .publishTemplate(big))
        try await deferredToast.fulfill()

        #expect(clientProxy.uploadEncryptedMediaCallsCount == 0, "refused before the upload")
        #expect(room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0)
    }
    
    // MARK: - A refused raw send (1.0.4, the resolve sheet answers first, the resend after)
    
    /// A template refused for a security change, and the sheet swiped away: «Not now», said as nothing.
    @Test("A refused template and «Not now» say nothing")
    func aRefusedTemplateAndNotNowSayNothing() async throws {
        let room = setupTemplateRoom { _ in .failure(.verifiedUser(Self.refusal)) }
        let log = recordIndicators()
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithManifest()
        
        catalogue.viewModel.context.send(viewAction: .publishTemplate(poll))
        let sheet = try await resolveSheet(on: navigationStackCoordinator)
        #expect(sheet.failure == Self.refusal)
        navigationStackCoordinator.setSheetCoordinator(nil) // a swipe
        try await deferFailure(log.toasts, timeout: .milliseconds(300)) { _ in true }.fulfill()
        
        #expect(room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1)
    }
    
    /// «Send anyway» on a refused template: the progress shows again, the post goes out and the room is told, as for
    /// a send that was never refused.
    @Test("A refused template sent anyway is published")
    func aRefusedTemplateSentAnywayIsPublished() async throws {
        let log = IndicatorLog()
        let room = setupTemplateRoom { calls in
            log.events.append("send")
            return calls == 1 ? .failure(.verifiedUser(Self.refusal)) : .success("$post")
        }
        recordIndicators(into: log)
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithManifest()
        
        catalogue.viewModel.context.send(viewAction: .publishTemplate(poll))
        let sheet = try await resolveSheet(on: navigationStackCoordinator)
        let deferredToast = deferFulfillment(log.toasts) { _ in true }
        #expect(await (try? sheet.resolver.resolve(Self.refusal, Self.refusal, true).get()) != nil)
        navigationStackCoordinator.setSheetCoordinator(nil) // the sheet closes on the answer
        let toast = try await deferredToast.fulfill()
        
        #expect(toast != L10n.errorUnknown)
        #expect(toast.hasPrefix(UntranslatedL10n.screenRoomInteractiveDraftPublishedInto("")), "«Published in …»")
        #expect(room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 2)
        let resend = try #require(log.events.lastIndex(of: "send"))
        #expect(log.events[..<resend].last == "show:\(Self.loadingID)", "the progress is back before the resend")
    }
    
    /// «Change» whose thread root is refused, and «Not now»: nothing more goes into the DM, and nothing is said.
    @Test("A refused «Change» root and «Not now» send nothing more")
    func aRefusedChangeRootAndNotNowSendNothingMore() async throws {
        let dm = setupCatalogueWithAgentDM()
        dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .failure(.verifiedUser(Self.refusal))
        let threadBuilt = recordThreadBuilds { _ in true }
        let log = recordIndicators()
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()
        let catalogueStack = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        _ = try await resolveSheet(on: catalogueStack)
        catalogueStack.setSheetCoordinator(nil)
        try await deferFailure(threadBuilt, timeout: .milliseconds(300)) { _ in true }.fulfill()
        
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1, "no seed on a root never sent")
        #expect(log.toastTitles.isEmpty)
    }
    
    /// «Send anyway» on a refused «Change» root: the progress shows again, the root goes, then the seed on it.
    @Test("A refused «Change» root sent anyway opens the thread")
    func aRefusedChangeRootSentAnywayOpensTheThread() async throws {
        let dm = setupCatalogueWithAgentDM()
        let log = recordIndicators()
        dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDClosure = { [dm] _, _, _ in
            log.events.append("send")
            return dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1 ? .failure(.verifiedUser(Self.refusal)) : .success("$root")
        }
        // The test's thread build fails, and says so: only what was said before it counts.
        let threadBuilt = recordThreadBuilds { _ in !log.toastTitles.contains(L10n.errorUnknown) }
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()
        let catalogueStack = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        
        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        let sheet = try await resolveSheet(on: catalogueStack)
        let deferredBuilt = deferFulfillment(threadBuilt) { _ in true }
        #expect(await (try? sheet.resolver.resolve(Self.refusal, Self.refusal, true).get()) != nil)
        catalogueStack.setSheetCoordinator(nil)
        let saidNoErrorBeforeTheThread = try await deferredBuilt.fulfill()
        
        let sent = dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedInvocations.map(\.content)
        try #require(sent.count == 3)
        #expect(sent[0] == sent[1], "the same root, sent again")
        #expect(sent[2].contains("com.spiral.seed"), "then the seed on it")
        #expect(saidNoErrorBeforeTheThread)
        let resend = try #require(log.events.indices.filter { log.events[$0] == "send" }.dropFirst().first)
        #expect(log.events[..<resend].last == "show:\(Self.loadingID)", "the progress is back before the resend")
    }
    
    /// A refused template whose sheet never appears: at the question's deadline the sheet is taken down and the
    /// person is told it went wrong, not left with nothing (they decided nothing).
    @Test("A refused template whose sheet never appears says it failed")
    func aRefusedTemplateWhoseSheetNeverAppearsSaysItFailed() async throws {
        let room = setupTemplateRoom { _ in .failure(.verifiedUser(Self.refusal)) }
        let log = recordIndicators()
        roomFlowCoordinator.resolveSheetAppearanceDeadline = .milliseconds(500)
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithManifest()
        let deferredToast = deferFulfillment(log.toasts, timeout: .seconds(10)) { _ in true }

        catalogue.viewModel.context.send(viewAction: .publishTemplate(poll))
        _ = try await resolveSheet(on: navigationStackCoordinator)
        let toast = try await deferredToast.fulfill()

        #expect(toast == L10n.errorUnknown)
        #expect(!(navigationStackCoordinator.sheetCoordinator is ResolveVerifiedUserSendFailureScreenCoordinator), "taken down")
        #expect(room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1)
    }

    /// A refused «Change» root whose sheet never appears: taken down, the error said, no seed sent.
    @Test("A refused «Change» root whose sheet never appears says it failed")
    func aRefusedChangeRootWhoseSheetNeverAppearsSaysItFailed() async throws {
        let dm = setupCatalogueWithAgentDM()
        dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .failure(.verifiedUser(Self.refusal))
        let log = recordIndicators()
        roomFlowCoordinator.resolveSheetAppearanceDeadline = .milliseconds(500)
        let catalogue = try await openCatalogue()
        let poll = try await catalogueTemplateWithSource()
        let catalogueStack = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        let deferredToast = deferFulfillment(log.toasts, timeout: .seconds(10)) { _ in true }

        catalogue.viewModel.context.send(viewAction: .changeTemplate(poll))
        _ = try await resolveSheet(on: catalogueStack)
        let toast = try await deferredToast.fulfill()

        #expect(toast == L10n.errorUnknown)
        #expect(!(catalogueStack.sheetCoordinator is ResolveVerifiedUserSendFailureScreenCoordinator), "taken down")
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1, "no seed on a root never sent")
    }

    /// The presenter supplies the take-down; the question's deadline uses it. A sheet that appeared stays up.
    @Test("A resolve sheet that appeared is not taken down at the deadline")
    func aResolveSheetThatAppearedStaysUp() async throws {
        let stack = NavigationStackCoordinator()
        let room = JoinedRoomProxyMock(.init())
        var subscription: AnyCancellable?
        let send = Task {
            await RawSendResolution.send(roomProxy: room,
                                         present: { failure, resolver in
                                             subscription = RoomFlowCoordinator.presentResolveSendFailure(failure: failure,
                                                                                                          resolver: resolver,
                                                                                                          userIndicatorController: UserIndicatorControllerMock(),
                                                                                                          on: stack) { }
                                             resolver.appeared() // what the sheet's view says once it is on screen
                                         },
                                         appearanceDeadline: .milliseconds(50),
                                         attempt: { .failure(.verifiedUser(Self.refusal)) as Result<String, RoomProxyError> })
        }
        _ = try await resolveSheet(on: stack)
        try await Task.sleep(for: .milliseconds(200))

        #expect(stack.sheetCoordinator is ResolveVerifiedUserSendFailureScreenCoordinator)
        stack.setSheetCoordinator(nil) // the person swipes it away
        guard case .notNow = await send.value else {
            Issue.record("expected «not now»")
            return
        }
        subscription?.cancel()
    }

    /// A sheet that never appears is taken down by the question's deadline, and the send fails.
    @Test("A resolve sheet that never appears is taken down")
    func aResolveSheetThatNeverAppearsIsTakenDown() async {
        let stack = NavigationStackCoordinator()
        let room = JoinedRoomProxyMock(.init())
        var dismissed = 0
        var subscription: AnyCancellable?
        let result = await RawSendResolution.send(roomProxy: room,
                                                  present: { failure, resolver in
                                                      subscription = RoomFlowCoordinator.presentResolveSendFailure(failure: failure,
                                                                                                                   resolver: resolver,
                                                                                                                   userIndicatorController: UserIndicatorControllerMock(),
                                                                                                                   on: stack) { dismissed += 1 }
                                                  },
                                                  appearanceDeadline: .milliseconds(50),
                                                  attempt: { .failure(.verifiedUser(Self.refusal)) as Result<String, RoomProxyError> })

        guard case .failed(.verifiedUser) = result else {
            Issue.record("expected the refusal as the failure, got \(result)")
            return
        }
        #expect(stack.sheetCoordinator == nil)
        #expect(dismissed == 1)
        subscription?.cancel()
    }

    /// A refusal naming no one builds no resolve sheet on any route (Element's screen stops the app for it): the
    /// question ends as not shown, so a raw send fails and a post's paused moves line is told the question ended.
    @Test(arguments: [TimelineItemSendFailure.VerifiedUser.hasUnsignedDevice(devices: [:]), .changedIdentity(users: [])])
    func aRefusalNamingNoOneBuildsNoSheet(failure: TimelineItemSendFailure.VerifiedUser) async {
        let stack = NavigationStackCoordinator()
        var notShown = 0
        var dismissed = 0
        let resolver = VerifiedUserSendFailureResolver(roomProxy: JoinedRoomProxyMock(.init()),
                                                       resolve: { _, _, _ in .success(()) },
                                                       resend: { .success(()) },
                                                       notShown: { notShown += 1 })
        let subscription = RoomFlowCoordinator.presentResolveSendFailure(failure: failure,
                                                                         resolver: resolver,
                                                                         userIndicatorController: UserIndicatorControllerMock(),
                                                                         on: stack) { dismissed += 1 }

        #expect(stack.sheetCoordinator == nil)
        #expect(notShown == 1)
        #expect(dismissed == 1)
        subscription.cancel()
    }

    /// The take-down removes only its own sheet: one that replaced it stays.
    @Test("The take-down leaves a different sheet alone")
    func theTakeDownLeavesAnotherSheetAlone() {
        let stack = NavigationStackCoordinator()
        var takeDown: (() -> Void)?
        let resolver = VerifiedUserSendFailureResolver(roomProxy: JoinedRoomProxyMock(.init()),
                                                       resolve: { _, _, _ in .success(()) },
                                                       resend: { .success(()) },
                                                       setTakeDown: { takeDown = $0 })
        let subscription = RoomFlowCoordinator.presentResolveSendFailure(failure: Self.refusal,
                                                                         resolver: resolver,
                                                                         userIndicatorController: UserIndicatorControllerMock(),
                                                                         on: stack) { }
        let shown = stack.sheetCoordinator // still alive, as when its own dismissal is under way
        let other = NavigationStackCoordinator()
        stack.setSheetCoordinator(other)

        takeDown?()

        #expect(takeDown != nil)
        #expect(shown is ResolveVerifiedUserSendFailureScreenCoordinator)
        #expect(stack.sheetCoordinator === other)
        subscription.cancel()
    }
    
    // MARK: - Spaces
    
    @Test
    func spacePermalink() async throws {
        setupRoomFlowCoordinator()
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        
        try await process(route: .childRoom(roomID: "space1", via: []), expectedStackCount: 1)
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.first is SpaceScreenCoordinator)
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 344)
    @Test
    func theThreadListReturnsToTheDetailsAtTheRoot() async throws {
        try setupThreadListRoom()
        try await processExpectingNewRootCoordinator(route: .roomDetails(roomID: "1"))
        
        try await presentThreadList(expectedStackCount: 1)
        #expect(roomFlowCoordinator.stateMachine.state == .threadList(previousState: .roomDetails(isRoot: true)))
        
        try await pop(expectedStackCount: 0)
        #expect(roomFlowCoordinator.stateMachine.state == .roomDetails(isRoot: true))
    }
    
    @Test
    func theThreadListReturnsToTheDetailsOverTheRoom() async throws {
        try setupThreadListRoom()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        try await process(route: .roomDetails(roomID: "1"), expectedStackCount: 1)
        
        try await presentThreadList(expectedStackCount: 2)
        #expect(roomFlowCoordinator.stateMachine.state == .threadList(previousState: .roomDetails(isRoot: false)))
        
        try await pop(expectedStackCount: 1)
        #expect(roomFlowCoordinator.stateMachine.state == .roomDetails(isRoot: false))
    }
    
    /// A notification for the room, with the details at the root: there's no room to pop back to, so it's presented.
    @Test
    func aRouteOverTheDetailsAtTheRootShowsTheRoom() async throws {
        try setupThreadListRoom()
        try await processExpectingNewRootCoordinator(route: .roomDetails(roomID: "1"))
        try await presentThreadList(expectedStackCount: 1)
        
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        
        #expect(navigationStackCoordinator.rootCoordinator is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        #expect(roomFlowCoordinator.stateMachine.state == .room)
    }
    
    /// With the room at the root, the same route pops to it and keeps it.
    @Test
    func aRouteOverTheDetailsOverTheRoomKeepsTheRoom() async throws {
        try setupThreadListRoom()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let roomCoordinator = navigationStackCoordinator.rootCoordinator
        try await process(route: .roomDetails(roomID: "1"), expectedStackCount: 1)
        try await presentThreadList(expectedStackCount: 2)
        
        try await process(route: .room(roomID: "1", via: []), expectedStackCount: 0)
        
        #expect(navigationStackCoordinator.rootCoordinator === roomCoordinator)
        #expect(roomFlowCoordinator.stateMachine.state == .room)
    }
    
    // AGENT-PLATFORM (Brief 0083, question 359)
    @Test
    func anAgentsRowReturnsToTheDetails() async throws {
        try setupAgentRowRoom()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        try await process(route: .roomDetails(roomID: "1"), expectedStackCount: 1)
        
        try await presentAgentRow(expectedStackCount: 2)
        #expect(roomFlowCoordinator.stateMachine.state == .agentRowFlow(previousState: .roomDetails(isRoot: false)))
        
        try await pop(expectedStackCount: 1)
        #expect(roomFlowCoordinator.stateMachine.state == .roomDetails(isRoot: false))
    }
    
    /// A notification for the room over an agent's row: the row's end finds the flow already moved on.
    @Test
    func aRouteOverAnAgentsRowKeepsTheRoom() async throws {
        try setupAgentRowRoom()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let roomCoordinator = navigationStackCoordinator.rootCoordinator
        try await process(route: .roomDetails(roomID: "1"), expectedStackCount: 1)
        try await presentAgentRow(expectedStackCount: 2)
        
        try await process(route: .room(roomID: "1", via: []), expectedStackCount: 0)
        
        #expect(navigationStackCoordinator.rootCoordinator === roomCoordinator)
        #expect(roomFlowCoordinator.stateMachine.state == .room)
    }
    
    /// An agent's «Open chat» for the room the row was opened from lands on that room, not on a second copy of it.
    @Test
    func openingThisRoomFromAnAgentsRowReturnsToTheRoom() async throws {
        try setupAgentRowRoom()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let roomCoordinator = navigationStackCoordinator.rootCoordinator
        try await process(route: .roomDetails(roomID: "1"), expectedStackCount: 1)
        try await presentAgentRow(expectedStackCount: 2)
        
        #expect(roomFlowCoordinator.agentRowFlowCoordinator != nil)
        
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 0 }
        #expect(roomFlowCoordinator.showTimeline(ifRoomID: "1"))
        try await deferred.fulfill()
        
        #expect(navigationStackCoordinator.rootCoordinator === roomCoordinator)
        #expect(roomFlowCoordinator.stateMachine.state == .room)
        // The route moved the state on before the row's screens went: the row's flow is let go all the same.
        let end = Date().addingTimeInterval(1)
        while roomFlowCoordinator.agentRowFlowCoordinator != nil, Date() < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(roomFlowCoordinator.agentRowFlowCoordinator == nil)
    }
    
    /// A child flow's timeline is one of the stack's screens: the ones over it go.
    @Test
    func openingThisRoomFromAnAgentsRowInAChildFlowReturnsToTheRoom() async throws {
        try setupAgentRowRoom(asChildFlow: true)
        navigationStackCoordinator.setRootCoordinator(BlankFormCoordinator())
        try await process(route: .room(roomID: "1", via: []), expectedStackCount: 1)
        let roomCoordinator = navigationStackCoordinator.stackCoordinators.first
        try await process(route: .roomDetails(roomID: "1"), expectedStackCount: 2)
        try await presentAgentRow(expectedStackCount: 3)
        
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        #expect(roomFlowCoordinator.showTimeline(ifRoomID: "1"))
        try await deferred.fulfill()
        
        #expect(navigationStackCoordinator.stackCoordinators.first === roomCoordinator)
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomScreenCoordinator)
    }
    
    /// The "…" menu on the chat's tools: the sheet goes, and the agent's profile is the room's to show.
    @Test
    func theProfileFromTheToolsSheetOpensOnTheRoom() async throws {
        try setupAgentRowRoom()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        try await presentAgentToolsSheet()
        
        roomFlowCoordinator.handle(.presentProfile(userID: "@assistant:example.com"))
        
        guard case .membersFlow = roomFlowCoordinator.stateMachine.state else {
            Issue.record("The agent's profile didn't open: \(roomFlowCoordinator.stateMachine.state)")
            return
        }
    }
    
    /// Another room isn't this flow's to show.
    @Test
    func anotherRoomFromAnAgentsRowIsLeftAlone() async throws {
        try setupAgentRowRoom()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        try await process(route: .roomDetails(roomID: "1"), expectedStackCount: 1)
        try await presentAgentRow(expectedStackCount: 2)
        
        #expect(!roomFlowCoordinator.showTimeline(ifRoomID: "2"))
        #expect(navigationStackCoordinator.stackCoordinators.count == 2)
    }
    
    /// AGENT-PLATFORM (1.0.4): a resolve sheet's «dismiss» takes it down only while it is still the stack's sheet. A
    /// late one, from a sheet already gone (a post's resolve released at its send bound, then returning), leaves the
    /// sheet that replaced it: a retry's, or a draft's.
    @Test
    func aLateDismissFromAGoneSheetLeavesTheNextSheet() {
        let stack = NavigationStackCoordinator()
        let gone = PlaceholderScreenCoordinator(hideBrandChrome: false)
        let goneDismiss = PassthroughSubject<Void, Never>()
        let goneSubscription = RoomFlowCoordinator.takeDownSheet(gone, from: stack, when: goneDismiss.eraseToAnyPublisher())
        stack.setSheetCoordinator(gone)
        stack.setSheetCoordinator(nil)
        
        let next = PlaceholderScreenCoordinator(hideBrandChrome: false)
        let nextDismiss = PassthroughSubject<Void, Never>()
        let nextSubscription = RoomFlowCoordinator.takeDownSheet(next, from: stack, when: nextDismiss.eraseToAnyPublisher())
        stack.setSheetCoordinator(next)
        
        goneDismiss.send(())
        #expect(stack.sheetCoordinator === next, "a gone sheet's late dismiss took down the one that replaced it")
        
        nextDismiss.send(())
        #expect(stack.sheetCoordinator == nil, "the sheet on screen didn't go when it asked")
        goneSubscription.cancel()
        nextSubscription.cancel()
    }
    
    // MARK: - A post's paused moves (AGENT-PLATFORM 1.0.4, SDK spiral.28)
    
    /// «Review» on the banner opens Element's resolve screen for whom the refusal names; the banner goes once the
    /// sheet does.
    @Test
    func reviewingPausedMovesOpensTheResolverAndTakesTheBannerDown() async throws {
        setupRoomFlowCoordinator()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@alice:matrix.org"])
        room.showSpiralMovesPaused(.verifiedUser(failure))
        #expect(room.spiralMovesPaused == .verifiedUser(failure))
        
        let deferredSheet = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        room.reviewSpiralMovesPausedForTesting()
        try await deferredSheet.fulfill()
        
        let sheet = try #require(navigationStackCoordinator.sheetCoordinator as? ResolveVerifiedUserSendFailureScreenCoordinator)
        #expect(sheet.failure == failure, "the resolver wasn't for whom the refusal named")
        #expect(room.spiralMovesPaused == .verifiedUser(failure), "the banner went before the review ended")
        
        navigationStackCoordinator.setSheetCoordinator(nil)
        #expect(room.spiralMovesPaused == nil, "the banner stayed after the resolver")
    }
    
    /// A «Review» the flow can't show now (another sheet is up) leaves the banner up: the refusal still stands.
    @Test
    func aReviewTheFlowCantShowKeepsTheBanner() async throws {
        setupRoomFlowCoordinator()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@alice:matrix.org"])
        room.showSpiralMovesPaused(.verifiedUser(failure))
        let deferredSheet = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        room.reviewSpiralMovesPausedForTesting()
        try await deferredSheet.fulfill()
        let sheet = try #require(navigationStackCoordinator.sheetCoordinator as? ResolveVerifiedUserSendFailureScreenCoordinator)
        
        room.reviewSpiralMovesPausedForTesting()
        
        #expect(navigationStackCoordinator.sheetCoordinator === sheet, "a second review replaced the sheet up")
        #expect(room.spiralMovesPaused == .verifiedUser(failure), "a review the flow couldn't show took the banner down")
    }
    
    /// A move refused until this session is verified: «Review» opens Element's identity confirmation, the chooser the
    /// first run shows (another device, the recovery key, or a reset), not session verification straight away, where
    /// a person with no other signed-in device would wait for ever. Another tap while it is up opens nothing more; it
    /// closes once this session is verified, and the banner goes with it.
    @Test
    func reviewingAnUnverifiedSessionOpensIdentityConfirmation() async throws {
        setupRoomFlowCoordinator()
        let security = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .unverified, recoveryState: .enabled))
        userSession.sessionSecurityStatePublisher = security.asCurrentValuePublisher()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        room.showSpiralMovesPaused(.sessionNotVerified)
        
        let deferredSheet = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        room.reviewSpiralMovesPausedForTesting()
        try await deferredSheet.fulfill()
        let sheet = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(sheet.rootCoordinator is IdentityConfirmationScreenCoordinator, "\(String(describing: sheet.rootCoordinator))")
        #expect(sheet.stackCoordinators.isEmpty, "a verification was started before the person chose how")
        #expect(room.spiralMovesPaused == .sessionNotVerified, "the banner went before the review ended")
        
        room.reviewSpiralMovesPausedForTesting()
        #expect(navigationStackCoordinator.sheetCoordinator === sheet, "a second review opened another")
        
        let deferredClosed = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 == nil }
        security.send(.init(verificationState: .verified, recoveryState: .enabled))
        try await deferredClosed.fulfill()
        #expect(room.spiralMovesPaused == nil, "the banner stayed once this session was verified")
    }
    
    /// The chooser's reset, opened over a room: the person can't sign out from a room's flow, so the reset that is the
    /// only option offers «Cancel», not «Sign out»; once the identity is reset, the whole review closes and the banner
    /// goes with it.
    @Test
    func aResetFromTheRoomsReviewOffersCancelAndClosesWhenDone() async throws {
        setupRoomFlowCoordinator()
        let security = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .unverified, recoveryState: .disabled))
        userSession.sessionSecurityStatePublisher = security.asCurrentValuePublisher()
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(false) // no other device: with no recovery, the reset is all there is
        clientProxy.resetIdentityReturnValue = .success(nil) // no interactive authentication: the reset just finishes
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        room.showSpiralMovesPaused(.sessionNotVerified)
        let deferredReview = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        room.reviewSpiralMovesPausedForTesting()
        try await deferredReview.fulfill()
        let review = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        let chooser = try #require(review.rootCoordinator as? IdentityConfirmationScreenCoordinator)
        // The chooser offers «Reset» once it knows the methods (until then the link is a disabled placeholder).
        let deferredMethods = deferFulfillment(chooser.contextForTesting.observe(\.viewState.availableActions)) { $0 != nil }
        try await deferredMethods.fulfill()
        #expect(chooser.contextForTesting.viewState.availableActions == [], "the chooser found a way to confirm besides a reset")
        
        let deferredReset = deferFulfillment(review.observe(\.sheetCoordinatorID)) { $0 != nil }
        chooser.resetForTesting()
        try await deferredReset.fulfill()
        let reset = try #require((review.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator as? EncryptionResetScreenCoordinator)
        #expect(reset.viewStateForTesting.mode.isResetTheOnlyOption, "the test meant the reset Element offers «Sign out» beside")
        #expect(reset.viewStateForTesting.showsCancel, "no way back to the room")
        #expect(!reset.viewStateForTesting.showsSignOut, "«Sign out» offered over a room")
        
        let deferredClosed = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 == nil }
        reset.resetForTesting()
        try await deferredClosed.fulfill()
        #expect(room.spiralMovesPaused == nil, "the banner stayed once the identity was reset")
    }
    
    /// A post's move refused in the generation thread: its timeline already told it over the sheet, and the room's
    /// banner, where «Review» is, is set only when this flow shows the agent DM the thread is in. Another room's
    /// banner would offer a review of a room the person isn't in.
    @Test(arguments: [("dm", false), ("1", true)])
    func aRefusalInTheGenerationThreadSetsTheBannerOnlyOverItsDM(dmID: String, showsBanner: Bool) async throws {
        setupCatalogueWithAgentDM(dmID: dmID)
        timelineControllerFactory.buildThreadTimelineControllerThreadRootEventIDInitialFocussedEventIDRoomProxyTimelineItemFactoryMediaProviderClosure = { _, _, roomProxy, _, _ in
            .success(TimelineControllerMock(.init(roomProxy: roomProxy, timelineItems: [])))
        }
        let catalogue = try await openCatalogue()
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        let stack = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        
        // The template's route also pushes its post screen, so the thread is looked for among the stack's screens.
        let deferredThread = deferFulfillment(stack.observe(\.stackCoordinators.count)) { _ in
            stack.stackCoordinators.contains { $0 is ThreadTimelineScreenCoordinator }
        }
        catalogue.viewModel.context.send(viewAction: .openThread(.init(id: "$root", dmRoomID: dmID, madeForRoomName: "Room",
                                                                       lastActivity: .now, title: "Poll", lastMessage: nil, replies: 1)))
        try await deferredThread.fulfill()
        let thread = try #require(stack.stackCoordinators.compactMap { $0 as? ThreadTimelineScreenCoordinator }.first)
        thread.spiralMovesPausedForTesting(.sessionNotVerified)
        
        #expect(room.spiralMovesPaused == (showsBanner ? .sessionNotVerified : nil),
                showsBanner ? "the DM's own banner wasn't set" : "another room's banner was set")
    }
    
    // MARK: - AGENT-PLATFORM (1.0.5): a report closes only itself
    
    /// Report a message, report the room (from its details), and report the sender while declining an invite: only the
    /// first is kept over a call and a route, and each one's Cancel takes down its own sheet only, never one that
    /// replaced it.
    @Test(arguments: ["message", "room", "invite"])
    func aReportClosesOnlyItsOwnSheet(report: String) async throws {
        switch report {
        case "message":
            setupRoomFlowCoordinator()
            try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
            roomFlowCoordinator.stateMachine.tryEvent(.presentReportContent(itemID: .randomEvent, senderID: "@bob:matrix.org"))
        case "room":
            setupRoomFlowCoordinator()
            try await processExpectingNewRootCoordinator(route: .roomDetails(roomID: "1"))
            roomFlowCoordinator.stateMachine.tryEvent(.presentReportRoomScreen)
        default:
            setupRoomFlowCoordinator(roomType: .invited(roomID: "InvitedRoomID"))
            try await processExpectingNewRootCoordinator(route: .room(roomID: "InvitedRoomID", via: []))
            roomFlowCoordinator.stateMachine.tryEvent(.presentDeclineAndBlockScreen(userID: "@bob:matrix.org"))
        }
        let sheet = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>.modalRefusesToBeClosedByACall(sheet) == (report == "message"),
                "only a message's report is kept over a call")
        let screen = sheet.rootCoordinator // Taken first: the replaced sheet's stack lets it go.
        let other = NavigationStackCoordinator()
        other.setRootCoordinator(BlankFormCoordinator())
        navigationStackCoordinator.setSheetCoordinator(other)
        
        switch screen {
        case let screen as ReportContentScreenCoordinator:
            try #require(Mirror(reflecting: screen).descendant("viewModel") as? ReportContentScreenViewModelProtocol).context.send(viewAction: .cancel)
        case let screen as ReportRoomScreenCoordinator:
            try #require(Mirror(reflecting: screen).descendant("viewModel") as? ReportRoomScreenViewModelProtocol).context.send(viewAction: .dismiss)
        case let screen as DeclineAndBlockScreenCoordinator:
            try #require(Mirror(reflecting: screen).descendant("viewModel") as? DeclineAndBlockScreenViewModelProtocol).context.send(viewAction: .dismiss)
        default:
            Issue.record("Not the \(report) report: \(String(describing: screen))")
        }
        try await Task.sleep(for: .milliseconds(50))
        
        #expect(navigationStackCoordinator.sheetCoordinator === other)
    }
    
    /// AGENT-PLATFORM (1.0.5): a flow that ends (left or banned) takes down the report it presented, at any level: a
    /// child flow's parent only drops it, and the form's buttons would do nothing. Report the room isn't kept from
    /// routes or calls; the flow still takes it down.
    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func aFlowThatEndsTakesItsReportWithIt(asChildFlow: Bool, reportsTheRoom: Bool) async throws {
        setupRoomFlowCoordinator(asChildFlow: asChildFlow)
        let route: AppRoute = reportsTheRoom ? .roomDetails(roomID: "1") : .room(roomID: "1", via: [])
        if asChildFlow {
            navigationStackCoordinator.setRootCoordinator(BlankFormCoordinator()) // the parent's
            try await process(route: .room(roomID: "1", via: []), expectedStackCount: 1)
            if reportsTheRoom {
                try await process(route: route, expectedStackCount: 2)
            }
        } else {
            try await processExpectingNewRootCoordinator(route: route)
        }
        roomFlowCoordinator.stateMachine.tryEvent(reportsTheRoom ? .presentReportRoomScreen : .presentReportContent(itemID: .randomEvent, senderID: "@bob:matrix.org"))
        let sheet = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        #expect(reportsTheRoom ? sheet.rootCoordinator is ReportRoomScreenCoordinator : sheet.rootCoordinator is ReportContentScreenCoordinator)
        
        roomFlowCoordinator.stateMachine.tryEvent(.dismissFlow) // As the room's membership turning `.left` or `.banned` does.
        #expect(navigationStackCoordinator.sheetCoordinator == nil, "the ended chat's report stayed")
    }
    
    /// AGENT-PLATFORM (1.0.5): an invite that becomes a joined space while Decline and block is open: the form goes
    /// with the room flow as it hands over to the space flow, rather than staying up with dead buttons.
    @Test
    func anInviteBecomingASpaceTakesDeclineAndBlockWithIt() async throws {
        setupRoomFlowCoordinator(roomType: .invited(roomID: "InvitedRoomID"))
        try await processExpectingNewRootCoordinator(route: .room(roomID: "InvitedRoomID", via: []))
        roomFlowCoordinator.stateMachine.tryEvent(.presentDeclineAndBlockScreen(userID: "@bob:matrix.org"))
        #expect(navigationStackCoordinator.sheetCoordinator != nil)
        
        let space = SpaceRoomListProxyMock(.init(spaceServiceRoom: SpaceServiceRoom.mock(isSpace: true)))
        roomFlowCoordinator.stateMachine.tryEvent(.joinedSpace, userInfo: RoomFlowCoordinator.EventUserInfo(animated: false, spaceRoomListProxy: space))
        #expect(navigationStackCoordinator.sheetCoordinator == nil, "the form stayed over the space")
    }
    
    @Test
    func aFlowThatEndsLeavesASheetThatIsntItsOwn() async throws {
        setupRoomFlowCoordinator()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        roomFlowCoordinator.stateMachine.tryEvent(.presentReportContent(itemID: .randomEvent, senderID: "@bob:matrix.org"))
        let other = NavigationStackCoordinator()
        other.setRootCoordinator(BlankFormCoordinator())
        navigationStackCoordinator.setSheetCoordinator(other)
        
        roomFlowCoordinator.stateMachine.tryEvent(.dismissFlow)
        #expect(navigationStackCoordinator.sheetCoordinator === other)
    }
    
    /// The review's reset, cancelled, takes down its own sheet only, over the chooser.
    @Test
    func theReviewsResetCancelClosesOnlyItsOwnSheet() async throws {
        setupRoomFlowCoordinator()
        let security = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .unverified, recoveryState: .enabled))
        userSession.sessionSecurityStatePublisher = security.asCurrentValuePublisher()
        try await processExpectingNewRootCoordinator(route: .room(roomID: "1", via: []))
        let room = try #require(navigationStackCoordinator.rootCoordinator as? RoomScreenCoordinator)
        room.showSpiralMovesPaused(.sessionNotVerified)
        let deferredReview = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        room.reviewSpiralMovesPausedForTesting()
        try await deferredReview.fulfill()
        let review = try #require(navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)
        let chooser = try #require(review.rootCoordinator as? IdentityConfirmationScreenCoordinator)
        let deferredReset = deferFulfillment(review.observe(\.sheetCoordinatorID)) { $0 != nil }
        chooser.resetForTesting()
        try await deferredReset.fulfill()
        let resetStack = try #require(review.sheetCoordinator) // Alive, so only its identity tells them apart.
        let roomFlow = try #require(roomFlowCoordinator)
        let resetFlow = try #require(Mirror(reflecting: roomFlow).descendant("spiralIdentityReview", "some", "resetFlow") as? EncryptionResetFlowCoordinator)
        let resetActions = try #require(Mirror(reflecting: resetFlow).descendant("actionsSubject") as? PassthroughSubject<EncryptionResetFlowCoordinatorAction, Never>)
        let other = NavigationStackCoordinator()
        other.setRootCoordinator(BlankFormCoordinator())
        review.setSheetCoordinator(other)
        
        resetActions.send(.cancel)
        
        #expect(review.sheetCoordinator === other)
        #expect(navigationStackCoordinator.sheetCoordinator === review)
        withExtendedLifetime(resetStack) { }
        withExtendedLifetime(security) { }
    }
    
    // MARK: - Private
    
    /// A flow whose details can open an own agent's row.
    private func setupAgentRowRoom(asChildFlow: Bool = false) throws {
        setupRoomFlowCoordinator(asChildFlow: asChildFlow, agentsRead: .agents(count: 1), hasAgentsStore: true)
        
        let roomProxy = JoinedRoomProxyMock(.init(id: "1"))
        clientProxy.roomForIdentifierClosure = { _ in .joined(roomProxy) }
    }
    
    /// Opens the agents sheet as the details' Agents row does.
    private func presentAgentToolsSheet() async throws {
        let previousSheetID = navigationStackCoordinator.sheetCoordinatorID
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil && $0 != previousSheetID }
        roomFlowCoordinator.stateMachine.tryEvent(.startAgentToolsFlow)
        try await deferred.fulfill()
    }
    
    /// Opens Usage as the details' row does.
    private func presentAgentRow(expectedStackCount: Int) async throws {
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == expectedStackCount }
        roomFlowCoordinator.stateMachine.tryEvent(.startAgentRowFlow(row: .usage, card: AgentProfileMock.assistant))
        try await deferred.fulfill()
        #expect(navigationStackCoordinator.stackCoordinators.last is AgentUsageScreenCoordinator)
    }
    
    /// A flow whose room can open its thread list.
    private func setupThreadListRoom() throws {
        setupRoomFlowCoordinator()
        
        let roomProxy = JoinedRoomProxyMock(.init(id: "1"))
        roomProxy.threadListServiceReturnValue = RoomThreadListServiceProxyMock(.init())
        clientProxy.roomForIdentifierClosure = { _ in .joined(roomProxy) }
    }
    
    /// Opens the list as the details' Threads row does.
    private func presentThreadList(expectedStackCount: Int) async throws {
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == expectedStackCount }
        roomFlowCoordinator.stateMachine.tryEvent(.presentThreadList)
        try await deferred.fulfill()
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomThreadListScreenCoordinator)
    }
    
    private func pop(expectedStackCount: Int) async throws {
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == expectedStackCount }
        navigationStackCoordinator.pop()
        try await deferred.fulfill()
    }
    
    /// Handles the route and waits for the navigation stack's root coordinator to be replaced,
    /// which happens asynchronously after the route has been handled.
    func processExpectingNewRootCoordinator(route: AppRoute) async throws {
        // Keep the previous coordinator alive while waiting, otherwise a newly presented
        // coordinator could be allocated at the same address and be mistaken for it below.
        let previousRootCoordinator = navigationStackCoordinator.rootCoordinator
        let previousRootCoordinatorID = previousRootCoordinator.map { ObjectIdentifier($0) }
        roomFlowCoordinator.handleAppRoute(route, animated: true)
        
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.rootCoordinatorID)) { $0 != nil && $0 != previousRootCoordinatorID }
        try await deferred.fulfill()
        
        withExtendedLifetime(previousRootCoordinator) { }
    }
    
    /// Handles the route and waits for the topmost coordinator on the stack to be replaced.
    private func processExpectingNewTopCoordinator(route: AppRoute) async throws {
        let previousTopCoordinator = navigationStackCoordinator.stackCoordinators.last
        let previousTopCoordinatorID = previousTopCoordinator.map { ObjectIdentifier($0) }
        roomFlowCoordinator.handleAppRoute(route, animated: true)
        
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.topCoordinatorID)) { $0 != nil && $0 != previousTopCoordinatorID }
        try await deferred.fulfill()
        
        withExtendedLifetime(previousTopCoordinator) { }
    }
    
    /// Handles the route and waits for a new sheet to be presented.
    private func processExpectingSheet(route: AppRoute) async throws {
        let previousSheetCoordinator = navigationStackCoordinator.sheetCoordinator
        let previousSheetCoordinatorID = previousSheetCoordinator.map { ObjectIdentifier($0) }
        roomFlowCoordinator.handleAppRoute(route, animated: true)
        
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil && $0 != previousSheetCoordinatorID }
        try await deferred.fulfill()
        
        withExtendedLifetime(previousSheetCoordinator) { }
    }
    
    /// Handles the route and waits for the navigation stack to reach the expected size.
    private func process(route: AppRoute, expectedStackCount: Int) async throws {
        roomFlowCoordinator.handleAppRoute(route, animated: true)
        
        let deferred = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == expectedStackCount }
        try await deferred.fulfill()
    }
    
    /// Handles a route that isn't expected to trigger any navigation.
    private func processNotExpectingNavigation(route: AppRoute) async throws {
        let currentStackCount = navigationStackCoordinator.stackCoordinators.count
        let deferred = deferFailure(navigationStackCoordinator.observe(\.stackCoordinators.count), timeout: .milliseconds(300)) { $0 != currentStackCount }
        
        roomFlowCoordinator.handleAppRoute(route, animated: true)
        try await deferred.fulfill()
    }
    
    /// Waits for the navigation stack to be emptied after the flow has been cleared.
    private func waitForStackToClear() async throws {
        let deferredRoot = deferFulfillment(navigationStackCoordinator.observe(\.rootCoordinatorID)) { $0 == nil }
        try await deferredRoot.fulfill()
        
        let deferredStack = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 0 }
        try await deferredStack.fulfill()
    }
    
    private func clearRoute(expectedActions: [RoomFlowCoordinatorAction]) async throws {
        try await processRouteOrClear(route: nil, expectedActions: expectedActions)
    }
    
    private func processRouteOrClear(route: AppRoute?, expectedActions: [RoomFlowCoordinatorAction]) async throws {
        guard !expectedActions.isEmpty else {
            return
        }
        
        var fulfillments = [DeferredFulfillment<RoomFlowCoordinatorAction>]()
        
        for expectedAction in expectedActions {
            fulfillments.append(deferFulfillment(roomFlowCoordinator.actions) { action in
                action == expectedAction
            })
        }
        
        if let route {
            roomFlowCoordinator.handleAppRoute(route, animated: true)
        } else {
            roomFlowCoordinator.clearRoute(animated: true)
        }
        
        for fulfillment in fulfillments {
            try await fulfillment.fulfill()
        }
    }
    
    // MARK: AGENT-PLATFORM (1.0.4): a catalogue with one agent and its DM
    
    private static let yoursThread = InteractivePostThreadItem(id: "$root", dmRoomID: "dm", madeForRoomName: "Room",
                                                               lastActivity: .now, title: "Poll", lastMessage: nil, replies: 1)
    
    /// A flow over room "1" whose one agent has the DM `dmID` ("dm", or "1" for a flow over the DM itself), where a
    /// thread's root sends. The agent's page can't be read, so its DM is the one on the device (`OwnAgentDM.roomToOpen`).
    @discardableResult
    func setupCatalogueWithAgentDM(dmID: String = "dm") -> JoinedRoomProxyMock {
        setupRoomFlowCoordinator(agentsRead: .agents(count: 1), hasAgentsStore: true)
        agentPlatformService?.fetchAgentReadModelAgentIDReturnValue = .failure(.serverError(status: 503))
        agentPlatformService?.fetchAgentRoomsAgentIDReturnValue = .success([])
        // AGENT-PLATFORM (1.0.5, large posts): a seed's code goes up as an encrypted file on the person's own server.
        clientProxy.userIDServerName = "spiral.md"
        clientProxy.uploadEncryptedMediaReturnValue = .success(EncryptedUpload(mxcUri: "mxc://spiral.md/wYxZvUtSrQpOnMlKjIhGfEdC",
                                                                               fileJson: Self.seedFileJSON))
        let dm = JoinedRoomProxyMock(.init(id: dmID, isDirect: true))
        dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .success("$root")
        dm.threadListServiceReturnValue = RoomThreadListServiceProxyMock(.init()) // «Yours» lists the DM's threads
        clientProxy.directRoomForUserIDReturnValue = .success(dmID)
        let roomForIdentifier = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            guard identifier == dmID else { return await roomForIdentifier?(identifier) }
            return .joined(dm)
        }
        return dm
    }
    
    /// An encrypted file as the upload answers it (the posts vectors' `seed_content` file), on `spiral.md`.
    private static let seedFileJSON = #"{"v":"v2","url":"mxc://spiral.md/wYxZvUtSrQpOnMlKjIhGfEdC","key":{"kty":"oct","alg":"A256CTR","ext":true,"k":"yMnKy8zNzs_Q0dLT1NXW19jZ2tvc3d7f4OHi4-Tl5uc","key_ops":["encrypt","decrypt"]},"iv":"8PHy8/T19vcAAAAAAAAAAA","hashes":{"sha256":"MFUx3MUOvKMc8dWzHp/HbtUfZrO23VoDDGU5rmUy+Xk"}}"#

    /// The agent's DM is the invite "!invite:spiral.md", not yet accepted: the client gives it, and the join screen shows it.
    func setupAgentDMInvite() {
        let invite = "!invite:spiral.md"
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(invite) }
        let roomForIdentifier = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            guard identifier == invite else { return await roomForIdentifier?(identifier) }
            return .invited(InvitedRoomProxyMock(.init(id: invite, name: "Assistant")))
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { roomID, _ in .success(RoomPreviewProxyMock.invited(roomID: roomID)) }
    }
    
    /// Fulfilled once the join screen is the top of the room's stack.
    func deferJoinScreen() -> DeferredFulfillment<Int> {
        deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { [navigationStackCoordinator] _ in
            navigationStackCoordinator?.stackCoordinators.last is JoinRoomScreenCoordinator
        }
    }
    
    /// Nothing went into the agent's DM, and no DM was made or joined.
    func expectNothingSentOrMade(into dm: JoinedRoomProxyMock) {
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0)
        #expect(!clientProxy.createRoomCalled)
        #expect(!clientProxy.joinRoomViaCalled)
    }
    
    /// AGENT-PLATFORM (1.0.4, SDK spiral.29): each toast's title, as it is shown.
    func recordToasts() -> PassthroughSubject<String, Never> {
        let toasts = PassthroughSubject<String, Never>()
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in
            if indicator.type == .toast {
                toasts.send(indicator.title)
            }
        }
        return toasts
    }
    
    /// What `observation` says of the DM each time a thread's timeline is built; the build itself fails.
    func recordThreadBuilds(_ observation: @escaping (JoinedRoomProxyProtocol) -> Bool) -> PassthroughSubject<Bool, Never> {
        let threadBuilt = PassthroughSubject<Bool, Never>()
        timelineControllerFactory.buildThreadTimelineControllerThreadRootEventIDInitialFocussedEventIDRoomProxyTimelineItemFactoryMediaProviderClosure = { _, _, roomProxy, _, _ in
            threadBuilt.send(observation(roomProxy))
            return .failure(.roomProxyError(.eventNotFound))
        }
        return threadBuilt
    }
    
    func openCatalogue() async throws -> InteractivePostCatalogScreenCoordinator {
        let deferredSheet = deferFulfillment(navigationStackCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try await processExpectingNewRootCoordinator(route: .catalogTemplate(templateID: "poll", roomID: "1"))
        try await deferredSheet.fulfill()
        return try #require((navigationStackCoordinator.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator as? InteractivePostCatalogScreenCoordinator)
    }
    
    static let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:spiral.md"])
    private static let loadingID = "\(RoomFlowCoordinator.self)-Loading"
    
    /// AGENT-PLATFORM (1.0.4): the room "1" a template publishes into, its sends answered by `send` with the count so far.
    private func setupTemplateRoom(send: @escaping (Int) -> Result<String, RoomProxyError>) -> JoinedRoomProxyMock {
        setupRoomFlowCoordinator()
        let room = JoinedRoomProxyMock(.init(id: "1", name: "Група"))
        room.loadOrFetchEventDetailsForReturnValue = .success(TimelineEventSDKMock())
        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDClosure = { [room] _, _, _ in
            send(room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount)
        }
        let roomForIdentifier = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            guard identifier == "1" else { return await roomForIdentifier?(identifier) }
            return .joined(room)
        }
        clientProxy.uploadEncryptedMediaReturnValue = .success(EncryptedUpload(mxcUri: "mxc://spiral.md/x",
                                                                               fileJson: #"{"url":"mxc://spiral.md/x","key":{"k":"secret"},"iv":"i","hashes":{"sha256":"h"},"v":"v2"}"#))
        return room
    }
    
    /// AGENT-PLATFORM (1.0.4): the fixture's poll with a manifest, so it publishes.
    private func catalogueTemplateWithManifest() async throws -> SpiralCatalogItem {
        let poll = try await catalogueTemplateWithSource()
        try #"{"app_id":"tpl-poll","runtime":"1","entry":"app.jsx","capabilities":[]}"#
            .write(to: userSettings.app.interactiveCatalogURL.appending(path: poll.manifest), atomically: true, encoding: .utf8)
        return poll
    }
    
    /// AGENT-PLATFORM (1.0.4): the resolve sheet once it is on `stack`.
    func resolveSheet(on stack: NavigationStackCoordinator) async throws -> ResolveVerifiedUserSendFailureScreenCoordinator {
        for _ in 0..<500 where !(stack.sheetCoordinator is ResolveVerifiedUserSendFailureScreenCoordinator) {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(stack.sheetCoordinator as? ResolveVerifiedUserSendFailureScreenCoordinator)
    }
    
    /// AGENT-PLATFORM (1.0.4): every indicator shown and taken down, in order, with sends a test adds; and the toasts.
    @discardableResult
    private func recordIndicators(into log: IndicatorLog = IndicatorLog()) -> IndicatorLog {
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in
            log.events.append("show:\(indicator.id)")
            if indicator.type == .toast {
                log.toastTitles.append(indicator.title)
                log.toasts.send(indicator.title)
                if indicator.waitsWhileCovered { log.waitingToastTitles.append(indicator.title) }
            }
        }
        userIndicatorController.retractIndicatorWithIdClosure = { id in
            log.events.append("hide:\(id)")
        }
        return log
    }
    
    /// The fixture's poll, with the source a thread starts from.
    func catalogueTemplateWithSource(_ source: String = "export default function App() { return null }") async throws -> SpiralCatalogItem {
        let catalogURL = userSettings.app.interactiveCatalogURL
        try FileManager.default.createDirectory(at: catalogURL.appending(path: "poll"), withIntermediateDirectories: true)
        try source.write(to: catalogURL.appending(path: "poll/app.jsx"), atomically: true, encoding: .utf8)
        guard case .template(let poll) = await SpiralAppCatalog.resolve("poll", from: catalogURL) else {
            throw CatalogueFixtureError.noTemplate
        }
        return poll
    }
    
    private func setupRoomFlowCoordinator(asChildFlow: Bool = false, roomType: RoomType? = nil, agentsRead: AgentsRead = .noPlatform, hasAgentsStore: Bool = false) {
        cancellables.removeAll()
        clientProxy = ClientProxyMock(.init(userID: "hi@bob",
                                            roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(.mockRooms))),
                                            spaceServiceConfiguration: .populated))
        timelineControllerFactory = TimelineControllerFactoryMock(.init())
        
        clientProxy.roomPreviewForIdentifierViaClosure = { [roomType] roomID, _ in
            switch roomType {
            case .invited:
                return .success(RoomPreviewProxyMock.invited(roomID: roomID))
            default:
                fatalError("Something isn't set up right")
            }
        }
        
        userIndicatorController = UserIndicatorControllerMock()
        let navigationSplitCoordinator = NavigationSplitCoordinator(placeholderCoordinator: PlaceholderScreenCoordinator(hideBrandChrome: false))
        navigationStackCoordinator = NavigationStackCoordinator()
        navigationSplitCoordinator.setDetailCoordinator(navigationStackCoordinator)
        
        let roomID = switch roomType {
        case .invited(let roomID):
            roomID
        default:
            "1"
        }
        
        let userSession = UserSessionMock(.init(clientProxy: clientProxy, userSettings: userSettings))
        self.userSession = userSession
        if let read = agentsRead.result { // AGENT-PLATFORM (decisions 111, 129)
            let agentPlatformService = AgentPlatformServiceMock()
            self.agentPlatformService = agentPlatformService
            agentPlatformService.listMyPersonalAgentsReturnValue = read
            agentPlatformService.fetchRoomToolsRoomIDReturnValue = .success(.init(roomID: roomID, agents: [])) // the room screen's tools banner
            userSession.agentPlatformService = agentPlatformService
            if hasAgentsStore { // AGENT-PLATFORM (Brief 0083, question 359)
                agentPlatformService.fetchAgentUsageAgentIDReturnValue = .failure(.serverError(status: 503))
                userSession.agentsStore = AgentsStore.standalone(service: agentPlatformService)
            }
        }
        
        let flowParameters = CommonFlowParameters(userSession: userSession,
                                                  availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  callKitService: CallKitServiceMock(.init()),
                                                  timelineControllerFactory: timelineControllerFactory,
                                                  emojiProvider: EmojiProvider(userSettings: userSettings),
                                                  linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                                  appMediator: AppMediatorMock(.init()),
                                                  analytics: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  stateMachineFactory: StateMachineFactory(),
                                                  signOutDeletedAccount: { _ in }) // AGENT-PLATFORM (1.0.4 R1)
        
        roomFlowCoordinator = RoomFlowCoordinator(roomID: roomID,
                                                  isChildFlow: asChildFlow,
                                                  navigationStackCoordinator: navigationStackCoordinator,
                                                  flowParameters: flowParameters)
    }
}

private enum RoomType {
    case invited(roomID: String)
}

/// AGENT-PLATFORM (decision 129): what reading the person's agents gives.
enum AgentsRead: CustomTestStringConvertible {
    case agents(count: Int, status: MyPersonalAgentsView.ProvisioningStatus = .ready)
    case failure
    /// No agent platform in this session at all.
    case noPlatform
    
    var result: Result<MyPersonalAgentsView, AgentPlatformError>? {
        switch self {
        case .agents(let count, let status):
            let agents = (0..<count).map {
                PersonalAgentSummary(id: "a\($0)", matrixUserID: "@assistant-a\($0):spiral.md", displayName: "A\($0)",
                                     avatarMXC: nil, visibility: "private", lifecycleState: "active")
            }
            return .success(.init(agents: agents, provisioningStatus: status))
        case .failure:
            return .failure(.transport(underlying: URLError(.notConnectedToInternet)))
        case .noPlatform:
            return nil
        }
    }
    
    var testDescription: String {
        switch self {
        case .agents(let count, let status): "\(count) agents, \(status)"
        case .failure: "the agents read failed"
        case .noPlatform: "no agent platform"
        }
    }
}

/// AGENT-PLATFORM (1.0.4)
private enum CatalogueFixtureError: Error {
    case noTemplate
}

/// AGENT-PLATFORM (1.0.4): what the screen showed, in order.
@MainActor
private final class IndicatorLog {
    var events: [String] = []
    var toastTitles: [String] = []
    var waitingToastTitles: [String] = []
    let toasts = PassthroughSubject<String, Never>()
}

