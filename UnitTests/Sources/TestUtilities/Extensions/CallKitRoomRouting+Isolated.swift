//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4): the CallKit Recents table lives in `UserDefaults`, which suites running in parallel would
// share; each test gets a table of its own, removed when the test ends.

import Foundation
@testable import Spiral

/// A Recents table in a defaults suite of its own, never `.standard`. Keep it for the test's length: the suite is
/// removed when it goes.
final class IsolatedRecents {
    let suiteName = "test.callkit-room-routing.\(UUID().uuidString)"
    var routing: CallKitRoomRouting {
        CallKitRoomRouting(suiteName: suiteName)
    }

    /// The suite's defaults, to write what an older build left.
    var defaults: UserDefaults? {
        UserDefaults(suiteName: suiteName)
    }

    deinit {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }
}
