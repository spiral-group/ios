//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
@testable import Spiral
import Synchronization

/// The clock of a call that moves only when the test says. What waits on it waits for a time, not for a while, so a wait
/// that begins after the clock was moved past its end ends at once: nothing depends on who comes first.
final nonisolated class CallTestClock: Sendable {
    private struct Sleeper {
        let time: UInt64
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        var now: UInt64 = 1_000_000
        var sleepers: [UUID: Sleeper] = [:]
    }

    private let state = Mutex(State())

    var callClock: SpiralCallClock {
        SpiralCallClock { self.state.withLock(\.now) } sleep: { await self.sleep(until: $0) }
    }

    func advance(by duration: Duration) {
        let due = state.withLock { state in
            state.now += UInt64(duration / .milliseconds(1))
            let due = state.sleepers.filter { $0.value.time <= state.now }
            due.keys.forEach { state.sleepers[$0] = nil }
            return due.values.sorted { $0.time < $1.time }
        }
        due.forEach { $0.continuation.resume() }
    }

    private func sleep(until time: UInt64) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isOver = state.withLock { state in
                    guard state.now < time, !Task.isCancelled else { return true }
                    state.sleepers[id] = Sleeper(time: time, continuation: continuation)
                    return false
                }
                if isOver { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.continuation.resume()
        }
    }
}
