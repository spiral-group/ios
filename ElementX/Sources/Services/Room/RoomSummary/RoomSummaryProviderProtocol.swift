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

enum RoomSummaryProviderState {
    case notLoaded
    case loaded(totalNumberOfRooms: UInt)
    
    var isLoaded: Bool {
        switch self {
        case .loaded:
            return true
        default:
            return false
        }
    }
    
    var totalNumberOfRooms: UInt? {
        switch self {
        case .loaded(let totalNumberOfRooms):
            return totalNumberOfRooms
        default:
            return nil
        }
    }
}

enum RoomSummaryProviderFilter: Equatable {
    /// Filters out everything
    case excludeAll
    /// Includes only the items that satisfy the predicate logic
    case search(query: String)
    /// Includes only what satisfies the filters used
    case all(filters: Set<RoomListFilter>)
    /// Include only rooms from the given that satisfy the given filters
    case rooms(roomsIDs: Set<String>, filters: Set<RoomListFilter>)
}

// sourcery: AutoMockable
protocol StaticRoomSummaryProviderProtocol {
    /// Publishes the current state the summary provider is finding itself in
    var statePublisher: CurrentValuePublisher<RoomSummaryProviderState, Never> { get }
    
    /// Publishes the currently available room summaries
    var roomListPublisher: CurrentValuePublisher<[RoomSummary], Never> { get }
    
    /// AGENT-PLATFORM (1.0.5): whether the rooms published were read from the loaded room list, so when there are none it
    /// has none. Until then the list is only not read yet. A reading before the list loaded (the empty one before a first
    /// sync) doesn't count; one with or after it is published even when it's empty.
    var hasReadRooms: Bool { get }
    
    func setRoomList(_ roomList: RoomList)
}

// sourcery: AutoMockable
protocol RoomSummaryProviderProtocol: StaticRoomSummaryProviderProtocol {
    /// AGENT-PLATFORM (1.0.5): whether the list may hold rooms past its loaded pages (its last page is full).
    var mayHaveMoreRooms: Bool { get }
    
    func updateVisibleRange(_ range: Range<Int>)
    
    func setFilter(_ filter: RoomSummaryProviderFilter)
    
    /// AGENT-PLATFORM (1.0.5): the IDs of every room `.search(query:)` finds, whatever the filter set and the pages loaded.
    /// Yields the first ones once the room list is there, then each change, until the stream is no longer read.
    func matchingRoomIDs(for query: String) -> AsyncStream<Set<String>>
}

// AGENT-PLATFORM (1.0.5)
extension StaticRoomSummaryProviderProtocol {
    /// Waits for the first rooms, or for the loaded list's first reading, empty or not.
    func waitForRoomsOrNone() async {
        // A new account publishes no rooms while its state is still `.notLoaded`, and publishes none again when that
        // becomes `.loaded(0)`, so both are followed. The buffer keeps a change that comes between two reads.
        let updates = roomListPublisher.combineLatest(statePublisher).buffer(size: 1, prefetch: .byRequest, whenFull: .dropOldest)
        for await (rooms, state) in updates.values {
            if !rooms.isEmpty {
                return
            }
            if case .loaded(0) = state {
                return
            }
            // Synapse counts a room the person was removed from, which the list leaves out: loaded with a count, and
            // read since, the list has no rooms to wait for.
            if state.isLoaded, hasReadRooms {
                return
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.5, cold start): waits for the list's first reading (`hasReadRooms`), rooms or none, at most
    /// `limit`: an account whose rooms are all filtered out (only spaces, only rooms it left) reads an empty list.
    /// Returns whether the reading came.
    func waitForFirstReading(atMost limit: Duration) async -> Bool {
        let reading = Task {
            for await _ in roomListPublisher.values where hasReadRooms {
                return true
            }
            return false
        }
        let timeout = Task {
            try? await Task.sleep(for: limit)
            reading.cancel()
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await reading.value
        } onCancel: {
            reading.cancel()
        }
    }
}
