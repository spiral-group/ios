//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import AVFoundation
import UIKit

/// What a call does about the microphone, from iOS's permission and whether the app is in front.
///
/// WebRTC asked by itself until LiveKit 2.21.0. Now its engine refuses to start for a microphone nobody allowed, and
/// playback goes with it: a call joined that way hears nothing either. Without the permission a call is joined muted.
nonisolated enum NativeCallMicrophoneStep: Equatable {
    case goOn
    case ask
    case joinMuted

    /// iOS shows its question over an active app only: not on a locked phone, nor under another app.
    init(permission: AVAuthorizationStatus, isAppActive: Bool) {
        switch permission {
        case .authorized: self = .goOn
        case .notDetermined: self = isAppActive ? .ask : .joinMuted
        default: self = .joinMuted
        }
    }
}

/// iOS's microphone permission, behind a seam: a test can neither set it nor answer the question.
struct NativeCallMicrophoneAccess {
    var permission: () -> AVAuthorizationStatus
    var isAppActive: () -> Bool
    var request: () async -> Bool

    /// Whether the microphone may be turned on now, asking if nobody was asked yet. Returns once iOS's question is closed.
    func isAllowed() async -> Bool {
        switch NativeCallMicrophoneStep(permission: permission(), isAppActive: isAppActive()) {
        case .goOn: true
        case .ask: await request()
        case .joinMuted: false
        }
    }

    /// A test run replaces it with `granted`.
    static var system = NativeCallMicrophoneAccess(permission: { AVCaptureDevice.authorizationStatus(for: .audio) },
                                                   isAppActive: { UIApplication.shared.applicationState == .active },
                                                   request: { await AVCaptureDevice.requestAccess(for: .audio) })

    static let granted = NativeCallMicrophoneAccess(permission: { .authorized }, isAppActive: { true }, request: { true })
}
