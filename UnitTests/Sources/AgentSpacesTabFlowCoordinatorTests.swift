//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: the Agents tab's transition table, every state × event.
// An unrouted event is a `fatalError`, so the table is the crash surface:
// the step B review found the agent's flow ending under the bell hub
// (archive, or the agent popped on iPhone) with no route for `.deselectAgent`.
//

import Combine
@testable import Spiral
import Testing

@MainActor
struct AgentSpacesTabFlowCoordinatorTests {
    typealias State = AgentSpacesTabFlowCoordinator.State
    typealias Event = AgentSpacesTabFlowCoordinator.Event

    static let states: [State] = [.initial,
                                  .agentSpacesScreen(selectedAgentID: nil),
                                  .agentSpacesScreen(selectedAgentID: "agent"),
                                  .createCompanyFlow(selectedAgentID: nil),
                                  .createCompanyFlow(selectedAgentID: "agent"),
                                  .notificationsHub(selectedAgentID: nil),
                                  .notificationsHub(selectedAgentID: "agent")]

    static let events: [Event] = [.start, .selectAgent, .deselectAgent,
                                  .startCreateCompanyFlow, .dismissedCreateCompanyFlow,
                                  .openNotificationsHub, .popNotificationsHub]

    private func next(_ state: State, _ event: Event) -> State? {
        AgentSpacesTabFlowCoordinator.nextState(from: state, on: event, selectedAgentID: event == .selectAgent ? "other" : nil)
    }

    @Test
    func deselectFromTheHubKeepsTheHubAndClearsTheSelection() {
        #expect(next(.notificationsHub(selectedAgentID: "agent"), .deselectAgent) == .notificationsHub(selectedAgentID: nil))
        #expect(next(.notificationsHub(selectedAgentID: "agent"), .deselectAgent).flatMap { next($0, .popNotificationsHub) }
            == .agentSpacesScreen(selectedAgentID: nil))
    }

    @Test
    func deselectIsRoutedFromEveryStartedState() {
        for state in Self.states where state != .initial {
            let result = next(state, .deselectAgent)
            #expect(result != nil, "No route for .deselectAgent from \(state)")
            switch result {
            case .agentSpacesScreen(let selected), .createCompanyFlow(let selected), .notificationsHub(let selected):
                #expect(selected == nil)
            case .initial, .none:
                Issue.record("Deselect from \(state) went to \(String(describing: result))")
            }
        }
    }

    @Test
    func createCompanyKeepsTheOpenAgent() {
        // iPad: the agent beside the sheet stays open, so its later archive
        // still has a selection to clear.
        let afterSheet = next(.agentSpacesScreen(selectedAgentID: "agent"), .startCreateCompanyFlow)
        #expect(afterSheet == .createCompanyFlow(selectedAgentID: "agent"))
        #expect(afterSheet.flatMap { next($0, .dismissedCreateCompanyFlow) } == .agentSpacesScreen(selectedAgentID: "agent"))
    }

    @Test
    func everyStateAndEvent() {
        let routed: [State: [Event: State]] = [
            .initial: [.start: .agentSpacesScreen(selectedAgentID: nil)],
            .agentSpacesScreen(selectedAgentID: nil): [.selectAgent: .agentSpacesScreen(selectedAgentID: "other"),
                                                       .deselectAgent: .agentSpacesScreen(selectedAgentID: nil),
                                                       .startCreateCompanyFlow: .createCompanyFlow(selectedAgentID: nil),
                                                       .openNotificationsHub: .notificationsHub(selectedAgentID: nil)],
            .agentSpacesScreen(selectedAgentID: "agent"): [.selectAgent: .agentSpacesScreen(selectedAgentID: "other"),
                                                           .deselectAgent: .agentSpacesScreen(selectedAgentID: nil),
                                                           .startCreateCompanyFlow: .createCompanyFlow(selectedAgentID: "agent"),
                                                           .openNotificationsHub: .notificationsHub(selectedAgentID: "agent")],
            .createCompanyFlow(selectedAgentID: nil): [.deselectAgent: .createCompanyFlow(selectedAgentID: nil),
                                                       .dismissedCreateCompanyFlow: .agentSpacesScreen(selectedAgentID: nil)],
            .createCompanyFlow(selectedAgentID: "agent"): [.deselectAgent: .createCompanyFlow(selectedAgentID: nil),
                                                           .dismissedCreateCompanyFlow: .agentSpacesScreen(selectedAgentID: "agent")],
            .notificationsHub(selectedAgentID: nil): [.deselectAgent: .notificationsHub(selectedAgentID: nil),
                                                      .popNotificationsHub: .agentSpacesScreen(selectedAgentID: nil)],
            .notificationsHub(selectedAgentID: "agent"): [.deselectAgent: .notificationsHub(selectedAgentID: nil),
                                                          .popNotificationsHub: .agentSpacesScreen(selectedAgentID: "agent")]
        ]

        for state in Self.states {
            for event in Self.events {
                #expect(next(state, event) == routed[state]?[event], "\(state) × \(event)")
            }
        }
    }
}

/// An agent's own flow: an activity row's chat opens on the agent's stack.
@MainActor
struct AgentFlowCoordinatorTests {
    private static let card = AgentSpaceAgentCard(agentID: "agent-1", matrixUserID: "@assistant-owner:spiral.md",
                                                  displayName: "Assistant", avatarMXC: nil, kind: "personal_assistant",
                                                  visibility: "public", lifecycleState: "active", roomCount: 1, activeToolCount: 0)

    /// The chat is pushed over the agent's screens, so back returns to them
    /// and the owner stays on the Agents tab.
    @Test
    func anActivityRowsChatOpensOnTheAgentsStack() async throws {
        let navigationStackCoordinator = NavigationStackCoordinator()
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator)
        var actions: [AgentFlowCoordinatorAction] = []
        let cancellable = flowCoordinator.actionsPublisher.sink { actions.append($0) }
        defer { cancellable.cancel() }
        
        flowCoordinator.start(animated: false)
        #expect(navigationStackCoordinator.rootCoordinator is AgentDetailScreenCoordinator)
        
        flowCoordinator.openRoom(roomID: "1")
        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        try await pushed.fulfill()
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomScreenCoordinator)
        #expect(navigationStackCoordinator.rootCoordinator is AgentDetailScreenCoordinator)
        #expect(actions.isEmpty)
    }

    /// 1.0.4 (defect #30's remainder): a chat opened in the Agents tab, on the detail stack of the tab's split as
    /// `AgentSpacesTabFlowCoordinator` gives it, isn't in front of you while another tab is selected.
    @Test
    func aChatInTheAgentsTabIsCoveredWhileAnotherTabIsSelected() async throws {
        enum Tab { case agents, feed }
        let tabs = NavigationTabCoordinator<Tab>()
        let split = NavigationSplitCoordinator(placeholderCoordinator: PlaceholderScreenCoordinator(hideBrandChrome: false))
        tabs.setTabs([.init(coordinator: split, details: .init(tag: .agents, title: "Agents", icon: \.chat, selectedIcon: \.chatSolid)),
                      .init(coordinator: PlaceholderScreenCoordinator(hideBrandChrome: false),
                            details: .init(tag: .feed, title: "Feed", icon: \.help, selectedIcon: \.helpSolid))])
        split.isShowing = { [weak tabs] in tabs?.isShowingTab(.agents) ?? false } // as `UserSessionFlowCoordinator` does
        let navigationStackCoordinator = NavigationStackCoordinator(navigationSplitCoordinator: split)
        split.setDetailCoordinator(navigationStackCoordinator)
        let (flow, room) = try await openRoom(on: navigationStackCoordinator)
        #expect(room.isChatOnTop)

        tabs.selectedTab = .feed
        try await Self.eventually { !room.isChatOnTop }
        tabs.selectedTab = .agents
        try await Self.eventually { room.isChatOnTop }
        withExtendedLifetime((tabs, flow)) { }
    }

    /// A chat in no split, as one in a detached window is, stays in front of you whatever the main window's tabs do.
    @Test
    func aChatInNoSplitStaysOnTopWhileTheTabsChange() async throws {
        enum Tab { case chats, feed }
        let tabs = NavigationTabCoordinator<Tab>()
        let split = NavigationSplitCoordinator(placeholderCoordinator: PlaceholderScreenCoordinator(hideBrandChrome: false))
        tabs.setTabs([.init(coordinator: split, details: .init(tag: .chats, title: "Chats", icon: \.chat, selectedIcon: \.chatSolid)),
                      .init(coordinator: PlaceholderScreenCoordinator(hideBrandChrome: false),
                            details: .init(tag: .feed, title: "Feed", icon: \.help, selectedIcon: \.helpSolid))])
        split.isShowing = { [weak tabs] in tabs?.isShowingTab(.chats) ?? false }
        let (flow, room) = try await openRoom(on: NavigationStackCoordinator())

        tabs.selectedTab = .feed
        tabs.setOverlayCoordinator(PlaceholderScreenCoordinator(hideBrandChrome: false))
        try await Task.sleep(for: .milliseconds(100))
        #expect(room.isChatOnTop, "the main window's tab and call don't cover another window")
        withExtendedLifetime((tabs, flow)) { }
    }

    /// An activity row's chat, pushed by the agent's flow on `navigationStackCoordinator`. The flow holds the room's
    /// flow, so the caller keeps it.
    private func openRoom(on navigationStackCoordinator: NavigationStackCoordinator) async throws -> (AgentFlowCoordinator, RoomScreenCoordinator) {
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator)
        flowCoordinator.start(animated: false)
        flowCoordinator.openRoom(roomID: "1")
        try await Self.eventually { navigationStackCoordinator.stackCoordinators.last is RoomScreenCoordinator }
        return try (flowCoordinator, #require(navigationStackCoordinator.stackCoordinators.last as? RoomScreenCoordinator))
    }

    private static func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition(), sourceLocation: sourceLocation)
    }

    /// «Open chat» of the agent in a chat that isn't the one the flow came from opens it on the agent's stack.
    @Test
    func openChatOfAnotherChatOpensItOnTheAgentsStack() async throws {
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator) { roomID in
            asked.append(roomID)
            return false
        }
        flowCoordinator.start(animated: false)
        
        flowCoordinator.openChat(roomID: "1")
        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        try await pushed.fulfill()
        
        #expect(asked == ["1"])
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomScreenCoordinator)
    }
    
    /// A second tap on a room that is still opening doesn't start a second flow.
    @Test
    func aSecondTapOnAChatThatIsOpeningPushesItOnce() async throws {
        let navigationStackCoordinator = NavigationStackCoordinator()
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator)
        flowCoordinator.start(animated: false)
        
        flowCoordinator.openRoom(roomID: "1")
        flowCoordinator.openRoom(roomID: "1")
        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        try await pushed.fulfill()
        
        let pushedAgain = deferFailure(navigationStackCoordinator.observe(\.stackCoordinators.count), timeout: .seconds(1)) { $0 != 1 }
        try await pushedAgain.fulfill()
        #expect(navigationStackCoordinator.stackCoordinators.count == 1)
    }
    
    /// «Open chat» of the chat the flow came from returns to that chat, and doesn't stack a second copy of it.
    @Test
    func openChatOfTheOriginChatLeavesItToItsOwnFlow() async throws {
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator) { roomID in
            asked.append(roomID)
            return true
        }
        flowCoordinator.start(animated: false)
        
        flowCoordinator.openChat(roomID: "1")
        let notPushed = deferFailure(navigationStackCoordinator.observe(\.stackCoordinators.count), timeout: .seconds(1)) { $0 != 0 }
        try await notPushed.fulfill()
        
        #expect(asked == ["1"])
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
    }
    
    // MARK: Message on a pushed agent's screen (AGENT-PLATFORM, 1.0.4 defect 5)
    
    /// The agent's DM invite is still pending (the person hasn't tapped Start): Message on the agent's screen pushed
    /// from a chat's page opens that invite on the join screen, where it did nothing; it never makes a second room, and
    /// joins nothing — the person accepts the invite there (ADR-0017).
    @Test
    func messageOnAPushedAgentOpensItsPendingInviteOnTheJoinScreen() async throws {
        let clientProxy = Self.makeClientProxy()
        let inviteID = "!invite:spiral.md"
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(inviteID)
        clientProxy.roomForIdentifierClosure = { roomID in
            .invited(InvitedRoomProxyMock(.init(id: roomID, name: "Anna Sampleton · assistant")))
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { roomID, _ in .success(RoomPreviewProxyMock.invited(roomID: roomID)) }
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy) { roomID in
            asked.append(roomID)
            return false
        }
        
        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        try await pushed.fulfill()
        
        #expect(asked == [inviteID])
        #expect(navigationStackCoordinator.stackCoordinators.last is JoinRoomScreenCoordinator)
        #expect(clientProxy.directRoomOrPendingInviteForUserIDReceivedUserID == Self.card.matrixUserID)
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!clientProxy.joinRoomAliasCalled)
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// Two quick taps on Message: the chat opens once.
    @Test
    func aSecondTapOnMessageOnAPushedAgentOpensTheChatOnce() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomForUserIDReturnValue = .success("1")
        let navigationStackCoordinator = NavigationStackCoordinator()
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy) { _ in false }
        
        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        flowCoordinator.openDM()
        try await pushed.fulfill()
        
        let pushedAgain = deferFailure(navigationStackCoordinator.observe(\.stackCoordinators.count), timeout: .seconds(1)) { $0 != 1 }
        try await pushedAgain.fulfill()
        #expect(navigationStackCoordinator.stackCoordinators.count == 1)
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// The SDK couldn't look the DM up: the person is told, and nothing opens.
    @Test
    func messageOnAPushedAgentWhoseDMLookupFailsShowsAnError() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        let userIndicatorController = UserIndicatorControllerMock()
        let navigationStackCoordinator = NavigationStackCoordinator()
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  userIndicatorController: userIndicatorController) { _ in false }
        
        let notPushed = deferFailure(navigationStackCoordinator.observe(\.stackCoordinators.count), timeout: .seconds(1)) { $0 != 0 }
        flowCoordinator.openDM()
        try await notPushed.fulfill()
        
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.filter { $0 == UntranslatedL10n.screenFeedAuthorChatFailed }.count == 1, "the person is told why nothing opened")
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// While the owner DM reaches the person, a pending invite from the agent opens before another DM the person
    /// joined, as on the agent's profile and on Android (the coordinator, 2026-11-30).
    @Test
    func messageOnAPushedAgentOpensAPendingInviteFromItBeforeAnotherJoinedDM() async throws {
        let clientProxy = Self.makeClientProxy()
        let inviteID = "!invite:spiral.md"
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2") // another DM with the agent, joined
        let inviter = RoomMemberProxyMock(with: .init(userID: Self.card.matrixUserID, membership: .join))
        clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: inviteID, name: "Anna", joinRequestType: .invite(inviter: inviter), isDirect: true,
                  isJoined: false, membership: .invited)
        ])))
        clientProxy.roomForIdentifierClosure = { roomID in
            .invited(InvitedRoomProxyMock(.init(id: roomID, name: "Anna Sampleton · assistant")))
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { roomID, _ in .success(RoomPreviewProxyMock.invited(roomID: roomID)) }
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, service: service)
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  service: service, agentsStore: store) { roomID in
            asked.append(roomID)
            return false
        }
        
        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        try await pushed.fulfill()
        
        #expect(asked == [inviteID], "the joined DM doesn't open")
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// The joined DM opens as before.
    @Test
    func messageOnAPushedAgentOpensItsJoinedDM() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomForUserIDReturnValue = .success("1")
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy) { roomID in
            asked.append(roomID)
            return false
        }
        
        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        try await pushed.fulfill()
        
        #expect(asked == ["1"])
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// The person's own agent with no DM and no invite: they left or declined it, which is when its screen shows the
    /// owner-left banner. Message there, on a screen pushed from a chat's Settings, takes the Agents tab's one re-invite:
    /// the platform invites the person back, the room it answers opens on this stack, and the agent's screen reads the
    /// DM reachable at once, so the banner goes. The app makes no room: the backend keeps one owner DM, and a room the
    /// app made would be a plain DM that gets none of the agent's notices.
    @Test
    func messageOnAPushedAgentWithNoChatInvitesThePersonBackAndOpensIt() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        clientProxy.createRoomReturnValue = .success("2")
        let service = Self.makeService()
        service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "1", membership: .join))
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: false, service: service)
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  service: service, agentsStore: store) { roomID in
            asked.append(roomID)
            return false
        }
        
        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        try await pushed.fulfill()
        
        #expect(service.inviteOwnerToAgentDMAgentIDReceivedInvocations == [Self.card.agentID])
        #expect(asked == ["1"], "the answered room opens here, or goes back to the chat this flow started in")
        #expect(clientProxy.roomsToAwait.contains("1"), "the room's lookup waits for the sync")
        #expect(store.value(.agent(agentID: Self.card.agentID))?.agent?.readModel.ownerDMReachable == true, "the banner goes at once")
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// A re-invite that failed opens nothing and changes nothing the banner says; the person gets the toast the Agents
    /// tab's Message gives for that failure.
    @Test(arguments: [(AgentPlatformError.serverError(status: 503), UntranslatedL10n.screenFeedAuthorChatFailed),
                      (.agentPaused, UntranslatedL10n.screenFeedAuthorChatAgentPaused),
                      (.rateLimited, UntranslatedL10n.screenFeedAuthorChatRateLimited),
                      (.homeserverRefused, UntranslatedL10n.screenFeedAuthorChatSetupFailed)])
    func messageOnAPushedAgentWhoseReinviteFailsSaysWhyAndOpensNothing(error: AgentPlatformError, toast: String) async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        let service = Self.makeService()
        service.inviteOwnerToAgentDMAgentIDReturnValue = .failure(error)
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: false, service: service)
        let userIndicatorController = UserIndicatorControllerMock()
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  userIndicatorController: userIndicatorController,
                                                  service: service, agentsStore: store) { roomID in
            asked.append(roomID)
            return false
        }
        
        let titles = PassthroughSubject<String, Never>()
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in titles.send(indicator.title) }
        let toastShown = deferFulfillment(titles) { $0 == toast }
        flowCoordinator.openDM()
        try await toastShown.fulfill()
        
        #expect(service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(asked.isEmpty)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        #expect(store.value(.agent(agentID: Self.card.agentID))?.agent?.readModel.ownerDMReachable == false, "the banner stays")
        #expect(!clientProxy.createRoomCalled)
    }

    // MARK: Message always re-invites while the owner DM can't reach the person (operator 2026-11-30, «Завжди повторно запрошувати»)

    /// The person left their assistant's DM but shares another DM with it, made elsewhere, which Message used to open,
    /// so the banner stayed. While the screen reads the owner DM unreachable, Message invites the person back and opens
    /// the room the platform answers; the other DM never opens, and the banner goes.
    @Test
    func messageOnAPushedAgentWhoseDMIsUnreachableReinvitesAndNeverOpensAnotherDM() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2") // another DM with the agent
        let service = Self.makeService()
        service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "1", membership: .join))
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: false, service: service)
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  service: service, agentsStore: store) { roomID in
            asked.append(roomID)
            return false
        }

        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        try await pushed.fulfill()

        #expect(service.inviteOwnerToAgentDMAgentIDReceivedInvocations == [Self.card.agentID])
        #expect(asked == ["1"], "only the room the platform answered opens")
        #expect(store.value(.agent(agentID: Self.card.agentID))?.agent?.readModel.ownerDMReachable == true, "the banner goes")
        #expect(!clientProxy.createRoomCalled)
    }

    /// While the owner DM reaches the person, Message opens the agent's DM as before and asks the platform nothing.
    @Test
    func messageOnAPushedAgentWhoseDMIsReachableOpensItAsBefore() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("1")
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, service: service)
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  service: service, agentsStore: store) { roomID in
            asked.append(roomID)
            return false
        }

        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        try await pushed.fulfill()

        #expect(asked == ["1"])
        #expect(clientProxy.directRoomOrPendingInviteForUserIDReceivedUserID == Self.card.matrixUserID)
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!clientProxy.createRoomCalled)
    }

    /// The re-invite failed while another DM with the agent exists: that DM still doesn't open, the person gets the
    /// usual toast, and the banner stays.
    @Test(arguments: [(AgentPlatformError.serverError(status: 503), UntranslatedL10n.screenFeedAuthorChatFailed),
                      (.homeserverRefused, UntranslatedL10n.screenFeedAuthorChatSetupFailed)])
    func messageOnAPushedAgentWhoseReinviteFailsWhileAnotherDMExistsOpensNothing(error: AgentPlatformError, toast: String) async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2") // another DM with the agent
        let service = Self.makeService()
        service.inviteOwnerToAgentDMAgentIDReturnValue = .failure(error)
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: false, service: service)
        let userIndicatorController = UserIndicatorControllerMock()
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  userIndicatorController: userIndicatorController,
                                                  service: service, agentsStore: store) { roomID in
            asked.append(roomID)
            return false
        }

        let titles = PassthroughSubject<String, Never>()
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in titles.send(indicator.title) }
        let toastShown = deferFulfillment(titles) { $0 == toast }
        flowCoordinator.openDM()
        try await toastShown.fulfill()

        #expect(service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(asked.isEmpty, "the other DM doesn't open")
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
        #expect(store.value(.agent(agentID: Self.card.agentID))?.agent?.readModel.ownerDMReachable == false, "the banner stays")
        #expect(!clientProxy.createRoomCalled)
    }

    /// Two quick taps on Message while the platform answers the first: the person is invited once.
    @Test
    func aSecondTapOnMessageOnAPushedAgentInvitesThePersonOnce() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        let service = Self.makeService()
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        service.inviteOwnerToAgentDMAgentIDClosure = { _ in
            for await _ in answers {
                break
            }
            return .success(OwnerDMInvite(roomID: "1", membership: .join))
        }
        let navigationStackCoordinator = NavigationStackCoordinator()
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy, service: service) { _ in false }
        
        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        flowCoordinator.openDM()
        answer.yield()
        answer.finish()
        try await pushed.fulfill()
        
        #expect(service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
    }
    
    /// The flow went (a sign-out, or its stack) while the platform answered Message's re-invite: nothing is shown and
    /// nothing written into the session after it, whatever the platform answers.
    @Test(arguments: [true, false])
    func aPushedAgentsReinviteEndsWithItsFlow(succeeds: Bool) async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: false, service: service)
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        let asked = PassthroughSubject<Void, Never>()
        service.inviteOwnerToAgentDMAgentIDClosure = { _ in
            asked.send(())
            for await _ in answers {
                break
            }
            return succeeds ? .success(OwnerDMInvite(roomID: "1", membership: .join)) : .failure(.serverError(status: 503))
        }
        let userIndicatorController = UserIndicatorControllerMock()
        let retracted = PassthroughSubject<String, Never>()
        userIndicatorController.retractIndicatorWithIdClosure = { retracted.send($0) }
        let navigationStackCoordinator = NavigationStackCoordinator()
        var flowCoordinator: AgentFlowCoordinator? = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                                         pushedRow: .settings, clientProxy: clientProxy,
                                                                         userIndicatorController: userIndicatorController,
                                                                         service: service, agentsStore: store) { _ in false }
        weak var flowGone = flowCoordinator
        
        let onItsWay = deferFulfillment(asked) { _ in true }
        flowCoordinator?.openDM()
        try await onItsWay.fulfill()
        let ended = deferFulfillment(retracted) { _ in true }
        flowCoordinator = nil
        #expect(flowGone == nil)
        answer.yield()
        answer.finish()
        try await ended.fulfill()
        
        #expect(userIndicatorController.submitIndicatorDelayCallsCount == 1, "only the loading indicator, no toast")
        let loading = userIndicatorController.submitIndicatorDelayReceivedInvocations.first
        #expect(loading?.delay == OwnAgentDM.loadingDelay, "a quick answer shows no spinner")
        #expect(loading?.indicator.interactiveDismissDisabled == true, "it isn't swiped away while the chat is on its way")
        #expect(!clientProxy.roomsToAwait.contains("1"))
        #expect(store.value(.agent(agentID: Self.card.agentID))?.agent?.readModel.ownerDMReachable == false)
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty)
    }
    
    /// The platform doesn't answer the re-invite within Message's deadline on a pushed agent's page: the person is told
    /// the chat couldn't open, and its answer after all opens nothing, though the banner goes.
    @Test
    func messageOnAPushedAgentWhoseDeadlineRunsOutOpensNothingLater() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: false, service: service)
        let invite = RequestGate()
        service.inviteOwnerToAgentDMAgentIDClosure = { _ in
            await invite.wait()
            return .success(OwnerDMInvite(roomID: "1", membership: .join))
        }
        let userIndicatorController = UserIndicatorControllerMock()
        let titles = PassthroughSubject<String, Never>()
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in titles.send(indicator.title) }
        let navigationStackCoordinator = NavigationStackCoordinator()
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  userIndicatorController: userIndicatorController,
                                                  service: service, agentsStore: store) { _ in false }
        flowCoordinator.messageDeadline = .seconds(1)
        let agentPage = AgentsResource.agent(agentID: Self.card.agentID)
        let told = deferFulfillment(titles) { $0 == UntranslatedL10n.screenFeedAuthorChatFailed }
        
        flowCoordinator.openDM()
        try await told.fulfill()
        invite.open()
        for _ in 0..<1000 where store.value(agentPage)?.agent?.readModel.ownerDMReachable != true {
            try await Task.sleep(for: .milliseconds(5))
        }
        
        #expect(store.value(agentPage)?.agent?.readModel.ownerDMReachable == true, "the banner goes")
        #expect(navigationStackCoordinator.stackCoordinators.isEmpty, "nothing opens")
        #expect(!clientProxy.roomsToAwait.contains("1"))
        #expect(service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
    }
    
    // MARK: Message opens the owner DM itself while it is reachable (operator 2026-11-30, «Завжди власний DM»)

    private static let ownerDM = "!owner-dm:spiral.md"

    /// The page reads the owner DM reachable and names its room, which the person joined. That room opens, not another
    /// DM with the agent the person joined, nor a pending invite from it, and the platform is asked nothing.
    @Test
    func messageOnAPushedAgentOpensTheOwnerDMThePageNamesBeforeAnotherDM() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2") // another DM with the agent, joined
        let inviter = RoomMemberProxyMock(with: .init(userID: Self.card.matrixUserID, membership: .join))
        clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: "!other-invite:spiral.md", name: "Anna", joinRequestType: .invite(inviter: inviter), isDirect: true,
                  isJoined: false, membership: .invited),
            .mock(id: Self.ownerDM, name: "Anna", isDirect: true)
        ])))
        clientProxy.roomForIdentifierClosure = { roomID in
            .joined(JoinedRoomProxyMock(.init(id: roomID, name: "Anna Sampleton · assistant")))
        }
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: Self.ownerDM, service: service)
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  service: service, agentsStore: store) { roomID in
            asked.append(roomID)
            return false
        }

        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        try await pushed.fulfill()

        #expect(asked == [Self.ownerDM], "neither the other DM nor its invite opens")
        #expect(navigationStackCoordinator.stackCoordinators.last is RoomScreenCoordinator)
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!clientProxy.createRoomCalled)
    }

    /// The owner DM the page names is a pending invite on the device: it opens on the join screen, where the person
    /// accepts it; nothing joins for them (ADR-0017), and neither another invite from the agent nor the other DM with it
    /// opens.
    @Test
    func messageOnAPushedAgentOpensTheOwnerDMsPendingInviteOnTheJoinScreen() async throws {
        let clientProxy = Self.makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2") // another DM with the agent, joined
        let inviter = RoomMemberProxyMock(with: .init(userID: Self.card.matrixUserID, membership: .join))
        clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: "!other-invite:spiral.md", name: "Anna", joinRequestType: .invite(inviter: inviter), isDirect: true,
                  isJoined: false, membership: .invited),
            .mock(id: Self.ownerDM, name: "Anna", joinRequestType: .invite(inviter: inviter), isDirect: true,
                  isJoined: false, membership: .invited)
        ])))
        clientProxy.roomForIdentifierClosure = { roomID in
            .invited(InvitedRoomProxyMock(.init(id: roomID, name: "Anna Sampleton · assistant")))
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { roomID, _ in .success(RoomPreviewProxyMock.invited(roomID: roomID)) }
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: Self.ownerDM, service: service)
        let navigationStackCoordinator = NavigationStackCoordinator()
        var asked: [String] = []
        let flowCoordinator = makeFlowCoordinator(navigationStackCoordinator: navigationStackCoordinator,
                                                  pushedRow: .settings, clientProxy: clientProxy,
                                                  service: service, agentsStore: store) { roomID in
            asked.append(roomID)
            return false
        }

        let pushed = deferFulfillment(navigationStackCoordinator.observe(\.stackCoordinators.count)) { $0 == 1 }
        flowCoordinator.openDM()
        try await pushed.fulfill()

        #expect(asked == [Self.ownerDM])
        #expect(navigationStackCoordinator.stackCoordinators.last is JoinRoomScreenCoordinator)
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!clientProxy.joinRoomAliasCalled)
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
    }

    /// No owner DM named (`null`): today's order — a pending invite from the agent, then the joined DM.
    @Test
    func messageWithoutAnOwnerDMRoomKeepsTodaysOrder() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2")
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)

        let answer = await OwnAgentDM.roomToOpen(with: Self.card, store: store, service: service, clientProxy: clientProxy,
                                                 userIndicatorController: UserIndicatorControllerMock(),
                                                 deadline: .init(after: .seconds(10)))

        #expect(answer == .open(roomID: "2"))
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
    }

    /// The owner DM the page names isn't on the device yet (the sync hasn't brought it): Message waits for it within its
    /// deadline and opens it once it comes, not the other DM.
    @Test
    func messageWaitsForTheOwnerDMToReachTheDevice() async throws {
        let (clientProxy, rooms) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2")
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: Self.ownerDM, service: service)

        let answer = Task {
            await OwnAgentDM.roomToOpen(with: Self.card, store: store, service: service, clientProxy: clientProxy,
                                        userIndicatorController: UserIndicatorControllerMock(),
                                        deadline: .init(after: .seconds(10)))
        }
        try await Task.sleep(for: .milliseconds(200))
        rooms.send([.mock(id: "2", name: "Anna", isDirect: true), .mock(id: Self.ownerDM, name: "Anna", isDirect: true)])

        #expect(await answer.value == .open(roomID: Self.ownerDM))
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
    }

    /// The owner DM never comes within the wait while another DM with the agent is on the device: that DM doesn't open
    /// (the coordinator, 2026-11-30, «Завжди власний DM»). Message asks the platform for the owner DM, as when nothing is
    /// on the device, and opens the room it answers once the sync brings it.
    @Test
    func messageAsksThePlatformWhenTheOwnerDMDoesntReachTheDevice() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([.mock(id: "2", name: "Anna", isDirect: true)])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2") // another DM with the agent, joined
        let service = Self.makeService()
        service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: Self.ownerDM, membership: .join))
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: Self.ownerDM, service: service)

        let answer = await OwnAgentDM.roomToOpen(with: Self.card, store: store, service: service, clientProxy: clientProxy,
                                                 userIndicatorController: UserIndicatorControllerMock(),
                                                 deadline: .init(after: .seconds(10), ownerDMRoomWait: .milliseconds(50)))

        #expect(answer == .open(roomID: Self.ownerDM), "the other DM doesn't open")
        #expect(service.inviteOwnerToAgentDMAgentIDReceivedInvocations == [Self.card.agentID])
        #expect(clientProxy.roomsToAwait.contains(Self.ownerDM), "the room opens once the sync brings it")
    }

    /// While the platform hasn't answered, nothing opens — not the other DM with the agent — and Message's deadline
    /// cancelling the wait opens nothing either: the caller then says the chat couldn't open.
    @Test
    func messageWhoseOwnerDMNeverComesOpensNoOtherDM() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([.mock(id: "2", name: "Anna", isDirect: true)])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2") // another DM with the agent, joined
        let service = Self.makeService()
        let invite = RequestGate()
        service.inviteOwnerToAgentDMAgentIDClosure = { _ in
            await invite.wait()
            return .success(OwnerDMInvite(roomID: Self.ownerDM, membership: .join))
        }
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: Self.ownerDM, service: service)

        let message = Task {
            await OwnAgentDM.roomToOpen(with: Self.card, store: store, service: service, clientProxy: clientProxy,
                                        userIndicatorController: UserIndicatorControllerMock(),
                                        deadline: .init(after: .seconds(10), ownerDMRoomWait: .milliseconds(50)))
        }
        // The room doesn't come, and the platform is asked (polled for up to 5 s, so a wrong answer fails, never hangs).
        for _ in 0..<500 where !service.inviteOwnerToAgentDMAgentIDCalled {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(service.inviteOwnerToAgentDMAgentIDCalled)
        message.cancel() // As Message's deadline does.
        invite.open()

        #expect(await message.value == .nothing, "nothing opens, not the other DM")
        #expect(service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(!clientProxy.roomsToAwait.contains(Self.ownerDM))
    }

    /// The owner DM's wait is 3 s at most and never more than half the time Message has left, so the platform's answer
    /// keeps its share of the deadline.
    @Test
    func theOwnerDMsWaitLeavesThePlatformItsShare() {
        #expect(OwnAgentDM.Deadline(after: .seconds(60)).ownerDMRoomWait == OwnAgentDM.ownerDMRoomWait)
        let short = OwnAgentDM.Deadline(after: .seconds(4)).ownerDMRoomWait
        #expect(short <= .seconds(2) && short > .seconds(1))
    }

    // MARK: A post's thread with the person's own agent (1.0.4)

    /// The joined DM Message opens is where a post's thread starts.
    @Test("A post's thread starts in the joined DM with the person's own agent")
    func aPostsThreadStartsInTheJoinedDM() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2")
        clientProxy.roomForIdentifierClosure = { roomID in .joined(JoinedRoomProxyMock(.init(id: roomID, isDirect: true))) }
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)

        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy)

        guard case .write(let joined) = dm else {
            Issue.record("Expected the joined DM, got \(dm)")
            return
        }
        #expect(joined.id == "2")
        #expect(!clientProxy.createRoomCalled)
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
    }

    /// The defect: the SDK's DM lookup sees joined rooms only, so a DM invite from the agent not yet accepted got a
    /// second DM. Now that invite opens for the stock Accept, and nothing is made or joined (ADR-0017).
    @Test("A post's thread whose DM is still an invite opens the invite, and makes and joins nothing")
    func aPostsThreadOpensThePendingInvite() async throws {
        let inviter = RoomMemberProxyMock(with: .init(userID: Self.card.matrixUserID, membership: .join))
        let (clientProxy, _) = Self.clientProxyWithRooms([.mock(id: "!invite:spiral.md", name: "Anna", joinRequestType: .invite(inviter: inviter),
                                                                isDirect: true, isJoined: false, membership: .invited)])
        clientProxy.roomForIdentifierClosure = { roomID in .invited(InvitedRoomProxyMock(.init(id: roomID, name: "Anna"))) }
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)

        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy)

        guard case .invite(let roomID) = dm else {
            Issue.record("Expected the invite, got \(dm)")
            return
        }
        #expect(roomID == "!invite:spiral.md")
        #expect(!clientProxy.createRoomCalled)
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
    }

    /// No DM on the device: the platform gives the owner DM back, as for Message, and its invite opens, also before the
    /// sync brings the room. The app never makes a DM with the person's own agent.
    @Test("A post's thread with no DM on the device asks the platform for it and makes none")
    func aPostsThreadWithNoDMAsksThePlatform() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        clientProxy.roomForIdentifierClosure = { _ in nil } // the sync hasn't brought it yet
        let service = Self.makeService()
        service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: Self.ownerDM, membership: .invite))
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)

        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy)

        guard case .invite(let roomID) = dm else {
            Issue.record("Expected the platform's invite, got \(dm)")
            return
        }
        #expect(roomID == Self.ownerDM)
        #expect(service.inviteOwnerToAgentDMAgentIDReceivedInvocations == [Self.card.agentID])
        #expect(!clientProxy.createRoomCalled)
    }

    /// A DM lookup that fails is no answer: nothing opens or is made, and the caller says it went wrong.
    @Test("A post's thread whose DM lookup fails fails, and makes nothing")
    func aPostsThreadWhoseLookupFailsFails() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)

        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy)

        guard case .failed = dm else {
            Issue.record("Expected a failure, got \(dm)")
            return
        }
        #expect(!clientProxy.createRoomCalled)
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
    }

    /// The owner DM the agent's page names is still an invite: it opens for the stock Accept, nothing is asked of the
    /// platform and no other DM opens.
    @Test("A post's thread whose owner DM is still an invite opens that invite")
    func aPostsThreadOpensTheOwnerDMInvite() async throws {
        let inviter = RoomMemberProxyMock(with: .init(userID: Self.card.matrixUserID, membership: .join))
        let (clientProxy, _) = Self.clientProxyWithRooms([.mock(id: "2", name: "Anna", isDirect: true),
                                                          .mock(id: Self.ownerDM, name: "Anna", joinRequestType: .invite(inviter: inviter),
                                                                isDirect: true, isJoined: false, membership: .invited)])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2") // another DM with the agent, joined
        clientProxy.roomForIdentifierClosure = { roomID in
            roomID == Self.ownerDM ? .invited(InvitedRoomProxyMock(.init(id: roomID, name: "Anna"))) : .joined(JoinedRoomProxyMock(.init(id: roomID)))
        }
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: Self.ownerDM, service: service)

        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy)

        guard case .invite(let roomID) = dm else {
            Issue.record("Expected the owner DM's invite, got \(dm)")
            return
        }
        #expect(roomID == Self.ownerDM, "the other DM doesn't open")
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!clientProxy.joinRoomViaCalled)
    }

    /// The platform already said the person is invited, so the invite opens at once rather than wait for it to reach
    /// the device: a slow page read and re-invite would otherwise run out the deadline and say it went wrong.
    @Test("A post's thread whose re-invite answers an invite opens it without waiting for the room")
    func aPostsThreadOpensTheReinviteWithoutWaiting() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        clientProxy.roomForIdentifierClosure = { _ in
            try? await Task.sleep(for: .seconds(30)) // the invite's remote echo, slow
            return nil
        }
        let service = Self.makeService()
        service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: Self.ownerDM, membership: .invite))
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)

        let start = ContinuousClock.now
        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy, deadline: .seconds(3))

        guard case .invite(let roomID) = dm else {
            Issue.record("Expected the platform's invite, got \(dm)")
            return
        }
        #expect(roomID == Self.ownerDM)
        #expect(!clientProxy.roomForIdentifierCalled, "the room's echo isn't waited for")
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    /// A DM the device lookup found, with no re-invite, that the client can't give: it fails rather than open a join
    /// screen for a room the person may already be in.
    @Test("A post's thread whose found DM isn't on the device fails")
    func aPostsThreadWhoseFoundDMIsntOnTheDeviceFails() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2")
        clientProxy.roomForIdentifierClosure = { _ in nil }
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)

        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy)

        guard case .failed = dm else {
            Issue.record("Expected a failure, got \(dm)")
            return
        }
        #expect(clientProxy.roomForIdentifierReceivedIdentifier == "2")
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!clientProxy.createRoomCalled)
    }

    /// The owner DM the agent's page names is in the room list, with no re-invite, but the client can't give it: it
    /// fails too.
    @Test("A post's thread whose page-named owner DM the client can't give fails")
    func aPostsThreadWhosePageDMIsntOnTheDeviceFails() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([.mock(id: Self.ownerDM, name: "Anna", isDirect: true)])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        clientProxy.roomForIdentifierClosure = { _ in nil }
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: Self.ownerDM, service: service)

        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy)

        guard case .failed = dm else {
            Issue.record("Expected a failure, got \(dm)")
            return
        }
        #expect(clientProxy.roomForIdentifierReceivedIdentifier == Self.ownerDM)
        #expect(!service.inviteOwnerToAgentDMAgentIDCalled)
    }

    /// The platform says the person is in the room it gives back, but the room doesn't reach the device: no join screen
    /// opens for a room they are already in, and nothing is sent.
    @Test("A post's thread whose re-invite answers a joined room not on the device fails")
    func aPostsThreadWhoseJoinedRoomIsntOnTheDeviceFails() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        clientProxy.roomForIdentifierClosure = { _ in nil }
        let service = Self.makeService()
        service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: Self.ownerDM, membership: .join))
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)

        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy)

        guard case .failed = dm else {
            Issue.record("Expected a failure, got \(dm)")
            return
        }
    }

    /// The room's lookup is inside Message's deadline: a room the client takes too long to give fails at the deadline.
    @Test("A post's thread whose room doesn't come within the deadline fails")
    func aPostsThreadFailsAtTheDeadline() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success("2")
        clientProxy.roomForIdentifierClosure = { roomID in
            try? await Task.sleep(for: .seconds(30))
            return .joined(JoinedRoomProxyMock(.init(id: roomID)))
        }
        let service = Self.makeService()
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)

        let start = ContinuousClock.now
        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy, deadline: .milliseconds(500))

        guard case .failed = dm else {
            Issue.record("Expected a failure, got \(dm)")
            return
        }
        #expect(ContinuousClock.now - start < .seconds(5), "the lookup doesn't outlive the deadline")
    }

    /// A re-invite the platform refuses opens nothing and says why once, in its own toast; the caller adds nothing.
    @Test("A post's thread whose re-invite fails opens nothing and says why once")
    func aPostsThreadWhoseReinviteFailsSaysWhyOnce() async throws {
        let (clientProxy, _) = Self.clientProxyWithRooms([])
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = .success(nil)
        let service = Self.makeService()
        service.inviteOwnerToAgentDMAgentIDReturnValue = .failure(.serverError(status: 503))
        let store = try await Self.storeHoldingTheAgent(ownerDMReachable: true, ownerDMRoomID: nil, service: service)
        let userIndicatorController = UserIndicatorControllerMock()
        var titles: [String] = []
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in titles.append(indicator.title) }

        let dm = await Self.postThreadDM(store: store, service: service, clientProxy: clientProxy,
                                         userIndicatorController: userIndicatorController)

        guard case .nothing = dm else {
            Issue.record("Expected nothing, got \(dm)")
            return
        }
        #expect(titles == [UntranslatedL10n.screenFeedAuthorChatFailed])
        #expect(!clientProxy.createRoomCalled)
    }

    private static func postThreadDM(store: AgentsStore,
                                      service: AgentPlatformServiceMock,
                                      clientProxy: ClientProxyMock,
                                      userIndicatorController: UserIndicatorControllerMock = UserIndicatorControllerMock(),
                                      deadline: Duration = .seconds(10)) async -> OwnAgentDM.PostThreadDM {
        await OwnAgentDM.postThreadDM(agentID: card.agentID, matrixUserID: card.matrixUserID, store: store, service: service,
                                      clientProxy: clientProxy, userIndicatorController: userIndicatorController,
                                      deadline: deadline)
    }

    /// A client whose room list the test sends to, and whose DM lookup answers what the test sets.
    private static func clientProxyWithRooms(_ summaries: [RoomSummary]) -> (ClientProxyMock, CurrentValueSubject<[RoomSummary], Never>) {
        let clientProxy = makeClientProxy()
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        let rooms = CurrentValueSubject<[RoomSummary], Never>(summaries)
        let provider = RoomSummaryProviderMock(.init(state: .loaded(summaries)))
        provider.roomListPublisher = rooms.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = provider
        return (clientProxy, rooms)
    }

    /// The store as the agent's screen holds the agent, whose owner DM does or doesn't reach the person.
    private static func storeHoldingTheAgent(ownerDMReachable: Bool, ownerDMRoomID: String? = nil,
                                             service: AgentPlatformServiceMock) async throws -> AgentsStore {
        service.fetchAgentReadModelAgentIDReturnValue = .success(AgentReadModel(agentID: card.agentID, matrixUserID: card.matrixUserID,
                                                                                displayName: card.displayName, avatarMXC: nil,
                                                                                kind: card.kind, visibility: card.visibility,
                                                                                lifecycleState: card.lifecycleState, organizationID: "org-1",
                                                                                roomCount: card.roomCount, activeToolCount: card.activeToolCount,
                                                                                configVersionNumber: 1, persona: nil,
                                                                                ownerDMReachable: ownerDMReachable,
                                                                                ownerDMRoomID: ownerDMRoomID))
        let store = AgentsStore.standalone(service: service)
        await store.reread(.agent(agentID: card.agentID))
        #expect(store.value(.agent(agentID: card.agentID))?.agent?.readModel.ownerDMReachable == ownerDMReachable)
        return store
    }
    
    private static func makeClientProxy() -> ClientProxyMock {
        ClientProxyMock(.init(userID: "@owner:spiral.md",
                              roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(.mockRooms)))))
    }
    
    private func makeFlowCoordinator(navigationStackCoordinator: NavigationStackCoordinator,
                                     pushedRow: AgentPageRow? = nil,
                                     clientProxy: ClientProxyMock? = nil,
                                     userIndicatorController: UserIndicatorControllerMock = UserIndicatorControllerMock(),
                                     service: AgentPlatformServiceMock = makeService(),
                                     agentsStore: AgentsStore? = nil,
                                     showOriginRoom: ((String) -> Bool)? = nil) -> AgentFlowCoordinator {
        let clientProxy = clientProxy ?? {
            let clientProxy = Self.makeClientProxy()
            clientProxy.directRoomForUserIDReturnValue = .success(nil)
            return clientProxy
        }()
        
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        userSession.agentPlatformService = service
        
        let appSettings = AppSettings.volatile()
        let flowParameters = CommonFlowParameters(userSession: userSession,
                                                  availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  callKitService: CallKitServiceMock(.init()),
                                                  timelineControllerFactory: TimelineControllerFactoryMock(.init()),
                                                  emojiProvider: EmojiProvider(userSettings: userSession.userSettings),
                                                  linkMetadataProvider: LinkMetadataProvider(),
                                                  appMediator: AppMediatorMock(.init()),
                                                  analytics: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  stateMachineFactory: StateMachineFactory(),
                                                  signOutDeletedAccount: { _ in }) // AGENT-PLATFORM (1.0.4 R1)
        
        return AgentFlowCoordinator(selection: .init(card: Self.card, companyName: nil),
                                    agentPlatformService: service,
                                    agentsStore: agentsStore ?? AgentsStore.standalone(service: service),
                                    navigationStackCoordinator: navigationStackCoordinator,
                                    flowParameters: flowParameters,
                                    pushedRow: pushedRow,
                                    showOriginRoom: showOriginRoom)
    }
    
    private static func makeService() -> AgentPlatformServiceMock {
        let service = AgentPlatformServiceMock()
        service.listVerificationsForAgentAgentIDReturnValue = .success([])
        // Not a 404, which says the agent is gone and closes its flow.
        service.fetchAgentReadModelAgentIDReturnValue = .failure(.serverError(status: 503))
        service.fetchAgentRoomsAgentIDReturnValue = .success([])
        service.listBlockedContactsAgentIDCursorLimitReturnValue = .success(.init(blocks: [], nextCursor: nil))
        service.listMyPersonalAgentsReturnValue = .success(.init(agents: [], provisioningStatus: .ready))
        service.fetchRoomToolsRoomIDReturnValue = .success(.init(roomID: "1", agents: [])) // the room screen's tools banner
        // AGENT-PLATFORM: platform sync (decision 289): the agent screen shows what waits for the owner.
        service.fetchNotificationsActivityCursorLimitReturnValue = .success(.init(needsAction: [], activity: [], nextActivityCursor: nil,
                                                                                  lastSeenAt: nil, unseenCount: 0))
        return service
    }
}
