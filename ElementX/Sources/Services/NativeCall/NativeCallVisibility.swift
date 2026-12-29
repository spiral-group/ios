//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): whether the person can see the call, and what our camera does about it. One rule
// (`~/Projects/docs/DESIGNS/call-pip-and-camera-both-apps.md`): the camera sends only while the call can be seen,
// on its full screen or in the floating window. Minimised to the bar inside the app, nothing shows the picture, so
// the camera pauses; seen again, a camera that was on comes back by itself, and one the person turned off stays off.
// Outside the app the window keeps our camera sending while it can really run there (multitasking camera access,
// operator 2026-12-17 «Так, у 1.0.5»); a locked phone or a call nobody can see pauses it.

import Foundation

/// The call is in front of the person: its full screen, or the floating window (up, or asked for and on its way),
/// while the app is active. Outside the app (home, another app, a window AVKit opens on the way out, which starts while
/// the app is already inactive) only the window counts, and only while our camera can run there: otherwise iOS stops
/// the capture, so the camera pauses and the peer sees it off, not a frozen frame (the design's rule 2). A locked
/// phone interrupts the capture, so it never counts. The app in front under its own lock doesn't show its screens
/// yet. Read on each change and when the app enters the background or
/// becomes active, not when it resigns, so a Control Center pull over the full screen pauses nothing.
struct NativeCallVisibility: Equatable {
    var isFullScreen: Bool
    var isWindowShowing: Bool
    var isAppActive = true
    /// The app's own lock stands before its screens: the PIN pad, or the cover under Face ID. The floating window is over it.
    var isBehindAppLock = false
    /// Our camera can keep sending outside the app: multitasking camera access is on for its capture and the capture
    /// hasn't been interrupted there (a lock, another app taking the camera). The session fills it in.
    var canCameraRunOutside = false

    var isSeen: Bool {
        if isAppActive {
            return isFullScreen && !isBehindAppLock || isWindowShowing
        }
        return isWindowShowing && canCameraRunOutside
    }
}

/// What the camera does when the call's visibility, its hold or the camera changes. The pause is kept apart from the
/// person's own choice: only a camera the pause turned off is turned back on.
enum NativeCallCameraVisibilityStep: Equatable {
    case none
    /// The call can't be seen and the camera is on: turn it off and remember that the pause did it.
    case pause
    /// The call is seen again and the pause had turned the camera off: turn it back on.
    case resume

    /// A hold owns the camera while it lasts (it mutes everything and restores the person's own camera after), so
    /// nothing happens under it.
    static func next(isSeen: Bool, isHeld: Bool, isCameraOn: Bool, isPaused: Bool) -> Self {
        guard !isHeld else { return .none }
        if isSeen {
            return isPaused ? .resume : .none
        }
        // A camera still on under a pause is one whose turn-off failed or was undone: it is paused again.
        return isCameraOn ? .pause : .none
    }
}
