//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 low defects #20, #32): what a piece of code logs, for the tests that say what a log line may carry.
// It listens through `MXLog.capture`, a task-local, rather than redirecting the log file: Swift Testing runs tests side by
// side in one process, and a redirected file writer would take in, or take away, the lines of whatever test runs beside it.
//

import Foundation
@testable import Spiral
import Testing

enum LogCapture {
    /// Runs `body` and returns what it logged at `level` and above (info: what a released build writes): its own lines and those of
    /// the tasks it starts, and nobody else's. A marker logged last proves the capture worked, so an empty capture never
    /// passes for a clean one.
    static func text(level: LogLevel = .info,
                     isolation: isolated (any Actor)? = #isolation,
                     during body: () async throws -> Void) async throws -> String {
        let capture = MXLog.Capture(level: level)
        let marker = "log-capture-end-\(UUID().uuidString)"
        try await MXLog.$capture.withValue(capture) {
            try await body()
            MXLog.info(marker)
        }
        let text = capture.text
        try #require(text.contains(marker), "the log capture saw nothing; the assertions on it would prove nothing")
        return text
    }
}
