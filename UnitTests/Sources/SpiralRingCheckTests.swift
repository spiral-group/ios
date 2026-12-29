//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): what the notification extension makes of a ring's state before the phone rings. The state itself is
// Rust's (`ring-state.json`); that the extension goes by it is `NotificationHandlerTests`.
//

import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Synchronization
import Testing

struct SpiralRingCheckTests {
    /// The caller there, an assistant's own call, or I joined on another device: all of them are a live call to Rust.
    @Test("A live call rings and one that is over doesn't, at once", arguments: [(SpiralRingState.live, false), (.ended, true)])
    func asTheRoomIsNow(state: SpiralRingState, isOver: Bool) async {
        let room = RingRoom([state])
        let start = ContinuousClock.now
        #expect(await room.isOver(patience: .seconds(30)) == isOver)
        #expect(ContinuousClock.now - start < .seconds(10))
        #expect(room.mock.spiralRingStateCallerUserIdRingTsRingEventIdCallsCount == 1)
    }

    @Test("What arrives while it waits decides: the call, or the end of a call that a late push rings for", arguments: [(SpiralRingState.live, false), (.ended, true)])
    func whatArrivesMeanwhile(state: SpiralRingState, isOver: Bool) async throws {
        let room = RingRoom([.notSyncedYet, .notSyncedYet, state])
        async let answer = room.isOver(patience: .seconds(30))
        try await room.updates(until: 3)
        #expect(await answer == isOver)
    }

    @Test("A call that never reached this phone rings: the caller may well be there")
    func nothingArrives() async {
        let room = RingRoom([.notSyncedYet])
        #expect(await room.isOver(patience: .milliseconds(100)) == false)
    }

    @Test("A read that doesn't come back is part of the patience: the call rings, and what the read says later changes nothing",
          .timeLimit(.minutes(1)))
    func aReadThatHangs() async {
        let room = RingRoom([.ended], firstReadTakes: .seconds(20))
        let start = ContinuousClock.now
        #expect(await room.isOver(patience: .milliseconds(100)) == false)
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    /// Upstream resumed its wait at every update that had a call, and a second one stopped the extension.
    @Test("Updates that come together or after the answer are harmless")
    func manyUpdates() async throws {
        let room = RingRoom([.notSyncedYet, .live])
        async let answer = room.isOver(patience: .seconds(30))
        try await room.updates(until: 2, atOnce: 20)
        #expect(await answer == false)
        room.update()
    }
}

/// A room whose ring reads as `states`, one after the other, the last one from then on. Asked off the main actor, as in the extension.
private final nonisolated class RingRoom: Sendable {
    let mock = RoomSDKMock()
    private let listener = Mutex<RoomInfoListener?>(nil)

    init(_ states: [SpiralRingState], firstReadTakes: Duration = .zero) {
        mock.subscribeToRoomInfoUpdatesListenerClosure = { [unowned self] listener in
            self.listener.withLock { $0 = listener }
            return TaskHandleSDKMock()
        }
        let reads = Mutex(0)
        mock.spiralRingStateCallerUserIdRingTsRingEventIdClosure = { _, _, _ in
            let read = reads.withLock { read in
                defer { read += 1 }
                return read
            }
            // Detached: like the SDK's, the read doesn't end when its caller is cancelled.
            if read == 0, firstReadTakes > .zero { await Task.detached { try? await Task.sleep(for: firstReadTakes) }.value }
            return states[min(read, states.count - 1)]
        }
    }

    func isOver(patience: Duration) async -> Bool {
        await SpiralRingCheck.isOver(in: mock, callerID: "@alice:spiral.md", ringTimestamp: 1_765_000_000_000, ringEventID: "$ring", patience: patience)
    }

    @MainActor func update() {
        listener.withLock { $0 }?.call(roomInfo: RoomInfo.mock(id: "!room:spiral.md"))
    }

    /// Sends updates until the state was read `reads` times.
    @MainActor func updates(until reads: Int, atOnce count: Int = 1) async throws {
        for _ in 0..<1000 where mock.spiralRingStateCallerUserIdRingTsRingEventIdCallsCount < reads {
            for _ in 0..<count {
                update()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(mock.spiralRingStateCallerUserIdRingTsRingEventIdCallsCount >= reads)
    }
}
