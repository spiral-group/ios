//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation
import MatrixRustSDKMocks
@testable import Spiral
import Testing

/// Question 359: the person's own assistant stays with their account, so its chat offers no Leave — on the chat's page
/// and, the same, when its row is held in Chats.
@MainActor
struct HomeScreenAgentChatLeaveTests {
    @Test
    func theOwnAssistantsChatOffersNoLeave() async throws {
        let userSession = UserSessionMock(.init(userSettings: UserSettings.mock()))
        AgentProfileMock.configure(userSession)
        let rooms = [Self.dm(id: "!own", with: AgentProfileMock.assistant.matrixUserID),
                     Self.dm(id: "!sales", with: AgentProfileMock.salesAgent.matrixUserID),
                     Self.dm(id: "!others", with: "@assistant-bob:spiral.md"),
                     Self.dm(id: "!person", with: "@bob:spiral.md")]
        userSession.clientProxy = ClientProxyMock(.init(userID: "@anna:spiral.md",
                                                        roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(rooms)))))
        let viewModel = HomeScreenViewModel(userSession: userSession,
                                            availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                            selectedRoomPublisher: CurrentValueSubject<String?, Never>(nil).asCurrentValuePublisher(),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            bugReportService: BugReportServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        // The Agents tab keeps the person's spaces read.
        let agentsTab = NSObject()
        let spacesRead = deferFulfillment(viewModel.context.$viewState) { state in
            state.rooms.count == 4 && state.rooms.first { $0.id == "!others" }?.offersLeave == true
        }
        userSession.agentsStore?.show(.spaces, by: agentsTab)
        try await spacesRead.fulfill()
        
        let offersLeave = Dictionary(uniqueKeysWithValues: viewModel.context.viewState.rooms.map { ($0.id, $0.offersLeave) })
        #expect(offersLeave["!own"] == false)
        #expect(offersLeave["!sales"] == true, "the person's company agent can be left")
        #expect(offersLeave["!others"] == true, "someone else's assistant can be left")
        #expect(offersLeave["!person"] == true)
        userSession.agentsStore?.stopShowing(.spaces, by: agentsTab)
    }
    
    /// 1.0.4 (AD62): after a failed read no assistant's chat offers Leave in Chats, as on the chat's page: any of them may
    /// be the person's own. Other agents and people keep it.
    @Test
    func noAssistantsChatOffersLeaveAfterAFailedRead() async throws {
        let userSession = UserSessionMock(.init(userSettings: UserSettings.mock()))
        AgentProfileMock.configure(userSession, spacesRead: .fails)
        try await #require(userSession.agentsStore).reread(.spaces)
        #expect(userSession.agentsStore?.ownership(matrixUserID: "@assistant-bob:spiral.md") == .unknown(isReading: false))
        let rooms = [Self.dm(id: "!own", with: AgentProfileMock.assistant.matrixUserID),
                     Self.dm(id: "!sales", with: AgentProfileMock.salesAgent.matrixUserID),
                     Self.dm(id: "!others", with: "@assistant-bob:spiral.md"),
                     Self.dm(id: "!person", with: "@bob:spiral.md")]
        userSession.clientProxy = ClientProxyMock(.init(userID: "@anna:spiral.md",
                                                        roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(rooms)))))
        let viewModel = HomeScreenViewModel(userSession: userSession,
                                            availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                            selectedRoomPublisher: CurrentValueSubject<String?, Never>(nil).asCurrentValuePublisher(),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            bugReportService: BugReportServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        try await deferFulfillment(viewModel.context.$viewState) { $0.rooms.count == 4 }.fulfill()
        
        let offersLeave = Dictionary(uniqueKeysWithValues: viewModel.context.viewState.rooms.map { ($0.id, $0.offersLeave) })
        #expect(offersLeave["!own"] == false)
        #expect(offersLeave["!others"] == false, "it may be the person's own assistant")
        #expect(offersLeave["!sales"] == true, "a role agent keeps Leave")
        #expect(offersLeave["!person"] == true)
    }
    
    /// 1.0.4 (review M2): Report room can leave the chat too, so a chat with no Leave offers no Report either, and the
    /// action is refused.
    @Test
    func theOwnAssistantsChatCantBeReportedAndLeft() async throws {
        let userSession = UserSessionMock(.init(userSettings: UserSettings.mock()))
        AgentProfileMock.configure(userSession)
        let rooms = [Self.dm(id: "!own", with: AgentProfileMock.assistant.matrixUserID),
                     Self.dm(id: "!person", with: "@bob:spiral.md")]
        userSession.clientProxy = ClientProxyMock(.init(userID: "@anna:spiral.md",
                                                        roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(rooms)))))
        let viewModel = HomeScreenViewModel(userSession: userSession,
                                            availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                            selectedRoomPublisher: CurrentValueSubject<String?, Never>(nil).asCurrentValuePublisher(),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            bugReportService: BugReportServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        let agentsTab = NSObject()
        let spacesRead = deferFulfillment(viewModel.context.$viewState) { state in
            state.rooms.count == 2 && state.rooms.first { $0.id == "!own" }?.offersLeave == false
        }
        userSession.agentsStore?.show(.spaces, by: agentsTab)
        try await spacesRead.fulfill()
        
        let refused = deferFailure(viewModel.actions, timeout: .milliseconds(300)) { $0 == .presentReportRoom(roomIdentifier: "!own") }
        viewModel.context.send(viewAction: .reportRoom(roomIdentifier: "!own"))
        try await refused.fulfill()
        
        let presented = deferFulfillment(viewModel.actions) { $0 == .presentReportRoom(roomIdentifier: "!person") }
        viewModel.context.send(viewAction: .reportRoom(roomIdentifier: "!person"))
        try await presented.fulfill()
        
        // A leave confirmed for a chat with no Leave is refused too (review follow-up).
        let clientProxy = try #require(userSession.clientProxy as? ClientProxyMock)
        viewModel.context.send(viewAction: .confirmLeaveRoom(roomIdentifier: "!own"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(!clientProxy.roomForIdentifierCalled)
        userSession.agentsStore?.stopShowing(.spaces, by: agentsTab)
    }
    
    private static func dm(id: String, with userID: String) -> RoomSummary {
        RoomSummary(room: RoomSDKMock(), id: id, joinRequestType: nil, isJoined: true, name: userID, isDirect: true, isSpace: false,
                    avatarURL: nil, heroes: [.init(userID: userID)], activeMembersCount: 2, lastMessage: nil, lastMessageDate: nil,
                    lastMessageState: nil, unreadMessagesCount: 0, unreadMentionsCount: 0, unreadNotificationsCount: 0,
                    notificationMode: nil, canonicalAlias: nil, alternativeAliases: [], hasOngoingCall: false, activeCallIntent: nil,
                    isMarkedUnread: false, isFavourite: false, isTombstoned: false)
    }
}
