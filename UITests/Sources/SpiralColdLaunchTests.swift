//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 cold start): how long a cold launch takes to its first frame, the real app with no UI test
// screen, so the launch screen hands off as it does for a person. A launch in a Debug build on a simulator says little,
// so it runs only when asked: `TEST_RUNNER_SPIRAL_MEASURE_LAUNCH=1`, ideally with a Release build on a device.
//

import XCTest

@MainActor
class SpiralColdLaunchTests: XCTestCase {
    func testColdLaunchTime() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SPIRAL_MEASURE_LAUNCH"] == "1",
                          "Set TEST_RUNNER_SPIRAL_MEASURE_LAUNCH=1 to measure the cold launch.")
        
        // XCTest throws away the first launch and measures five more.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
