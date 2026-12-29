//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): how a test knows the registry has finished what it started.
//

import Foundation

/// Starts the registry's own tasks: the armings and the mounts and returns they lead to, the warm-up, a viewer's
/// hand-back, a stop or a discard nobody awaits. In DEBUG it counts those still running, for tests that wait for them to end.
@MainActor
final class SpiralAppOwnTasks {
    #if DEBUG
    private(set) var running = 0
    #endif

    @discardableResult
    func run(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        #if DEBUG
        running += 1
        return Task {
            await work()
            running -= 1
        }
        #else
        return Task { await work() }
        #endif
    }
}

#if DEBUG
extension SpiralAppHostRegistry {
    /// Whether none of the registry's own tasks runs and no table rest is on its way, for tests that wait for its work
    /// to end. The watchdog, a picture's timer and a session's read are not counted.
    var isQuietForTesting: Bool {
        ownTasks.running == 0 && !scrollWatch.isSettlingForTesting
    }
}
#endif
