//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
@testable import Spiral
import Testing

@MainActor
struct UserIndicatorControllerTests {
    private var indicatorController: UserIndicatorController
    
    init() {
        indicatorController = UserIndicatorController()
    }
    
    @Test
    mutating func indicatorQueueing() {
        indicatorController.minimumDisplayDuration = 0.0
        
        indicatorController.submitIndicator(.init(id: "First", title: ""))
        indicatorController.submitIndicator(.init(id: "Second", title: ""))
        indicatorController.submitIndicator(.init(id: "Third", title: ""))
        
        #expect(indicatorController.indicatorQueue.count == 3)
        #expect(indicatorController.indicatorQueue[2].id == "Third")
        #expect(indicatorController.indicatorQueue[1].id == "Second")
        #expect(indicatorController.indicatorQueue[0].id == "First")
        
        indicatorController.retractIndicatorWithId("Second")
        
        #expect(indicatorController.indicatorQueue.count == 2)
        #expect(indicatorController.indicatorQueue[1].id == "Third")
        #expect(indicatorController.indicatorQueue[0].id == "First")
        
        indicatorController.retractAllIndicators()
        
        #expect(indicatorController.indicatorQueue.isEmpty)
    }
    
    @Test
    mutating func chainedPresentation() async throws {
        indicatorController.minimumDisplayDuration = 0.05
        indicatorController.nonPersistentDisplayDuration = 0.5
        
        indicatorController.submitIndicator(.init(id: "First", title: ""))
        indicatorController.submitIndicator(.init(id: "Second", title: ""))
        indicatorController.submitIndicator(.init(id: "Third", title: ""))
        
        #expect(indicatorController.activeIndicator?.id == "Third")
        
        let fulfillment = deferFulfillment(indicatorController.$activeIndicator,
                                           message: "Waiting for last indicator to be dismissed") { indicator in
            indicator?.id == "Second"
        }
        
        try await fulfillment.fulfill()
        
        #expect(indicatorController.indicatorQueue.count == 2)
        #expect(indicatorController.activeIndicator?.id == "Second")
    }
    
    @Test
    mutating func minimumDisplayDuration() async throws {
        indicatorController.minimumDisplayDuration = 0.05
        indicatorController.nonPersistentDisplayDuration = 0.5
        
        indicatorController.submitIndicator(.init(id: "First", title: ""))
        indicatorController.submitIndicator(.init(id: "Second", title: ""))
        indicatorController.submitIndicator(.init(id: "Third", title: ""))
        
        #expect(indicatorController.indicatorQueue.count == 3)
        
        var fulfillment = deferFulfillment(indicatorController.$activeIndicator,
                                           message: "Waiting for minimum display duration to pass") { indicator in
            indicator?.id == "First"
        }
        
        indicatorController.retractIndicatorWithId("Second")
        
        try await fulfillment.fulfill()
        
        #expect(indicatorController.indicatorQueue.count == 1)
        #expect(indicatorController.activeIndicator?.id == "First")
        
        fulfillment = deferFulfillment(indicatorController.$activeIndicator,
                                       message: "Waiting for last indicator to be dismissed") { indicator in
            indicator == nil
        }
        
        try await fulfillment.fulfill()
        
        #expect(indicatorController.indicatorQueue.isEmpty)
        #expect(indicatorController.activeIndicator == nil)
    }
    
    /// AGENT-PLATFORM (1.0.4): a toast that waits while covered keeps its whole time under a persistent loader and shows
    /// once the loader goes; a toast that doesn't wait runs out under it, as before.
    @Test
    mutating func toastWaitsWhileCovered() async throws {
        indicatorController.minimumDisplayDuration = 0.0
        indicatorController.nonPersistentDisplayDuration = 0.3
        
        indicatorController.submitIndicator(.init(id: "Waiting", title: "", waitsWhileCovered: true))
        indicatorController.submitIndicator(.init(id: "Loader", type: .modal, title: "", persistent: true))
        try await Task.sleep(for: .seconds(0.6))
        
        #expect(indicatorController.indicatorQueue.map(\.id) == ["Waiting", "Loader"], "its time stopped under the loader")
        
        indicatorController.retractIndicatorWithId("Loader")
        #expect(indicatorController.activeIndicator?.id == "Waiting", "it shows once the loader goes")
        
        let fulfillment = deferFulfillment(indicatorController.$activeIndicator,
                                           message: "Waiting for the toast's own time to pass") { $0 == nil }
        try await fulfillment.fulfill()
    }
    
    @Test
    mutating func toastRunsOutWhileCovered() async throws {
        indicatorController.minimumDisplayDuration = 0.0
        indicatorController.nonPersistentDisplayDuration = 0.3
        
        indicatorController.submitIndicator(.init(id: "Plain", title: ""))
        indicatorController.submitIndicator(.init(id: "Loader", type: .modal, title: "", persistent: true))
        try await Task.sleep(for: .seconds(0.6))
        
        #expect(indicatorController.indicatorQueue.map(\.id) == ["Loader"], "upstream behaviour is unchanged")
    }
}
