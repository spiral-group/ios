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
    
    @Test("The fullscreen cover sits above the root until it's removed")
    func fullScreenCover() {
        let rootCoordinator = SomeTestCoordinator()
        navigationRootCoordinator.setRootCoordinator(rootCoordinator)
        
        let fullScreenCoverCoordinator = SomeTestCoordinator()
        navigationRootCoordinator.setFullScreenCoverCoordinator(fullScreenCoverCoordinator)
        
        assertCoordinatorsEqual(rootCoordinator, navigationRootCoordinator.rootCoordinator)
        assertCoordinatorsEqual(fullScreenCoverCoordinator, navigationRootCoordinator.fullScreenCoverCoordinator)
        
        navigationRootCoordinator.setFullScreenCoverCoordinator(nil)
        
        assertCoordinatorsEqual(rootCoordinator, navigationRootCoordinator.rootCoordinator)
        #expect(navigationRootCoordinator.fullScreenCoverCoordinator == nil)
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
    
    /// AGENT-PLATFORM (1.0.5, operator 2026-12-13)
    @Test("A launch screen still up at the wait mark says «Loading» once, and the real screen still takes the focus")
    func slowLaunchSaysLoadingOnce() async throws {
        let clock = ManualClock()
        let voiceOver = HeardAnnouncements()
        let rootCoordinator = NavigationRootCoordinator(launchClock: clock, announce: { voiceOver.lines.append($0) })
        let launchScreen = SplashScreenCoordinator()
        rootCoordinator.setLaunchCoordinator(launchScreen)
        
        #expect(await clock.waitForScheduledSleep() == NavigationRootCoordinator.slowLaunchDelay)
        clock.advance(by: NavigationRootCoordinator.slowLaunchDelay - .milliseconds(1))
        #expect(voiceOver.lines.isEmpty, "it spoke before the wait mark")
        clock.advance(by: .milliseconds(1))
        try await waitFor { !voiceOver.lines.isEmpty }
        #expect(voiceOver.lines == [L10n.commonLoading])
        #expect(!clock.hasPendingSleep, "a second «Loading» is waiting")
        
        rootCoordinator.setRootCoordinator(SomeTestCoordinator())
        try await waitFor { rootCoordinator.launchCoordinator == nil }
        clock.advance(by: .seconds(60))
        await Task.yield()
        #expect(voiceOver.lines == [L10n.commonLoading], "it spoke again")
    }
    
    /// AGENT-PLATFORM (1.0.5, operator 2026-12-13)
    @Test("A start that hands off before the wait mark says nothing")
    func fastLaunchSaysNothing() async throws {
        let clock = ManualClock()
        let voiceOver = HeardAnnouncements()
        let rootCoordinator = NavigationRootCoordinator(launchClock: clock, announce: { voiceOver.lines.append($0) })
        rootCoordinator.setLaunchCoordinator(SplashScreenCoordinator())
        await clock.waitForScheduledSleep()
        
        rootCoordinator.setRootCoordinator(SomeTestCoordinator())
        try await waitFor { rootCoordinator.launchCoordinator == nil }
        try await waitFor { !clock.hasPendingSleep }
        clock.advance(by: NavigationRootCoordinator.slowLaunchDelay)
        await Task.yield()
        #expect(voiceOver.lines.isEmpty)
    }
    
    /// AGENT-PLATFORM (1.0.5): the hand-off waits for frames first; «Loading» must not land in that gap.
    @Test("A first root set just before the wait mark silences «Loading», though its hand-off hasn't started")
    func rootJustBeforeTheWaitMarkSaysNothing() async throws {
        let clock = ManualClock()
        let voiceOver = HeardAnnouncements()
        let rootCoordinator = NavigationRootCoordinator(launchClock: clock, announce: { voiceOver.lines.append($0) })
        let launchScreen = SplashScreenCoordinator()
        rootCoordinator.setLaunchCoordinator(launchScreen)
        await clock.waitForScheduledSleep()
        clock.advance(by: NavigationRootCoordinator.slowLaunchDelay - .milliseconds(1))
        
        rootCoordinator.setRootCoordinator(SomeTestCoordinator())
        #expect(!launchScreen.isHandingOff, "the test needs the hand-off still waiting for frames")
        clock.advance(by: .milliseconds(1))
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(voiceOver.lines.isEmpty, "«Loading» talked over the screen that was coming")
        
        try await waitFor { rootCoordinator.launchCoordinator == nil }
        #expect(voiceOver.lines.isEmpty)
    }
    
    @Test("Removing the fullscreen cover runs its dismissal callback")
    func fullScreenCoverDismissalCallback() async {
        let fullScreenCoverCoordinator = SomeTestCoordinator()
        
        await confirmation("Wait for callback") { confirm in
            navigationRootCoordinator.setFullScreenCoverCoordinator(fullScreenCoverCoordinator) {
                confirm()
            }
            
            navigationRootCoordinator.setFullScreenCoverCoordinator(nil)
        }
    }
    
    // MARK: - Stopping
    
    @Test("Stopping tears down the root and everything presented over it")
    func stop() {
        let rootCoordinator = StopTrackingCoordinator()
        let sheetCoordinator = StopTrackingCoordinator()
        let fullScreenCoverCoordinator = StopTrackingCoordinator()
        let overlayCoordinator = StopTrackingCoordinator()
        
        navigationRootCoordinator.setRootCoordinator(rootCoordinator)
        navigationRootCoordinator.setSheetCoordinator(sheetCoordinator)
        navigationRootCoordinator.setFullScreenCoverCoordinator(fullScreenCoverCoordinator)
        navigationRootCoordinator.setOverlayCoordinator(overlayCoordinator)
        
        navigationRootCoordinator.stop()
        
        #expect(rootCoordinator.didStop)
        #expect(sheetCoordinator.didStop)
        #expect(fullScreenCoverCoordinator.didStop)
        #expect(overlayCoordinator.didStop)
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
    
    // AGENT-PLATFORM (1.0.5): with no display (an app launched in the background) the frames never tick.
    @Test("A wait for on-time frames ends at its limit when no frame ticks")
    func onTimeFramesEndAtTheirLimit() async throws {
        let ended = EndFlag()
        Task {
            await OnTimeFrames.wait(atMost: .milliseconds(50), countsFrames: false)
            ended.value = true
        }
        for _ in 0..<300 where !ended.value {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ended.value)
    }
}

/// AGENT-PLATFORM (1.0.5): whether a wait ended.
private final class EndFlag {
    var value = false
}

/// What VoiceOver would have announced.
private final class HeardAnnouncements {
    var lines: [String] = []
}

private class SomeTestCoordinator: CoordinatorProtocol {
    let id = UUID()
}

private class StopTrackingCoordinator: CoordinatorProtocol {
    private(set) var didStop = false
    
    func stop() {
        didStop = true
    }
}
