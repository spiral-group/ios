//
// Copyright 2025 Element Creations Ltd.
// Copyright 2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
final class RoomSummaryProviderTests {
    private let baseFilters: [RoomListEntriesDynamicFilterKind] = [.any(filters: [.all(filters: [.nonSpace, .nonLeft]),
                                                                                  .all(filters: [.space, .invite])]),
                                                                   .deduplicateVersions]
    
    var userSettings: UserSettings!
    var roomList: RoomListSDKMock!
    var dynamicEntriesController: RoomListDynamicEntriesControllerSDKMock!
    var roomSummaryProvider: RoomSummaryProvider!
    
    enum TestError: Error {
        case missingRoomInfo
    }
    
    @Test
    func defaultRustFilters() async {
        // Given a new room provider.
        setup()
        await Task.yield()
        
        // Then it should have the default Rust filters enabled.
        #expect(dynamicEntriesController.setFilterKindCallsCount == 1)
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: baseFilters))
        
        // When setting one our user filters.
        roomSummaryProvider.setFilter(.all(filters: [.favourites]))
        await Task.yield()
        
        // Then that filter should be added to the default Rust filters.
        #expect(dynamicEntriesController.setFilterKindCallsCount == 2)
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: [.all(filters: [.favourite, .joined])] + baseFilters))
    }
    
    @Test
    func joinedRoomsOnlyRustFilters() async {
        // Given a new room provider that only includes joined rooms.
        setup(includesOnlyJoinedRooms: true)
        await Task.yield()
        
        // Then the joined filter should be added to the default Rust filters.
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: baseFilters + [.joined]))
        
        // When searching.
        roomSummaryProvider.setFilter(.search(query: "Foundation"))
        await Task.yield()
        
        // Then the search should be restricted to joined rooms too.
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: [.normalizedMatchRoomName(pattern: "Foundation")] + baseFilters + [.joined]))
    }
    
    // AGENT-PLATFORM (decision 301): with the Spaces tab hidden, the Chats list shows joined spaces.
    @Test
    func joinedSpacesRustFilters() async {
        // Given a new room provider that lists joined spaces.
        setup(includesJoinedSpaces: true)
        await Task.yield()
        
        // Then every room the user hasn't left should be listed, spaces included.
        let joinedSpacesBaseFilters: [RoomListEntriesDynamicFilterKind] = [.nonLeft, .deduplicateVersions]
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: joinedSpacesBaseFilters))
        
        // When searching.
        roomSummaryProvider.setFilter(.search(query: "Foundation"))
        await Task.yield()
        
        // Then the search should find joined spaces too.
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: [.normalizedMatchRoomName(pattern: "Foundation")] + joinedSpacesBaseFilters))
    }
    
    @Test
    func filterSetBeforeTheRoomListIsKept() async {
        // Given a new room provider that is filtered before it has a room list.
        setup(setsRoomList: false)
        roomSummaryProvider.setFilter(.search(query: "Foundation"))
        
        // When setting its room list.
        roomSummaryProvider.setRoomList(roomList)
        await Task.yield()
        
        // Then the filter should be applied instead of the default one.
        #expect(dynamicEntriesController.setFilterKindCallsCount == 1)
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: [.normalizedMatchRoomName(pattern: "Foundation")] + baseFilters))
    }
    
    @Test
    func lowPriorityRustFilters() async {
        // Given a new room provider with the low priority filter enabled.
        setup(isLowPriorityFilterEnabled: true)
        await Task.yield()
        
        // Then the default Rust filters should include the non-low priority filter,
        // so that low priority rooms are hidden from the top of the room list.
        #expect(dynamicEntriesController.setFilterKindCallsCount == 1)
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: baseFilters + [.nonLowPriority]))
        
        // When setting the low priority filter.
        roomSummaryProvider.setFilter(.all(filters: [.lowPriority]))
        await Task.yield()
        
        // Then the non-low priority filter should be replaced with the low priority filter.
        #expect(dynamicEntriesController.setFilterKindCallsCount == 2)
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: [.all(filters: [.lowPriority, .joined])] + baseFilters))
        
        // When setting another one of our filters.
        roomSummaryProvider.setFilter(.all(filters: [.rooms]))
        await Task.yield()
        
        // Then the filter should be combined with the non-low priority filter.
        #expect(dynamicEntriesController.setFilterKindCallsCount == 3)
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: [.all(filters: [.category(expect: .group), .joined])] + baseFilters + [.nonLowPriority]))
    }
    
    @Test
    func roomIdentifierFilters() async {
        setup()
        await Task.yield()
        
        // Then it should have the default Rust filters enabled.
        #expect(dynamicEntriesController.setFilterKindCallsCount == 1)
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: baseFilters))
        
        // When setting one our user filters.
        roomSummaryProvider.setFilter(.rooms(roomsIDs: ["SomeRoom"], filters: [.favourites]))
        await Task.yield()
        
        // Then that filter should be added to the default Rust filters.
        #expect(dynamicEntriesController.setFilterKindCallsCount == 2)
        #expect(dynamicEntriesController.setFilterKindReceivedInvocations.last == .all(filters: [.all(filters: [.favourite, .joined])] + baseFilters + [.identifiers(identifiers: ["SomeRoom"])]))
    }
    
    @Test
    func reachingTheBottomAddsAPage() async throws {
        // Given a provider showing its first page of rooms.
        setup(roomListPageSize: 10)
        try await loadRooms(count: 10)
        
        // When a picker reports reaching the bottom with an empty range at the end of the list.
        roomSummaryProvider.updateVisibleRange(10..<10)
        
        // Then the next page should be requested.
        #expect(dynamicEntriesController.addOnePageCallsCount == 1)
        
        // When reaching the bottom again before that page has loaded.
        roomSummaryProvider.updateVisibleRange(10..<10)
        
        // Then the request shouldn't be repeated.
        #expect(dynamicEntriesController.addOnePageCallsCount == 1)
    }
    
    @Test
    func scrollingNearTheBottomPrefetchesAPage() async throws {
        // Given a provider showing its first page of rooms.
        setup(roomListPageSize: 10)
        try await loadRooms(count: 10)
        
        // When scrolling to more than half a page away from the bottom.
        roomSummaryProvider.updateVisibleRange(0..<4)
        
        // Then no page should be requested yet.
        #expect(dynamicEntriesController.addOnePageCallsCount == 0)
        
        // When scrolling to half a page away from the bottom.
        roomSummaryProvider.updateVisibleRange(1..<5)
        
        // Then the next page should be requested.
        #expect(dynamicEntriesController.addOnePageCallsCount == 1)
    }
    
    @Test
    func reachingTheTopDoesNotAddAPage() async throws {
        // Given a provider with fewer rooms than half a page.
        setup(roomListPageSize: 10)
        try await loadRooms(count: 4)
        
        // When a picker reports reaching the top with an empty range at the start of the list.
        roomSummaryProvider.updateVisibleRange(0..<0)
        
        // Then no page should be requested.
        #expect(dynamicEntriesController.addOnePageCallsCount == 0)
    }
    
    // MARK: - AGENT-PLATFORM (1.0.4, SDK spiral.14): an agent's tools change as the room's last line
    
    @Test
    func aToolsLatestEventShowsRustsRow() async throws {
        // Given a room whose latest event is an agent's tools change, which Rust draws as a row.
        setup()
        let row = SpiralToolsRow(lines: [.turnedOn(byYou: false, tool: spiralToolPublicLabel(kind: "call_recording", targetLanguage: nil))],
                                 isByYou: false)
        let room = makeRoom(latestEvent: Self.agentEvent(Self.toolsState), toolsRow: row)
        
        // When the room list loads it.
        let lastMessage = try await loadRoom(room)
        
        // Then its last line is the row, as the timeline words it, with no sender prefix.
        #expect(room.spiralLatestToolsRowWithEventCallsCount == 1)
        #expect(lastMessage == UntranslatedL10n.stateEventSpiralToolOn("Bob · assistant", UntranslatedL10n.screenAgentCapabilitiesCallRecordingTitle))
    }
    
    @Test
    func aToolsLatestEventWithoutARowKeepsTheLineBefore() async throws {
        // Given the same event, for which Rust gives no row.
        setup()
        let room = makeRoom(latestEvent: Self.agentEvent(Self.toolsState), toolsRow: nil)
        
        // When the room list loads it.
        let lastMessage = try await loadRoom(room)
        
        // Then the room shows the line it showed before: the tools event read without its content.
        #expect(room.spiralLatestToolsRowWithEventCallsCount == 1)
        #expect(lastMessage == UntranslatedL10n.stateEventSpiralToolsUpdated("Bob · assistant"))
    }
    
    @Test
    func aMessageLatestEventDoesNotAskForAToolsRow() async throws {
        // Given a room whose latest event is a message.
        setup()
        let message = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: .text(content: .init(body: "Hi", formatted: nil)),
                                                                                                body: "Hi",
                                                                                                isEdited: false,
                                                                                                mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        let room = makeRoom(latestEvent: Self.agentEvent(message),
                            toolsRow: SpiralToolsRow(lines: [.updated], isByYou: false))
        
        // When the room list loads it.
        let lastMessage = try await loadRoom(room)
        
        // Then Rust isn't asked for a tools row, and the message reads as ever.
        #expect(room.spiralLatestToolsRowWithEventCallsCount == 0)
        #expect(lastMessage == "Bob · assistant: Hi")
    }
    
    /// SDK spiral.23: the one read found a newer tools event than `latestEvent()` gave, perhaps another agent's. Its
    /// row would be named after `latestEvent()`'s sender, so the room keeps `latestEvent()`'s line and time until the
    /// next diff brings the newer event.
    @Test
    func aNewerToolsRowUnderAnotherTimeKeepsTheLatestEventsLine() async throws {
        setup()
        let row = SpiralToolsRow(lines: [.turnedOn(byYou: false, tool: spiralToolPublicLabel(kind: "call_recording", targetLanguage: nil))],
                                 isByYou: false)
        let room = makeRoom(latestEvent: Self.agentEvent(Self.toolsState), toolsRow: row, toolsRowTimestamp: 7_000)
        
        let summary = try await loadSummary(room)
        
        #expect(room.spiralLatestToolsRowWithEventCallsCount == 1)
        #expect(summary?.lastMessage.map { String($0.characters) } == UntranslatedL10n.stateEventSpiralToolsUpdated("Bob · assistant"))
        #expect(summary?.lastMessageDate == Date(timeIntervalSince1970: 1))
    }
    
    /// SDK spiral.25: a row under the same time but from another sender is not the latest event's: the room keeps
    /// `latestEvent()`'s line.
    @Test
    func aToolsRowFromAnotherSenderKeepsTheLatestEventsLine() async throws {
        setup()
        let row = SpiralToolsRow(lines: [.turnedOn(byYou: false, tool: spiralToolPublicLabel(kind: "call_recording", targetLanguage: nil))],
                                 isByYou: false)
        let room = makeRoom(latestEvent: Self.agentEvent(Self.toolsState), toolsRow: row, toolsRowSender: "@assistant-carol:matrix.org")
        
        let summary = try await loadSummary(room)
        
        #expect(room.spiralLatestToolsRowWithEventCallsCount == 1)
        #expect(summary?.lastMessage.map { String($0.characters) } == UntranslatedL10n.stateEventSpiralToolsUpdated("Bob · assistant"))
    }
    
    /// A message as the latest event shows the message under its own time, and Rust's tools read isn't asked.
    @Test
    func aMessageLatestEventShowsTheMessageUnderItsTime() async throws {
        setup()
        let message = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: .text(content: .init(body: "Hi", formatted: nil)),
                                                                                                body: "Hi",
                                                                                                isEdited: false,
                                                                                                mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        let room = makeRoom(latestEvent: Self.agentEvent(message), toolsRow: SpiralToolsRow(lines: [.updated], isByYou: false),
                            toolsRowTimestamp: 7_000)
        
        let summary = try await loadSummary(room)
        
        #expect(room.spiralLatestToolsRowWithEventCallsCount == 0)
        #expect(summary?.lastMessage.map { String($0.characters) } == "Bob · assistant: Hi")
        #expect(summary?.lastMessageDate == Date(timeIntervalSince1970: 1))
    }
    
    // MARK: - Helpers
    
    private func setup(isLowPriorityFilterEnabled: Bool = false,
                       includesOnlyJoinedRooms: Bool = false,
                       includesJoinedSpaces: Bool = false,
                       roomListPageSize: UInt32 = 100,
                       setsRoomList: Bool = true) {
        userSettings = UserSettings.mock()
        userSettings.app.lowPriorityFilterEnabled = isLowPriorityFilterEnabled
        
        let stateEventStringBuilder = RoomStateEventStringBuilder(userID: "@me:matrix.org")
        let attributedStringBuilder = AttributedStringBuilder(mentionBuilder: MentionBuilder())
        let eventStringBuilder = RoomEventStringBuilder(stateEventStringBuilder: stateEventStringBuilder,
                                                        messageEventStringBuilder: RoomMessageEventStringBuilder(attributedStringBuilder: attributedStringBuilder,
                                                                                                                 style: .senderPrefixed,
                                                                                                                 ownUserID: "@me:matrix.org"),
                                                        shouldPrefixSenderName: true)
        
        roomSummaryProvider = RoomSummaryProvider(roomListService: RoomListServiceSDKMock(),
                                                  eventStringBuilder: eventStringBuilder,
                                                  name: "Test",
                                                  includesOnlyJoinedRooms: includesOnlyJoinedRooms,
                                                  includesJoinedSpaces: includesJoinedSpaces,
                                                  roomListPageSize: roomListPageSize,
                                                  notificationSettings: NotificationSettingsProxyMock(with: .init()),
                                                  userSettings: userSettings)
        
        dynamicEntriesController = RoomListDynamicEntriesControllerSDKMock()
        dynamicEntriesController.setFilterKindReturnValue = true
        let dynamicAdaptersResult = RoomListEntriesWithDynamicAdaptersResultSDKMock()
        dynamicAdaptersResult.controllerReturnValue = dynamicEntriesController
        roomList = RoomListSDKMock()
        roomList.entriesWithDynamicAdaptersPageSizeListenerReturnValue = dynamicAdaptersResult
        roomList.loadingStateListenerReturnValue = .some(.init(state: .notLoaded, stateStream: TaskHandleSDKMock()))
        
        if setsRoomList {
            roomSummaryProvider.setRoomList(roomList)
        }
    }
    
    private static let agentID = "@assistant-bob:matrix.org"
    
    private static let toolsState = TimelineItemContent.state(stateKey: agentID, content: .custom(eventType: SpiralToolsTimeline.stateEventType))
    
    private static func agentEvent(_ content: TimelineItemContent) -> LatestEventValue {
        .remote(timestamp: 1_000,
                sender: agentID,
                isOwn: false,
                profile: .ready(displayName: "Bob · assistant", displayNameAmbiguous: false, avatarUrl: nil, status: nil, call: nil),
                content: content)
    }
    
    /// `toolsRow`: the row Rust's one read of the latest event gives, for an event at `toolsRowTimestamp`.
    private func makeRoom(latestEvent: LatestEventValue, toolsRow: SpiralToolsRow?, toolsRowTimestamp: UInt64 = 1_000,
                          toolsRowSender: String = agentID) -> RoomSDKMock {
        let room = RoomSDKMock()
        room.idReturnValue = "!room:matrix.org"
        room.latestEventReturnValue = latestEvent
        room.roomInfoReturnValue = Self.roomInfo
        room.spiralLatestToolsRowWithEventReturnValue = SpiralLatestEventToolsRow(eventId: "$latest", timestamp: toolsRowTimestamp,
                                                                                    sender: toolsRowSender, row: toolsRow)
        return room
    }
    
    /// The room's last line once the provider has built its summary.
    private func loadRoom(_ room: RoomSDKMock) async throws -> String? {
        try await loadSummary(room)?.lastMessage.map { String($0.characters) }
    }
    
    private func loadSummary(_ room: RoomSDKMock) async throws -> RoomSummary? {
        let listener = try #require(roomList.entriesWithDynamicAdaptersPageSizeListenerReceivedArguments?.listener)
        let deferred = deferFulfillment(roomSummaryProvider.roomListPublisher) { $0.count == 1 }
        listener.onUpdate(roomEntriesUpdate: [.append(values: [room])])
        try await deferred.fulfill()
        return roomSummaryProvider.roomListPublisher.value.first
    }
    
    private static let roomInfo = RoomInfo(id: "!room:matrix.org", encryptionState: .notEncrypted, creators: nil, displayName: "Room",
                                           rawName: nil, topic: nil, avatarUrl: nil, isDirect: false, isDm: false, isPublic: false,
                                           isSpace: false, successorRoom: nil, isFavourite: false, isLowPriority: false,
                                           canonicalAlias: nil, alternativeAliases: [], membership: .joined, inviter: nil, heroes: [],
                                           activeMembersCount: 3, invitedMembersCount: 0, joinedMembersCount: 3,
                                           activeServiceMembersCount: 0, serviceMembers: [], highlightCount: 0, notificationCount: 0,
                                           cachedUserDefinedNotificationMode: nil, hasRoomCall: false, activeRoomCallParticipants: [],
                                           activeRoomCallConsensusIntent: .none, isMarkedUnread: false, numUnreadMessages: 0,
                                           numUnreadNotifications: 0, numUnreadMentions: 0, fullyReadEventId: nil, pinnedEventIds: [],
                                           joinRule: nil, historyVisibility: .shared, powerLevels: nil, roomVersion: nil,
                                           privilegedCreatorsRole: false)
    
    private func loadRooms(count: Int) async throws {
        let listener = try #require(roomList.entriesWithDynamicAdaptersPageSizeListenerReceivedArguments?.listener)
        let rooms = (0..<count).map { index in
            let room = RoomSDKMock()
            room.idReturnValue = "!room\(index):matrix.org"
            room.latestEventReturnValue = LatestEventValue.none
            // Only the room count matters, so placeholder summaries avoid mocking a whole RoomInfo.
            room.roomInfoThrowableError = TestError.missingRoomInfo
            return room
        }
        
        let deferred = deferFulfillment(roomSummaryProvider.roomListPublisher) { $0.count == count }
        listener.onUpdate(roomEntriesUpdate: [.append(values: rooms)])
        try await deferred.fulfill()
    }
}
