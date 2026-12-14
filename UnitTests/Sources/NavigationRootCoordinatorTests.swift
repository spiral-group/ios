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
struct NavigationRootCoordinatorTests {
    private var navigationRootCoordinator: NavigationRootCoordinator
    
    init() {
        navigationRootCoordinator = NavigationRootCoordinator()
    }
    
    @Test("Setting a root replaces the previous one")
    func rootChanges() {
        #expect(navigationRootCoordinator.rootCoordinator == nil)
        
        let firstRootCoordinator = SomeTestCoordinator()
        navigationRootCoordinator.setRootCoordinator(firstRootCoordinator)
        
        assertCoordinatorsEqual(firstRootCoordinator, navigationRootCoordinator.rootCoordinator)
        
        let secondRootCoordinator = SomeTestCoordinator()
        navigationRootCoordinator.setRootCoordinator(secondRootCoordinator)
        
        assertCoordinatorsEqual(secondRootCoordinator, navigationRootCoordinator.rootCoordinator)
    }
    
    /// AGENT-PLATFORM (1.0.3): the cover stays while the root changes beneath it.
    @Test
    func coverOutlivesRootChanges() {
        let cover = SomeTestCoordinator()
        navigationRootCoordinator.setRootCoordinator(SomeTestCoordinator())
        navigationRootCoordinator.setCoverCoordinator(cover)
        
        let newRoot = SomeTestCoordinator()
        navigationRootCoordinator.setRootCoordinator(newRoot)
        assertCoordinatorsEqual(newRoot, navigationRootCoordinator.rootCoordinator)
        assertCoordinatorsEqual(cover, navigationRootCoordinator.coverCoordinator)
        
        navigationRootCoordinator.setCoverCoordinator(nil)
        #expect(navigationRootCoordinator.coverCoordinator == nil)
        assertCoordinatorsEqual(newRoot, navigationRootCoordinator.rootCoordinator)
    }
    
    @Test("The overlay sits above the root and stays across presentation mode changes")
    func overlay() {
        let rootCoordinator = SomeTestCoordinator()
        navigationRootCoordinator.setRootCoordinator(rootCoordinator)
        
        let overlayCoordinator = SomeTestCoordinator()
        navigationRootCoordinator.setOverlayCoordinator(overlayCoordinator)
        
        assertCoordinatorsEqual(rootCoordinator, navigationRootCoordinator.rootCoordinator)
        assertCoordinatorsEqual(overlayCoordinator, navigationRootCoordinator.overlayCoordinator)
        
        // The coordinator should still be retained when changing the presentation mode.
        navigationRootCoordinator.setOverlayPresentationMode(.minimized)
        assertCoordinatorsEqual(overlayCoordinator, navigationRootCoordinator.overlayCoordinator)
        navigationRootCoordinator.setOverlayPresentationMode(.fullScreen)
        assertCoordinatorsEqual(overlayCoordinator, navigationRootCoordinator.overlayCoordinator)
        
        navigationRootCoordinator.setOverlayCoordinator(nil)
        
        assertCoordinatorsEqual(rootCoordinator, navigationRootCoordinator.rootCoordinator)
        #expect(navigationRootCoordinator.overlayCoordinator == nil)
    }
    
    @Test("Changing the root keeps the overlay")
    func overlaySurvivesRootChanges() async {
        let overlayCoordinator = SomeTestCoordinator()
        await waitForConfirmation("Changing the root must not tear the overlay down", expectedCount: 0, timeout: .seconds(1)) { confirmation in
            navigationRootCoordinator.setOverlayCoordinator(overlayCoordinator) { confirmation() }
            navigationRootCoordinator.setRootCoordinator(SomeTestCoordinator())
            navigationRootCoordinator.setRootCoordinator(nil)
        }
        assertCoordinatorsEqual(overlayCoordinator, navigationRootCoordinator.overlayCoordinator)
    }
    
    // MARK: - Dismissal Callbacks
    
    @Test("Replacing the root runs its dismissal callback")
    func replacementDismissalCallbacks() async {
        #expect(navigationRootCoordinator.rootCoordinator == nil)
        
        let rootCoordinator = SomeTestCoordinator()
        
        await confirmation("Wait for callback") { confirm in
            navigationRootCoordinator.setRootCoordinator(rootCoordinator) {
                confirm()
            }
            
            navigationRootCoordinator.setRootCoordinator(nil)
        }
    }
    
    @Test("Removing the overlay runs its dismissal callback")
    func overlayDismissalCallback() async {
        let overlayCoordinator = SomeTestCoordinator()
        
        await confirmation("Wait for callback") { confirm in
            navigationRootCoordinator.setOverlayCoordinator(overlayCoordinator) {
                confirm()
            }
            
            navigationRootCoordinator.setOverlayCoordinator(nil)
        }
    }
    
    @Test("Changing the overlay's presentation mode doesn't run its dismissal callback")
    func overlayDismissalCallbackWhenChangingMode() async {
        let overlayCoordinator = SomeTestCoordinator()
        
        await waitForConfirmation("Callback should not be called when just changing mode",
                                  expectedCount: 0,
                                  timeout: .seconds(1)) { confirmation in
            navigationRootCoordinator.setOverlayCoordinator(overlayCoordinator) {
                confirmation()
            }
            
            navigationRootCoordinator.setOverlayPresentationMode(.minimized)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4 cold start)
    @Test("The launch screen stays over a cleared root, hands off to the first root and then goes")
    func launchScreenHandsOffToTheFirstRoot() async throws {
        let launchScreen = SplashScreenCoordinator()
        navigationRootCoordinator.setLaunchCoordinator(launchScreen)
        #expect(navigationRootCoordinator.launchCoordinator === launchScreen)
        #expect(navigationRootCoordinator.launchLogoLanding.isAwaitingLogo, "the first screen's logo shows before the launch logo lands")
        
        navigationRootCoordinator.setRootCoordinator(nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(navigationRootCoordinator.launchCoordinator === launchScreen, "a cleared root took the launch screen away")
        #expect(!launchScreen.isHandingOff)
        
        let firstRoot = SomeTestCoordinator()
        navigationRootCoordinator.setRootCoordinator(firstRoot)
        assertCoordinatorsEqual(firstRoot, navigationRootCoordinator.rootCoordinator)
        #expect(navigationRootCoordinator.launchCoordinator === launchScreen, "the launch screen went before handing off")
        
        try await waitFor { launchScreen.isHandingOff }
        #expect(navigationRootCoordinator.launchCoordinator === launchScreen, "the launch screen went while handing off")
        
        try await waitFor { navigationRootCoordinator.launchCoordinator == nil }
        #expect(!navigationRootCoordinator.launchLogoLanding.isAwaitingLogo)
        assertCoordinatorsEqual(firstRoot, navigationRootCoordinator.rootCoordinator)
    }
    
    /// AGENT-PLATFORM (1.0.4 cold start)
    @Test("A root set while the launch screen hands off keeps the one hand-off")
    func secondRootDuringHandOff() async throws {
        let launchScreen = SplashScreenCoordinator()
        navigationRootCoordinator.setLaunchCoordinator(launchScreen)
        navigationRootCoordinator.setRootCoordinator(SomeTestCoordinator())
        try await waitFor { launchScreen.isHandingOff }
        
        let secondRoot = SomeTestCoordinator()
        navigationRootCoordinator.setRootCoordinator(secondRoot)
        
        try await waitFor { navigationRootCoordinator.launchCoordinator == nil }
        assertCoordinatorsEqual(secondRoot, navigationRootCoordinator.rootCoordinator)
    }
    
    /// AGENT-PLATFORM (1.0.4 cold start)
    @Test("Roots set before the hand-off starts share one hand-off, which plays in full and reveals the newest")
    func secondRootBeforeHandOff() async throws {
        let launchScreen = SplashScreenCoordinator()
        navigationRootCoordinator.setLaunchCoordinator(launchScreen)
        navigationRootCoordinator.setRootCoordinator(SomeTestCoordinator())
        let secondRoot = SomeTestCoordinator()
        navigationRootCoordinator.setRootCoordinator(secondRoot)
        #expect(!launchScreen.isHandingOff)
        
        try await waitFor { launchScreen.isHandingOff }
        let handOffStart = ContinuousClock.now
        try await waitFor { navigationRootCoordinator.launchCoordinator == nil }
        #expect(ContinuousClock.now - handOffStart >= .seconds(SplashScreenCoordinator.handOffDuration) - .milliseconds(30),
                "the launch screen went before its hand-off played")
        assertCoordinatorsEqual(secondRoot, navigationRootCoordinator.rootCoordinator)
    }
    
    // MARK: - Private
    
    private func waitFor(attempts: Int = 200, _ condition: () -> Bool) async throws {
        for _ in 0..<attempts where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
    
    private func assertCoordinatorsEqual(_ lhs: CoordinatorProtocol?, _ rhs: CoordinatorProtocol?) {
        guard let lhs = lhs as? SomeTestCoordinator,
              let rhs = rhs as? SomeTestCoordinator else {
            Issue.record("Coordinators are not the same")
            return
        }
        
        #expect(lhs.id == rhs.id)
    }
}

private class SomeTestCoordinator: CoordinatorProtocol {
    let id = UUID()
}
