//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): whether the call a push rings for is over before the phone rings. The rule is Rust's
// (`Room::spiral_ring_state`), the same the app's watch goes by once it rings (`CallKitService.watchCall`): only an
// assistant left in the call is nobody who calls, unless it is the one that rang.
//

import MatrixRustSDK

nonisolated enum SpiralRingCheck {
    /// Whether the caller is gone and nobody else is in the call: a missed call, no ring.
    ///
    /// A call that hasn't reached this device yet may still show up, or its end may, within `patience`; after that it rings,
    /// as Rust has it: until the ring's own time is over, or the app's watch reads its end. All of it is within `patience`, a
    /// read that doesn't come back too: the extension has only so long to ring at all.
    static func isOver(in room: Room, callerID: String, ringTimestamp: Timestamp, ringEventID: String, patience: Duration = .seconds(5)) async -> Bool {
        // Whichever is first. The SDK's read can't be cancelled, so nobody waits for it.
        let (answers, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let check = Task {
            guard let isOver = await readsAsOver(in: room, callerID: callerID, ringTimestamp: ringTimestamp, ringEventID: ringEventID) else { return }
            continuation.yield(isOver)
        }
        let deadline = Task {
            try? await Task.sleep(for: patience)
            continuation.yield(false)
        }
        defer {
            check.cancel()
            deadline.cancel()
        }
        return await answers.first { _ in true } ?? false
    }

    /// Reads the ring's state at every update of the room, until it says something. Nil when cancelled before that.
    private static func readsAsOver(in room: Room, callerID: String, ringTimestamp: Timestamp, ringEventID: String) async -> Bool? {
        // Only the newest: each is no more than a reason to ask again.
        let (looks, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let updates = room.subscribeToRoomInfoUpdates(listener: SDKListener { _ in continuation.yield() })
        defer { updates.cancel() }
        continuation.yield() // As the room is now.
        
        for await _ in looks {
            switch await room.spiralRingState(callerUserId: callerID, ringTs: ringTimestamp, ringEventId: ringEventID) {
            case .live:
                MXLog.info("The ring's call is on")
                return false
            case .ended:
                MXLog.info("The ring's call is over")
                return true
            case .notSyncedYet:
                MXLog.info("The ring's call hasn't reached this device yet")
            }
        }
        return nil
    }
}
