//
// Copyright 2025 Element Creations Ltd.
// Copyright 2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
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
    
    // MARK: - AGENT-PLATFORM (1.0.5, SDK spiral.10): a call that still rings as the room's last line
    
    /// A ring whose caller's membership never arrives stops with no event: the SDK, which knows when, sends the room
    /// again, and the row turns into a missed call. No timer here.
    @Test
    func aRingThatStoppedReadsAsAMissedCallWhenTheSDKSendsTheRoomAgain() async throws {
        setup()
        var isRinging = true
        let room = makeRoom(latestEvent: Self.agentEvent(.rtcNotification(callIntent: "audio", declinedBy: [], activeMembers: [], callStartTsMillis: nil,
                                                                          isJoined: false, notificationType: "ring", lifetimeMs: 30000,
                                                                          outcome: .init(answeredBy: [], answeredTsMillis: nil, joinedBy: [],
                                                                                         firstJoinedTsMillis: nil, ownUserJoined: false,
                                                                                         endedTsMillis: nil, agentsAnswer: false))),
                            toolsRow: nil)
        room.spiralLatestCallClosure = {
            SpiralCall(outcome: isRinging ? .ringing : .missed, kind: .voice, direction: .incoming, isMissed: !isRinging,
                       ringsUntilTsMillis: isRinging ? 1000 : nil)
        }
        
        let ringing = try await loadSummary(room)
        #expect(ringing?.lastCall?.words == L10n.commonUserStartedACall("Bob · assistant"))
        #expect(ringing?.lastCall?.tone == .secondary)
        
        isRinging = false
        let missed = deferFulfillment(roomSummaryProvider.roomListPublisher) { $0.first?.lastCall?.tone == .critical }
        try #require(roomList.entriesWithDynamicAdaptersPageSizeListenerReceivedArguments?.listener).onUpdate(roomEntriesUpdate: [.set(index: 0, value: room)])
        try await missed.fulfill()
        #expect(roomSummaryProvider.roomListPublisher.value.first?.lastCall?.words == UntranslatedL10n.screenNativeCallTileMissed)
        #expect(room.spiralLatestCallCallsCount == 2)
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
    
    // MARK: - AGENT-PLATFORM (1.0.5): whether the person may invite, as Rust answers it

    @Test
    func aRoomThePersonCannotInviteToSaysSo() async throws {
        setup()
        let summary = try await loadSummary(makeRoom(canOwnUserInvite: false))

        #expect(summary?.canOwnUserInvite == false)
        #expect(summary?.canTakeAgent(matrixUserID: Self.agentID, agentRoomIDs: []) == false)
    }

    @Test
    func aRoomThePersonCanInviteToSaysSo() async throws {
        setup()
        let summary = try await loadSummary(makeRoom(canOwnUserInvite: true))

        #expect(summary?.canOwnUserInvite == true)
        #expect(summary?.canTakeAgent(matrixUserID: Self.agentID, agentRoomIDs: []) == true)
    }

    /// The case a Kotlin copy of the rule got wrong: the person isn't in `users`, and `users_default` meets `invite`.
    /// Rust's answer is taken as it is, never worked out again from the values.
    @Test
    func aRoomWhoseDefaultLevelMeetsInviteIsOffered() async throws {
        setup()
        var values = RoomPowerLevelsValues.mock
        values.usersDefault = 50
        values.invite = 50
        let summary = try await loadSummary(makeRoom(canOwnUserInvite: true, values: values, userPowerLevels: ["@other:matrix.org": 100]))

        #expect(summary?.canTakeAgent(matrixUserID: Self.agentID, agentRoomIDs: []) == true)
    }

    @Test
    func aRoomWithoutPowerLevelsIsNotOffered() async throws {
        setup()
        let summary = try await loadSummary(makeRoom(latestEvent: .none, toolsRow: nil))

        #expect(summary?.canOwnUserInvite == false)
    }

    /// Rust shows whole pages, so only a full last page may have rooms after it.
    @Test
    func onlyAFullPageMayHaveMoreRooms() async throws {
        setup(roomListPageSize: 10)
        #expect(!roomSummaryProvider.mayHaveMoreRooms)
        
        try await loadRooms(count: 4)
        #expect(!roomSummaryProvider.mayHaveMoreRooms)
        
        setup(roomListPageSize: 10)
        try await loadRooms(count: 10)
        #expect(roomSummaryProvider.mayHaveMoreRooms)
    }
    
    // AGENT-PLATFORM (1.0.5): the IDs of every room a search finds.
    @Test
    func matchingRoomIDsHaveTheSearchsFiltersAndNoPage() async throws {
        setup(includesOnlyJoinedRooms: true, roomListPageSize: 2)
        roomSummaryProvider.setFilter(.search(query: "Foundation"))
        
        // The second reading gets a controller of its own, so what's asserted is its filter.
        let matchingController = RoomListDynamicEntriesControllerSDKMock()
        matchingController.setFilterKindReturnValue = true
        let matchingEntries = RoomListEntriesWithDynamicAdaptersResultSDKMock()
        matchingEntries.controllerReturnValue = matchingController
        roomList.entriesWithDynamicAdaptersPageSizeListenerReturnValue = matchingEntries
        
        var roomIDs = roomSummaryProvider.matchingRoomIDs(for: "Foundation").makeAsyncIterator()
        let listener = try await waitForSecondListener()
        #expect(roomList.entriesWithDynamicAdaptersPageSizeListenerReceivedArguments?.pageSize == .max)
        #expect(matchingController.setFilterKindReceivedInvocations == [.all(filters: [.normalizedMatchRoomName(pattern: "Foundation")] + baseFilters + [.joined])])
        #expect(matchingController.setFilterKindReceivedInvocations.last == dynamicEntriesController.setFilterKindReceivedInvocations.last)
        
        // No summary is built: these rooms have nothing but an ID to give.
        listener.onUpdate(roomEntriesUpdate: [.reset(values: ["!1", "!2", "!3"].map(Self.roomWithOnlyAnID))])
        #expect(await roomIDs.next() == ["!1", "!2", "!3"])
        
        listener.onUpdate(roomEntriesUpdate: [.pushFront(value: Self.roomWithOnlyAnID("!0")), .remove(index: 2), .truncate(length: 2)])
        #expect(await roomIDs.next() == ["!0", "!1"])
        
        listener.onUpdate(roomEntriesUpdate: [.insert(index: 1, value: Self.roomWithOnlyAnID("!4")), .popBack, .set(index: 0, value: Self.roomWithOnlyAnID("!5"))])
        #expect(await roomIDs.next() == ["!5", "!4"])
        
        listener.onUpdate(roomEntriesUpdate: [.clear])
        #expect(await roomIDs.next() == [])
        #expect(roomSummaryProvider.roomListPublisher.value.isEmpty)
    }
    
    // AGENT-PLATFORM (1.0.5): what `ClientProxy` waits for before the search and static lists get their rooms.
    @Test
    func theWaitForRoomsEndsWhenANewAccountTurnsOutToHaveNone() async throws {
        let list = FirstRooms()
        let wait = list.startWaiting()
        defer { wait.cancel() }
        
        // An empty first reading before the first sync says nothing yet.
        list.read([])
        try await Task.sleep(for: .milliseconds(50))
        #expect(!list.hasWaited)
        
        list.state.send(.loaded(totalNumberOfRooms: 0))
        try await waitFor { list.hasWaited }
    }
    
    // AGENT-PLATFORM (1.0.5): Synapse counts a room the person was removed from, which the list leaves out.
    @Test
    func theWaitForRoomsEndsWhenTheCountedRoomsAreLeftOut() async throws {
        let list = FirstRooms()
        let wait = list.startWaiting()
        defer { wait.cancel() }
        
        list.state.send(.loaded(totalNumberOfRooms: 1))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!list.hasWaited)
        
        list.read([])
        try await waitFor { list.hasWaited }
    }
    
    @Test
    func theWaitForRoomsEndsWithTheFirstOnes() async throws {
        let list = FirstRooms()
        let wait = list.startWaiting()
        defer { wait.cancel() }
        
        // The state comes before the rooms' summaries are built.
        list.state.send(.loaded(totalNumberOfRooms: 3))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!list.hasWaited)
        
        list.read([.mock(id: "!1", name: "One")])
        try await waitFor { list.hasWaited }
    }
    
    @Test
    func peopleAreFoundForANewAccountWithNoRooms() async throws {
        setup(includesOnlyJoinedRooms: true, setsRoomList: false)
        let entries = RoomListEntriesWithDynamicAdaptersResultSDKMock()
        entries.controllerReturnValue = dynamicEntriesController
        roomList.entriesWithDynamicAdaptersPageSizeListenerClosure = { _, listener in
            listener.onUpdate(roomEntriesUpdate: [.reset(values: [])])
            return entries
        }
        let userDiscoveryService = UserDiscoveryServiceMock()
        userDiscoveryService.searchProfilesWithReturnValue = .success([UserProfile(userID: "@olena:spiral.md", displayName: "Olena")])
        let viewModel = try SearchScreenViewModel(roomSummaryProvider: #require(roomSummaryProvider),
                                                  userSession: UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@me:spiral.md")))),
                                                  userIndicatorController: UserIndicatorControllerMock(),
                                                  userDiscoveryService: userDiscoveryService,
                                                  peopleSearchDebounce: .zero)
        
        // As `ClientProxy` gives the search its room list. The static list hasn't been read.
        let list = FirstRooms()
        let wait = list.startWaiting { [roomSummaryProvider, roomList] in
            if let roomSummaryProvider, let roomList { roomSummaryProvider.setRoomList(roomList) }
        }
        defer { wait.cancel() }
        list.read([])
        try await Task.sleep(for: .milliseconds(50))
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0 != .hidden }
        viewModel.context.searchQuery = "olena"
        list.state.send(.loaded(totalNumberOfRooms: 0))
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.people.results.map(\.id) == ["@olena:spiral.md"])
    }
    
    /// A search waits for it, so a list with no rooms has to say so too: once it has loaded, not with the empty reading
    /// Rust gives before a first sync.
    @Test
    func anEmptyReadingCountsOnceTheListHasLoaded() async throws {
        setup()
        #expect(!roomSummaryProvider.hasReadRooms)
        let listener = try #require(roomList.entriesWithDynamicAdaptersPageSizeListenerReceivedArguments?.listener)
        let stateListener = try #require(roomList.loadingStateListenerReceivedListener)
        let provider = try #require(roomSummaryProvider)
        
        listener.onUpdate(roomEntriesUpdate: [.reset(values: [])])
        try await Task.sleep(for: .milliseconds(100))
        #expect(!provider.hasReadRooms, "the reading before the first sync")
        
        let deferred = deferFulfillment(provider.roomListPublisher) { $0.isEmpty && provider.hasReadRooms }
        stateListener.onUpdate(state: .loaded(maximumNumberOfRooms: 0))
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (1.0.5): after a sign-in the first sync's rooms come in a reading of their own, after the state.
    @Test
    func theFirstSyncsRoomsAreTheReadingNotTheEmptyOneBefore() async throws {
        setup()
        let listener = try #require(roomList.entriesWithDynamicAdaptersPageSizeListenerReceivedArguments?.listener)
        let stateListener = try #require(roomList.loadingStateListenerReceivedListener)
        let provider = try #require(roomSummaryProvider)
        
        listener.onUpdate(roomEntriesUpdate: [.reset(values: [])])
        try await Task.sleep(for: .milliseconds(100)) // The reading is published before the state comes, as after a sign-in.
        stateListener.onUpdate(state: .loaded(maximumNumberOfRooms: 3))
        try await waitFor { provider.statePublisher.value.isLoaded }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!provider.hasReadRooms, "loaded, its rooms not read yet")
        
        let deferred = deferFulfillment(provider.roomListPublisher) { $0.count == 3 && provider.hasReadRooms }
        listener.onUpdate(roomEntriesUpdate: [.append(values: (0..<3).map { Self.placeholderRoom("!\($0):matrix.org") })])
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (1.0.5): Synapse counts a room the person was removed from; no reading follows the loaded state.
    @Test
    func aLoadedListNoReadingFollowsCountsAsReadAfterTheLimit() async throws {
        setup(unreadLoadLimit: .milliseconds(300))
        let listener = try #require(roomList.entriesWithDynamicAdaptersPageSizeListenerReceivedArguments?.listener)
        let stateListener = try #require(roomList.loadingStateListenerReceivedListener)
        let provider = try #require(roomSummaryProvider)
        
        listener.onUpdate(roomEntriesUpdate: [.reset(values: [])])
        try await Task.sleep(for: .milliseconds(100)) // The reading is published before the state comes, as after a sign-in.
        stateListener.onUpdate(state: .loaded(maximumNumberOfRooms: 1))
        try await waitFor { provider.statePublisher.value.isLoaded }
        #expect(!provider.hasReadRooms)
        
        let deferred = deferFulfillment(provider.roomListPublisher) { $0.isEmpty && provider.hasReadRooms }
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (1.0.5): a cold launch's cached rooms come with the state already loaded.
    @Test
    func theCachedRoomsOfAColdLaunchAreTheReading() async throws {
        setup(loadingState: .loaded(maximumNumberOfRooms: 2))
        let listener = try #require(roomList.entriesWithDynamicAdaptersPageSizeListenerReceivedArguments?.listener)
        let provider = try #require(roomSummaryProvider)
        
        let deferred = deferFulfillment(provider.roomListPublisher) { $0.count == 2 && provider.hasReadRooms }
        listener.onUpdate(roomEntriesUpdate: [.reset(values: (0..<2).map { Self.placeholderRoom("!\($0):matrix.org") })])
        try await deferred.fulfill()
    }
    
    @Test
    func matchingRoomIDsWaitForTheRoomList() async throws {
        setup(setsRoomList: false)
        var roomIDs = roomSummaryProvider.matchingRoomIDs(for: "Foundation").makeAsyncIterator()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!roomList.entriesWithDynamicAdaptersPageSizeListenerCalled)
        
        roomSummaryProvider.setRoomList(roomList)
        let listener = try await waitForSecondListener()
        listener.onUpdate(roomEntriesUpdate: [.reset(values: [Self.roomWithOnlyAnID("!1")])])
        #expect(await roomIDs.next() == ["!1"])
    }
    
    @Test
    func matchingRoomIDsReleaseTheListWhenNoLongerRead() async throws {
        setup()
        weak var entries: RoomListEntriesWithDynamicAdaptersResultSDKMock?
        roomList.entriesWithDynamicAdaptersPageSizeListenerClosure = { [dynamicEntriesController] _, _ in
            let result = RoomListEntriesWithDynamicAdaptersResultSDKMock()
            result.controllerReturnValue = dynamicEntriesController
            entries = result
            return result
        }
        
        let matchingRoomIDs = try #require(roomSummaryProvider).matchingRoomIDs(for: "Foundation")
        let reading = Task {
            for await _ in matchingRoomIDs { }
        }
        _ = try await waitForSecondListener()
        #expect(entries != nil)
        
        reading.cancel()
        try await waitFor { entries == nil }
    }
    
    // MARK: - The call's badge (AGENT-PLATFORM, 1.0.5)
    
    /// By the chat's own header: with only an assistant or one's own other device left there is no call to join.
    @Test(arguments: [(["@bob:matrix.org", "@assistant-bob:matrix.org"], true), (["@assistant-bob:matrix.org"], false), (["@me:matrix.org"], false), (["@me:matrix.org", "@bob:matrix.org"], true)])
    func theCallBadgeNeedsAnotherPersonInTheCall(participants: [String], hasCall: Bool) async throws {
        setup()
        var roomInfo = Self.roomInfo
        roomInfo.hasRoomCall = true
        roomInfo.activeRoomCallParticipants = participants
        let room = makeRoom(latestEvent: .none, toolsRow: nil)
        room.roomInfoReturnValue = roomInfo
        room.ownUserIdReturnValue = "@me:matrix.org"
        
        let summary = try await loadSummary(room)
        #expect(summary?.hasOngoingCall == hasCall)
    }
    
    // MARK: - Helpers
    
    /// The listener of the reading by IDs: the provider's own list is the first.
    private func waitForSecondListener() async throws -> RoomListEntriesListener {
        try await waitFor { self.roomList.entriesWithDynamicAdaptersPageSizeListenerCallsCount == 2 }
        return try #require(roomList.entriesWithDynamicAdaptersPageSizeListenerReceivedArguments?.listener)
    }
    
    private func waitFor(attempts: Int = 200, _ condition: () -> Bool) async throws {
        for _ in 0..<attempts where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
    
    /// A room whose summary is a placeholder: only the count matters.
    private static func placeholderRoom(_ id: String) -> Room {
        let room = RoomSDKMock()
        room.idReturnValue = id
        room.latestEventReturnValue = LatestEventValue.none
        room.roomInfoThrowableError = TestError.missingRoomInfo
        return room
    }
    
    private static func roomWithOnlyAnID(_ id: String) -> Room {
        let room = RoomSDKMock()
        room.idReturnValue = id
        return room
    }

    private func makeRoom(canOwnUserInvite: Bool, values: RoomPowerLevelsValues = .mock, userPowerLevels: [String: Int64] = [:]) -> RoomSDKMock {
        let powerLevels = RoomPowerLevelsSDKMock()
        powerLevels.canOwnUserInviteReturnValue = canOwnUserInvite
        powerLevels.valuesReturnValue = values
        powerLevels.userPowerLevelsReturnValue = userPowerLevels
        var roomInfo = Self.roomInfo
        roomInfo.powerLevels = powerLevels
        let room = makeRoom(latestEvent: .none, toolsRow: nil)
        room.roomInfoReturnValue = roomInfo
        return room
    }

    private func setup(isLowPriorityFilterEnabled: Bool = false,
                       includesOnlyJoinedRooms: Bool = false,
                       includesJoinedSpaces: Bool = false,
                       roomListPageSize: UInt32 = 100,
                       setsRoomList: Bool = true,
                       loadingState: RoomListLoadingState = .notLoaded, // AGENT-PLATFORM (1.0.5)
                       unreadLoadLimit: Duration = .seconds(10)) { // AGENT-PLATFORM (1.0.5)
        userSettings = UserSettings.mock()
        userSettings.app.lowPriorityFilterEnabled = isLowPriorityFilterEnabled
        
        let stateEventStringBuilder = RoomStateEventStringBuilder(userID: "@me:matrix.org")
        let attributedStringBuilder = AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock)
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
                                                  userSettings: userSettings,
                                                  unreadLoadLimit: unreadLoadLimit)
        
        dynamicEntriesController = RoomListDynamicEntriesControllerSDKMock()
        dynamicEntriesController.setFilterKindReturnValue = true
        let dynamicAdaptersResult = RoomListEntriesWithDynamicAdaptersResultSDKMock()
        dynamicAdaptersResult.controllerReturnValue = dynamicEntriesController
        roomList = RoomListSDKMock()
        roomList.entriesWithDynamicAdaptersPageSizeListenerReturnValue = dynamicAdaptersResult
        roomList.loadingStateListenerReturnValue = .some(.init(state: loadingState, stateStream: TaskHandleSDKMock()))
        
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
    
    // MARK: - Emptied chats (AGENT-PLATFORM, 1.0.5)
    
    @Test("A chat everybody left has one name everywhere, in the reader's language; one really called so keeps its own", arguments: [
        ("Empty Room (was Maria, Oleh)", String?.none, String?.none, "Maria, Oleh (not in chat)", true),
        ("Empty Room", nil, nil, "Empty chat", true),
        ("Empty Room (was Olena)", "Empty Room (was Olena)", nil, "Empty Room (was Olena)", false),
        ("Empty Room", nil, "#empty:matrix.org", "Empty Room", false),
        ("Olena, Taras", nil, nil, "Olena, Taras", false)
    ])
    func emptiedChat(displayName: String, rawName: String?, canonicalAlias: String?, name: String, isEmptied: Bool) async throws {
        setup()
        var roomInfo = Self.roomInfo
        roomInfo.displayName = displayName
        roomInfo.rawName = rawName
        roomInfo.canonicalAlias = canonicalAlias
        let room = makeRoom(latestEvent: .none, toolsRow: nil)
        room.roomInfoReturnValue = roomInfo
        
        let summary = try await loadSummary(room)
        #expect(summary?.name == name)
        #expect(summary?.emptyTitle == (isEmptied ? name : nil))
        
        let proxy = RoomInfoProxy(roomInfo: roomInfo)
        #expect(proxy.displayName == name)
        #expect(proxy.editableName == (isEmptied ? nil : displayName), "only an emptied chat's shown name isn't edited")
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
                                           numUnreadNotifications: 0, numUnreadMentions: 0, pinnedEventIds: [],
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

/// The main room list of an account as it comes in, and whether the wait for its first rooms has ended.
@MainActor
private final class FirstRooms {
    let rooms = CurrentValueSubject<[RoomSummary], Never>([])
    let state = CurrentValueSubject<RoomSummaryProviderState, Never>(.notLoaded)
    private(set) var hasWaited = false
    private let provider = RoomSummaryProviderMock(.init(state: .loading))
    
    /// A reading of the list as the provider delivers it: read first, then published.
    func read(_ readRooms: [RoomSummary]) {
        provider.hasReadRooms = true
        rooms.send(readRooms)
    }
    
    func startWaiting(then action: @escaping () -> Void = { }) -> Task<Void, Never> {
        let provider = provider
        provider.roomListPublisher = rooms.asCurrentValuePublisher()
        provider.statePublisher = state.asCurrentValuePublisher()
        return Task {
            await provider.waitForRoomsOrNone()
            guard !Task.isCancelled else { return }
            hasWaited = true
            action()
        }
    }
}
