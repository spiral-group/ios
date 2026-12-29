//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import Testing

// AGENT-PLATFORM (1.0.5): the one rule both apps follow (`DESIGNS/call-pip-and-camera-both-apps.md`): our camera
// sends only while the person can see the call.
struct NativeCallVisibilityTests {
    @Test
    func theCallIsSeenOnItsFullScreenOrInTheWindow() {
        #expect(NativeCallVisibility(isFullScreen: true, isWindowShowing: false).isSeen)
        #expect(NativeCallVisibility(isFullScreen: false, isWindowShowing: true).isSeen)
        #expect(!NativeCallVisibility(isFullScreen: false, isWindowShowing: false).isSeen, "the bar shows no picture")
    }

    /// A window AVKit opens by itself as the person swipes home from the bar (it starts while the app is inactive)
    /// must not bring the camera back, and a phone locked on the full screen must not leave the peer a frozen frame.
    @Test
    func theCallCountsAsSeenOnlyWhileTheAppIsActive() {
        #expect(!NativeCallVisibility(isFullScreen: false, isWindowShowing: true, isAppActive: false).isSeen)
        #expect(!NativeCallVisibility(isFullScreen: true, isWindowShowing: false, isAppActive: false).isSeen)
        #expect(NativeCallVisibility(isFullScreen: true, isWindowShowing: false, isAppActive: true).isSeen)
        #expect(NativeCallVisibility(isFullScreen: false, isWindowShowing: true, isAppActive: true).isSeen)
    }

    /// Outside the app the window counts as seen only while our camera can really run there (operator, 2026-12-17,
    /// «Так, у 1.0.5»): multitasking camera access on and the capture not interrupted (a lock, another app taking the
    /// camera). The full screen behind a locked phone or home never counts.
    @Test
    func theWindowOutsideTheAppIsSeenOnlyWhileTheCameraCanRunThere() {
        #expect(NativeCallVisibility(isFullScreen: false, isWindowShowing: true, isAppActive: false, canCameraRunOutside: true).isSeen)
        #expect(!NativeCallVisibility(isFullScreen: false, isWindowShowing: true, isAppActive: false, canCameraRunOutside: false).isSeen)
        #expect(!NativeCallVisibility(isFullScreen: true, isWindowShowing: false, isAppActive: false, canCameraRunOutside: true).isSeen,
                "a locked phone on the full screen shows nothing")
        #expect(!NativeCallVisibility(isFullScreen: false, isWindowShowing: false, isAppActive: false, canCameraRunOutside: true).isSeen,
                "home without the window shows nothing")
        #expect(!NativeCallVisibility(isFullScreen: false, isWindowShowing: false, isAppActive: true, canCameraRunOutside: true).isSeen,
                "the bar shows no picture")
    }

    @Test
    func theCameraPausesOnlyWhenItIsOnAndTheCallCantBeSeen() {
        #expect(NativeCallCameraVisibilityStep.next(isSeen: false, isHeld: false, isCameraOn: true, isPaused: false) == .pause)
        #expect(NativeCallCameraVisibilityStep.next(isSeen: false, isHeld: false, isCameraOn: false, isPaused: false) == .none,
                "a camera the person turned off has nothing to pause")
        #expect(NativeCallCameraVisibilityStep.next(isSeen: false, isHeld: false, isCameraOn: false, isPaused: true) == .none)
        #expect(NativeCallCameraVisibilityStep.next(isSeen: false, isHeld: false, isCameraOn: true, isPaused: true) == .pause,
                "a camera still on under a pause (a failed turn-off, a late turn-on) is paused again")
        #expect(NativeCallCameraVisibilityStep.next(isSeen: true, isHeld: false, isCameraOn: true, isPaused: false) == .none)
    }

    @Test
    func onlyACameraThePauseTurnedOffComesBack() {
        #expect(NativeCallCameraVisibilityStep.next(isSeen: true, isHeld: false, isCameraOn: false, isPaused: true) == .resume)
        #expect(NativeCallCameraVisibilityStep.next(isSeen: true, isHeld: false, isCameraOn: false, isPaused: false) == .none,
                "the person's own turn-off stays")
    }

    @Test
    func aHoldOwnsTheCamera() {
        for isSeen in [true, false] {
            for isCameraOn in [true, false] {
                for isPaused in [true, false] {
                    #expect(NativeCallCameraVisibilityStep.next(isSeen: isSeen, isHeld: true, isCameraOn: isCameraOn, isPaused: isPaused) == .none)
                }
            }
        }
    }
}
