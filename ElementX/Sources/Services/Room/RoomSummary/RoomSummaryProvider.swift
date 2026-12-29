//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK

class RoomSummaryProvider: RoomSummaryProviderProtocol {
    private let roomListService: RoomListServiceProtocol
    private let eventStringBuilder: RoomEventStringBuilder
    private let name: String
    private let shouldUpdateVisibleRange: Bool
    private let notificationSettings: NotificationSettingsProxyProtocol
    private let userSettings: UserSettings
    private let baseFilter: [RoomListEntriesDynamicFilterKind]
    
    private let roomListPageSize: UInt32
    /// Remember how many rooms we had on the previous requests so we can deduplicate
    private var roomCountOnLastPageAddRequest = -1
    
    private let visibleItemRangePublisher = CurrentValueSubject<Range<Int>, Never>(0..<0)
    
    private var roomList: RoomListProtocol?
    
    private var cancellables = Set<AnyCancellable>()
    private var listUpdatesSubscriptionResult: RoomListEntriesWithDynamicAdaptersResult?
    private var currentFilter: RoomSummaryProviderFilter?
    private var stateUpdatesTaskHandle: TaskHandle?
    
    private let roomListSubject = CurrentValueSubject<[RoomSummary], Never>([])
    private let stateSubject = CurrentValueSubject<RoomSummaryProviderState, Never>(.notLoaded)
    
    /// Bridge from the SDK's synchronous callback into Swift Concurrency. Yielding is safe from any
    /// thread; a single long-lived `for await` consumer (set up in `init`) applies the diffs on the
    /// main actor in FIFO order, guaranteeing one in-flight update at a time.
    private let diffsContinuation: AsyncStream<[RoomListEntriesUpdate]>.Continuation
    
    /// Same bridging pattern as `diffsContinuation`, for the room list loading state.
    private let loadingStateContinuation: AsyncStream<RoomListLoadingState>.Continuation
    
    var roomListPublisher: CurrentValuePublisher<[RoomSummary], Never> {
        roomListSubject.asCurrentValuePublisher()
    }
    
    var statePublisher: CurrentValuePublisher<RoomSummaryProviderState, Never> {
        stateSubject.asCurrentValuePublisher()
    }
    
    // AGENT-PLATFORM (1.0.5): Rust shows `min(limit, rooms)` with a limit in whole pages, so a list short of a
    // whole page is complete; a full one may be complete too, unless the server's count says it is.
    var mayHaveMoreRooms: Bool {
        guard !rooms.isEmpty, rooms.count.isMultiple(of: Int(roomListPageSize)) else { return false }
        return stateSubject.value.totalNumberOfRooms.map { rooms.count < $0 } ?? true
    }
    
    /// AGENT-PLATFORM (1.0.5): the list has been read since it loaded: a reading published with the loaded state or
    /// after it. The reading Rust gives at once on a sign-in, empty, before the first sync, doesn't count; the first
    /// sync's rooms come in a reading of their own. When no reading follows the loaded state (`loaded(0)`, or rooms the
    /// list leaves out, such as one the person was removed from), the list counts as read once none is on its way:
    /// at once for none, after `unreadLoadLimit` for some.
    private(set) var hasReadRooms = false
    private var hasAnyReading = false // AGENT-PLATFORM (1.0.5)
    private var readingsInFlight = 0 // AGENT-PLATFORM (1.0.5)
    private var unreadLoad: Task<Void, Never>? // AGENT-PLATFORM (1.0.5)
    private let unreadLoadLimit: Duration // AGENT-PLATFORM (1.0.5)
    
    private var rooms: [RoomSummary] = [] {
        didSet {
            roomListSubject.send(rooms)
        }
    }
    
    /// Build a new summary provider with the given parameters
    /// - Parameters:
    ///   - shouldUpdateVisibleRange: whether this summary provider should forward visible ranges
    ///   to the room list service through the `applyInput(input: .viewport(ranges` api. Only useful for
    ///   lists that need to update the visible range on Sliding Sync
    ///   - includesOnlyJoinedRooms: whether to leave out invites and other rooms the user hasn't joined, whatever the filter
    ///   - includesJoinedSpaces: whether joined spaces are listed like rooms, rather than only space invites
    init(roomListService: RoomListServiceProtocol,
         eventStringBuilder: RoomEventStringBuilder,
         name: String,
         shouldUpdateVisibleRange: Bool = false,
         includesOnlyJoinedRooms: Bool = false,
         includesJoinedSpaces: Bool = false, // AGENT-PLATFORM (decision 301)
         roomListPageSize: UInt32 = 100,
         notificationSettings: NotificationSettingsProxyProtocol,
         userSettings: UserSettings,
         unreadLoadLimit: Duration = .seconds(1)) { // AGENT-PLATFORM (1.0.5)
        self.unreadLoadLimit = unreadLoadLimit
        self.roomListService = roomListService
        self.eventStringBuilder = eventStringBuilder
        self.name = name
        self.shouldUpdateVisibleRange = shouldUpdateVisibleRange
        self.notificationSettings = notificationSettings
        self.userSettings = userSettings
        self.roomListPageSize = roomListPageSize
        
        // AGENT-PLATFORM (decision 301): with the Spaces tab hidden, the Chats list is where joined spaces open from.
        let membershipFilter: RoomListEntriesDynamicFilterKind = if includesJoinedSpaces {
            .nonLeft
        } else {
            .any(filters: [.all(filters: [.nonSpace, .nonLeft]),
                           .all(filters: [.space, .invite])])
        }
        baseFilter = [membershipFilter, .deduplicateVersions] + (includesOnlyJoinedRooms ? [.joined] : [])
        
        let (diffsStream, diffsContinuation) = AsyncStream<[RoomListEntriesUpdate]>.makeStream()
        self.diffsContinuation = diffsContinuation
        
        let (loadingStateStream, loadingStateContinuation) = AsyncStream<RoomListLoadingState>.makeStream()
        self.loadingStateContinuation = loadingStateContinuation
        
        Task { [weak self] in
            for await diffs in diffsStream {
                await self?.updateRoomsWithDiffs(diffs)
            }
        }
        
        Task { [weak self, name] in
            for await state in loadingStateStream {
                MXLog.info("\(name): Received state update: \(state)")
                self?.stateSubject.send(RoomSummaryProviderState(roomListState: state))
            }
        }
        
        setupVisibleRangeObservers()
        
        setupNotificationSettingsSubscription()
        
        // AGENT-PLATFORM (1.0.5)
        stateSubject
            .sink { [weak self] state in self?.loadingStateChanged(state) }
            .store(in: &cancellables)
    }
    
    deinit {
        diffsContinuation.finish()
        loadingStateContinuation.finish()
    }
    
    func setRoomList(_ roomList: RoomList) {
        guard stateUpdatesTaskHandle == nil else {
            return
        }
        
        self.roomList = roomList
        
        do {
            listUpdatesSubscriptionResult = roomList.entriesWithDynamicAdapters(pageSize: UInt32(roomListPageSize),
                                                                                listener: SDKListener { [diffsContinuation] updates in
                                                                                    diffsContinuation.yield(updates)
                                                                                })
            
            // Forces the listener above to be called with the current state
            let filter = currentFilter ?? .all(filters: [])
            currentFilter = nil
            setFilter(filter)
            
            let stateUpdatesSubscriptionResult = try roomList.loadingState(listener: SDKListener { [loadingStateContinuation] state in
                loadingStateContinuation.yield(state)
            })
            
            stateUpdatesTaskHandle = stateUpdatesSubscriptionResult.stateStream
            
            stateSubject.send(RoomSummaryProviderState(roomListState: stateUpdatesSubscriptionResult.state))
        } catch {
            MXLog.error("Failed setting up room list entry listener with error: \(error)")
        }
    }
    
    func updateVisibleRange(_ range: Range<Int>) {
        visibleItemRangePublisher.send(range)
    }
    
    func setFilter(_ filter: RoomSummaryProviderFilter) {
        guard filter != currentFilter else {
            return
        }
        
        currentFilter = filter
        
        switch filter {
        case .excludeAll:
            _ = listUpdatesSubscriptionResult?.controller().setFilter(kind: .none)
        case let .search(query):
            let filters = nameFilter(for: query) + baseFilter
            _ = listUpdatesSubscriptionResult?.controller().setFilter(kind: .all(filters: filters))
        case .rooms(let roomIDs, let filters):
            var rustFilters = filters.map(\.rustFilter) + baseFilter
            
            rustFilters.append(.identifiers(identifiers: Array(roomIDs)))
            
            if !filters.contains(.lowPriority), userSettings.app.lowPriorityFilterEnabled {
                rustFilters.append(.nonLowPriority)
            }
            
            _ = listUpdatesSubscriptionResult?.controller().setFilter(kind: .all(filters: rustFilters))
        case let .all(filters):
            var rustFilters = filters.map(\.rustFilter) + baseFilter
            
            if !filters.contains(.lowPriority), userSettings.app.lowPriorityFilterEnabled {
                rustFilters.append(.nonLowPriority)
            }
            
            _ = listUpdatesSubscriptionResult?.controller().setFilter(kind: .all(filters: rustFilters))
        }
    }
    
    // AGENT-PLATFORM (1.0.5): a second reading of the same list, with the search's filters and no page. It takes only the
    // IDs, so no summary is built for it.
    func matchingRoomIDs(for query: String) -> AsyncStream<Set<String>> {
        let filters = nameFilter(for: query) + baseFilter
        let (roomIDs, continuation) = AsyncStream<Set<String>>.makeStream(bufferingPolicy: .bufferingNewest(1))
        
        let task = Task { [weak self] in
            guard let roomList = await self?.roomListWhenSet(), !Task.isCancelled else {
                continuation.finish()
                return
            }
            
            let (diffs, diffsContinuation) = AsyncStream<[RoomListEntriesUpdate]>.makeStream()
            let entries = roomList.entriesWithDynamicAdapters(pageSize: .max, listener: SDKListener { diffsContinuation.yield($0) })
            _ = entries.controller().setFilter(kind: .all(filters: filters))
            await Self.yieldRoomIDs(from: diffs, to: continuation)
            // Rust stops the updates when this is released.
            withExtendedLifetime(entries) { }
        }
        continuation.onTermination = { _ in task.cancel() }
        
        return roomIDs
    }
    
    // MARK: - Private
    
    /// AGENT-PLATFORM (1.0.5): the room list, waiting for it on a cold start: `setRoomList` publishes a state once it's set.
    private func roomListWhenSet() async -> RoomListProtocol? {
        for await _ in stateSubject.values {
            if let roomList {
                return roomList
            }
        }
        return nil
    }
    
    /// AGENT-PLATFORM (1.0.5): follows `diffs` by the rooms' IDs alone, yielding them when they change.
    @concurrent
    private static func yieldRoomIDs(from diffs: AsyncStream<[RoomListEntriesUpdate]>, to continuation: AsyncStream<Set<String>>.Continuation) async {
        var roomIDs = [String]()
        var yieldedRoomIDs: Set<String>?
        
        for await updates in diffs {
            for update in updates {
                switch update {
                case .append(let rooms): roomIDs.append(contentsOf: rooms.map { $0.id() })
                case .clear: roomIDs.removeAll()
                case .pushFront(let room): roomIDs.insert(room.id(), at: 0)
                case .pushBack(let room): roomIDs.append(room.id())
                case .popFront: roomIDs.removeFirst()
                case .popBack: roomIDs.removeLast()
                case .insert(let index, let room): roomIDs.insert(room.id(), at: Int(index))
                case .set(let index, let room): roomIDs[Int(index)] = room.id()
                case .remove(let index): roomIDs.remove(at: Int(index))
                case .truncate(let length): roomIDs.removeLast(max(roomIDs.count - Int(length), 0))
                case .reset(let rooms): roomIDs = rooms.map { $0.id() }
                }
            }
            
            let uniqueRoomIDs = Set(roomIDs)
            if uniqueRoomIDs != yieldedRoomIDs {
                yieldedRoomIDs = uniqueRoomIDs
                continuation.yield(uniqueRoomIDs)
            }
        }
    }
    
    private func nameFilter(for query: String) -> [RoomListEntriesDynamicFilterKind] {
        userSettings.app.fuzzyRoomListSearchEnabled ? [.fuzzyMatchRoomName(pattern: query)] : [.normalizedMatchRoomName(pattern: query)]
    }
    
    private func setupVisibleRangeObservers() {
        // Unthrottled to add another page half way through the last one
        visibleItemRangePublisher
            .sink { [weak self] range in
                guard let self,
                      // Pickers send an empty `count..<count` range when reaching the bottom, so only ignore `0..<0` (the initial value or the top).
                      range.upperBound > 0,
                      range.upperBound >= rooms.count - Int(roomListPageSize) / 2,
                      rooms.count != roomCountOnLastPageAddRequest else {
                    return
                }
                
                roomCountOnLastPageAddRequest = rooms.count
                
                MXLog.info("\(self.name): Adding a page at \(rooms.count) rooms, visible range: \(range)")
                
                listUpdatesSubscriptionResult?.controller().addOnePage()
            }
            .store(in: &cancellables)
        
        visibleItemRangePublisher
            .throttle(for: 0.5, scheduler: DispatchQueue.main, latest: true)
            .removeDuplicates()
            .sink { [weak self] range in
                guard let self else { return }
                
                MXLog.info("\(self.name): Updating visible range: \(range)")
                
                if range.lowerBound == 0, range.upperBound < rooms.count {
                    roomCountOnLastPageAddRequest = -1
                    listUpdatesSubscriptionResult?.controller().resetToOnePage()
                }
            }
            .store(in: &cancellables)
        
        visibleItemRangePublisher
            .throttle(for: 0.5, scheduler: DispatchQueue.main, latest: true)
            .filter { [weak self] range in
                guard let self else { return false }
                return !range.isEmpty && shouldUpdateVisibleRange
            }
            .compactMap { [weak self] (range: Range) -> [String]? in
                guard let self else { return nil }
                
                // The scroll view content size based visible range calculations might create large ranges
                // This is just a safety check to not overload the backend
                var range = range
                if range.upperBound - range.lowerBound > SlidingSyncConstants.maximumVisibleRangeSize {
                    let upperBound = range.lowerBound + SlidingSyncConstants.maximumVisibleRangeSize
                    range = range.lowerBound..<upperBound
                }
                
                MXLog.info("\(self.name): Subscribing to rooms in range: \(range)")
                
                return range
                    .filter { $0 < self.rooms.count }
                    .map { self.rooms[$0].id }
            }
            .removeDuplicates()
            .sink { [weak self] roomIDs in
                guard let self else { return }
                
                Task { [weak self] in
                    do {
                        try await self?.roomListService.setRoomSubscriptions(roomIds: roomIDs)
                    } catch {
                        MXLog.error("Failed subscribing to rooms with error: \(error)")
                    }
                }
            }
            .store(in: &cancellables)
    }
    
    fileprivate func updateRoomsWithDiffs(_ diffs: [RoomListEntriesUpdate]) async {
        // Building the room summaries (SDK fetches + string building) and applying the
        // CollectionDifference can be expensive, so compute off the main actor and only
        // hop back to publish the result.
        // AGENT-PLATFORM (1.0.5): the first reading's cost, on a cold launch: once, rooms or none.
        let firstRoomsStep = shouldUpdateVisibleRange && !hasAnyReading ? Signposter.beginLaunchStep(.firstRooms) : nil
        readingsInFlight += 1
        let updatedRooms = await Self.updatedRooms(from: diffs, on: rooms, eventStringBuilder: eventStringBuilder, name: name)
        readingsInFlight -= 1
        firstRoomsStep?.end()
        hasAnyReading = true
        if stateSubject.value.isLoaded {
            hasReadRooms = true // AGENT-PLATFORM (1.0.5): before the rooms are published, for who reads it then.
        }
        rooms = updatedRooms
    }
    
    /// AGENT-PLATFORM (1.0.5): a loaded state no reading has followed (see `hasReadRooms`).
    private func loadingStateChanged(_ state: RoomSummaryProviderState) {
        unreadLoad?.cancel()
        unreadLoad = nil
        guard !hasReadRooms, let total = state.totalNumberOfRooms else { return }
        guard total > 0 else {
            // None to come; a reading still on its way, or the first one, comes with the loaded state.
            if hasAnyReading, readingsInFlight == 0 { markAsRead() }
            return
        }
        unreadLoad = Task { [weak self, unreadLoadLimit] in
            try? await Task.sleep(for: unreadLoadLimit)
            guard !Task.isCancelled, let self, !hasReadRooms, hasAnyReading, readingsInFlight == 0 else { return }
            MXLog.info("\(name): loaded with \(total) rooms, none read since; the list leaves them out.")
            markAsRead()
        }
    }
    
    private func markAsRead() {
        hasReadRooms = true
        roomListSubject.send(rooms) // Those waiting for a reading read it again.
    }
    
    @concurrent
    private static func updatedRooms(from diffs: [RoomListEntriesUpdate],
                                     on currentRooms: [RoomSummary],
                                     eventStringBuilder: RoomEventStringBuilder,
                                     name: String) async -> [RoomSummary] {
        var updatedRooms = currentRooms
        for diff in diffs {
            updatedRooms = await processDiff(diff, on: updatedRooms, eventStringBuilder: eventStringBuilder, name: name)
        }
        return updatedRooms
    }
    
    private nonisolated static func processDiff(_ diff: RoomListEntriesUpdate, on currentItems: [RoomSummary], eventStringBuilder: RoomEventStringBuilder, name: String) async -> [RoomSummary] {
        guard let collectionDiff = await buildDiff(from: diff, on: currentItems, eventStringBuilder: eventStringBuilder) else {
            MXLog.error("\(name): Failed building CollectionDifference from \(diff)")
            return currentItems
        }
        
        guard let updatedItems = currentItems.applying(collectionDiff) else {
            MXLog.error("\(name): Failed applying diff: \(collectionDiff)")
            return currentItems
        }
        
        return updatedItems
    }
    
    private nonisolated static func fetchRoomDetails(from room: Room) async -> (roomInfo: RoomInfo?, latestEvent: LatestEventValue?) {
        do {
            let latestEvent = await room.latestEvent()
            let roomInfo = try await room.roomInfo()
            return (roomInfo, latestEvent)
        } catch {
            MXLog.error("Failed fetching room info with error: \(error)")
            return (nil, nil)
        }
    }
    
    private nonisolated static func buildRoomSummary(from room: Room, eventStringBuilder: RoomEventStringBuilder) async -> RoomSummary {
        let roomDetails = await fetchRoomDetails(from: room)
        
        guard let roomInfo = roomDetails.roomInfo else {
            // The room info can be momentarily unavailable while the client tears down (e.g. on logout),
            // where the SDK still delivers a diff but `room.roomInfo()` throws. Return a placeholder to
            // keep the diff indices aligned with the SDK instead of crashing.
            MXLog.error("Missing room info for \(room.id())")
            return .placeholder(room: room)
        }
        
        var attributedLastMessage: AttributedString?
        var lastMessageDate: Date?
        var lastMessageState: RoomSummary.LastMessageState?
        var lastCall: RoomListCallLine? // AGENT-PLATFORM (1.0.5)
        
        if let latestRoomMessage = roomDetails.latestEvent {
            switch latestRoomMessage {
            case .local(let timestamp, let senderID, let profile, let content, let state):
                let sender = TimelineItemSender(senderID: senderID, senderProfile: profile)
                attributedLastMessage = eventStringBuilder.buildAttributedString(for: content, sender: sender, isOutgoing: true)
                // AGENT-PLATFORM (1.0.5, spiral.38): our own ring, still sending, reads as Rust's answer for it.
                lastCall = await eventStringBuilder.buildLatestCallLine(for: content, sender: sender) { await room.spiralLatestCall() }
                lastMessageDate = Date(timeIntervalSince1970: TimeInterval(timestamp / 1000))
                
                switch state {
                case .isSending:
                    lastMessageState = .sending
                case .cannotBeSent:
                    lastMessageState = .failed
                case .hasBeenSent:
                    lastMessageState = nil
                }
            case .remote(let timestamp, let senderID, let isOwn, let profile, let content):
                let sender = TimelineItemSender(senderID: senderID, senderProfile: profile)
                // AGENT-PLATFORM (1.0.4, SDK spiral.14): an agent's `com.spiral.tools` change reads as its timeline row.
                // AGENT-PLATFORM (1.0.4, Q1; spiral.21): a post's move reads as Rust's line for it, the mover named in every room.
                let moveLine = await eventStringBuilder.buildLatestMoveAttributedString(for: content) {
                    await room.spiralLatestMoveLine(language: SpiralAppMount.appLanguage)
                }
                // AGENT-PLATFORM (1.0.4, spiral.23/25): a tools row is drawn only for the latest event, matched by its time and sender.
                let line = moveLine.map { LatestEventLine(text: $0, timestamp: timestamp) }
                    ?? eventStringBuilder.buildLatestEventLine(for: content, sender: sender, isOutgoing: isOwn, timestamp: timestamp) {
                        room.spiralLatestToolsRowWithEvent()
                    }
                attributedLastMessage = line.text
                lastMessageDate = Date(timeIntervalSince1970: TimeInterval(line.timestamp / 1000))
                // AGENT-PLATFORM (1.0.5, spiral.38): a call reads how it went. The SDK emits the room again when a
                // decline, a join or a leave changes Rust's answer, so the row re-reads it here.
                lastCall = await eventStringBuilder.buildLatestCallLine(for: content, sender: sender) { await room.spiralLatestCall() }
            case .remoteInvite(let senderID, let profile): // Element X 26.12.3's SDK: an invite has no date.
                if let senderID {
                    let sender = TimelineItemSender(senderID: senderID, senderProfile: profile)
                    let senderDisplayName = sender.displayName ?? sender.id
                    let invitedYouString = eventStringBuilder.stateEventStringBuilder.buildInvitedYouString(senderDisplayName)
                    attributedLastMessage = AttributedString(invitedYouString)
                }
            case .none:
                break
            }
        }
        
        var inviterProxy: RoomMemberProxyProtocol?
        if let inviter = roomInfo.inviter {
            inviterProxy = RoomMemberProxy(member: inviter)
        }
        
        let notificationMode = roomInfo.cachedUserDefinedNotificationMode.flatMap { RoomNotificationModeProxy.from(roomNotificationMode: $0) }
        
        let joinRequestType: RoomSummary.JoinRequestType? = switch roomInfo.membership {
        case .invited: .invite(inviter: inviterProxy)
        case .knocked: .knock
        default: nil
        }
        
        let activeCallIntent: RtcCallIntent? = switch roomInfo.activeRoomCallConsensusIntent {
        case .full(let intent):
            intent
        case .partial(intent: let intent, _, _):
            intent
        case .none:
            nil
        }
        
        let emptyTitle = roomInfo.spiralEmptyTitle // AGENT-PLATFORM (1.0.5)
        
        return RoomSummary(room: room,
                           id: roomInfo.id,
                           joinRequestType: joinRequestType,
                           isJoined: roomInfo.membership == .joined,
                           name: emptyTitle ?? roomInfo.displayName ?? roomInfo.id, // AGENT-PLATFORM (1.0.5)
                           emptyTitle: emptyTitle, // AGENT-PLATFORM (1.0.5)
                           isDirect: roomInfo.isDirect,
                           isSpace: roomInfo.isSpace,
                           avatarURL: roomInfo.avatarUrl.flatMap(URL.init(string:)),
                           heroes: roomInfo.heroes.map(UserProfile.init),
                           activeMembersCount: UInt(roomInfo.activeMembersCount),
                           activeServiceMembersCount: UInt(roomInfo.activeServiceMembersCount), // AGENT-PLATFORM (1.0.4, lane AZ)
                           canOwnUserInvite: roomInfo.powerLevels?.canOwnUserInvite() ?? false, // AGENT-PLATFORM (1.0.5)
                           lastMessage: attributedLastMessage,
                           lastMessageDate: lastMessageDate,
                           lastMessageState: lastMessageState,
                           lastCall: lastCall,
                           unreadMessagesCount: UInt(roomInfo.numUnreadMessages),
                           unreadMentionsCount: UInt(roomInfo.numUnreadMentions),
                           unreadNotificationsCount: UInt(roomInfo.numUnreadNotifications),
                           notificationMode: notificationMode,
                           canonicalAlias: roomInfo.canonicalAlias,
                           alternativeAliases: .init(roomInfo.alternativeAliases),
                           // AGENT-PLATFORM (1.0.5): by the header's rule (`hasCallToJoin`): an assistant or one's own device left alone isn't a call.
                           hasOngoingCall: roomInfo.hasRoomCall && !spiralCallStartRings(isAnswer: false, participantUserIds: roomInfo.activeRoomCallParticipants, ownUserId: room.ownUserId()),
                           activeCallIntent: activeCallIntent.map { .init(rustCallIntent: $0) },
                           isMarkedUnread: roomInfo.isMarkedUnread,
                           isFavourite: roomInfo.isFavourite,
                           isTombstoned: roomInfo.successorRoom != nil)
    }
    
    private nonisolated static func buildDiff(from diff: RoomListEntriesUpdate, on rooms: [RoomSummary], eventStringBuilder: RoomEventStringBuilder) async -> CollectionDifference<RoomSummary>? {
        var changes = [CollectionDifference<RoomSummary>.Change]()
        
        switch diff {
        case .append(let values):
            for (index, value) in values.enumerated() {
                let summary = await buildRoomSummary(from: value, eventStringBuilder: eventStringBuilder)
                changes.append(.insert(offset: rooms.count + index, element: summary, associatedWith: nil))
            }
        case .clear:
            for (index, value) in rooms.enumerated() {
                changes.append(.remove(offset: index, element: value, associatedWith: nil))
            }
        case .insert(let index, let value):
            let summary = await buildRoomSummary(from: value, eventStringBuilder: eventStringBuilder)
            changes.append(.insert(offset: Int(index), element: summary, associatedWith: nil))
        case .popBack:
            guard let value = rooms.last else {
                fatalError()
            }
            
            changes.append(.remove(offset: rooms.count - 1, element: value, associatedWith: nil))
        case .popFront:
            let summary = rooms[0]
            changes.append(.remove(offset: 0, element: summary, associatedWith: nil))
        case .pushBack(let value):
            let summary = await buildRoomSummary(from: value, eventStringBuilder: eventStringBuilder)
            changes.append(.insert(offset: rooms.count, element: summary, associatedWith: nil))
        case .pushFront(let value):
            let summary = await buildRoomSummary(from: value, eventStringBuilder: eventStringBuilder)
            changes.append(.insert(offset: 0, element: summary, associatedWith: nil))
        case .remove(let index):
            let summary = rooms[Int(index)]
            changes.append(.remove(offset: Int(index), element: summary, associatedWith: nil))
        case .reset(let values):
            for (index, summary) in rooms.enumerated() {
                changes.append(.remove(offset: index, element: summary, associatedWith: nil))
            }
            
            for (index, value) in values.enumerated() {
                await changes.append(.insert(offset: index, element: buildRoomSummary(from: value, eventStringBuilder: eventStringBuilder), associatedWith: nil))
            }
        case .set(let index, let value):
            let summary = await buildRoomSummary(from: value, eventStringBuilder: eventStringBuilder)
            changes.append(.remove(offset: Int(index), element: summary, associatedWith: nil))
            changes.append(.insert(offset: Int(index), element: summary, associatedWith: nil))
        case .truncate(let length):
            for (index, value) in rooms.enumerated() {
                if index < length {
                    continue
                }
                
                changes.append(.remove(offset: index, element: value, associatedWith: nil))
            }
        }
        
        return CollectionDifference(changes)
    }
    
    private func setupNotificationSettingsSubscription() {
        notificationSettings.callbacks
            .receive(on: DispatchQueue.main)
            .dropFirst() // drop the first one to avoid rebuilding the summaries during the first synchronization
            .sink { [weak self] callback in
                guard let self else { return }
                switch callback {
                case .settingsDidChange:
                    Task { await self.rebuildRoomSummaries() }
                }
            }
            .store(in: &cancellables)
    }
    
    private func rebuildRoomSummaries() async {
        MXLog.info("\(name): Rebuilding room summaries for \(rooms.count) rooms")
        
        rooms = await Self.rebuiltRoomSummaries(from: rooms, eventStringBuilder: eventStringBuilder)
        
        MXLog.info("\(name): Finished rebuilding room summaries (\(rooms.count) rooms)")
    }
    
    @concurrent
    private static func rebuiltRoomSummaries(from rooms: [RoomSummary], eventStringBuilder: RoomEventStringBuilder) async -> [RoomSummary] {
        var rebuiltRooms = [RoomSummary]()
        rebuiltRooms.reserveCapacity(rooms.count)
        for room in rooms {
            await rebuiltRooms.append(buildRoomSummary(from: room.room, eventStringBuilder: eventStringBuilder))
        }
        return rebuiltRooms
    }
}

extension RoomSummaryProviderState {
    init(roomListState: RoomListLoadingState) {
        switch roomListState {
        case .notLoaded:
            self = .notLoaded
        case .loaded(let maximumNumberOfRooms):
            self = .loaded(totalNumberOfRooms: UInt(maximumNumberOfRooms ?? 0))
        }
    }
}
