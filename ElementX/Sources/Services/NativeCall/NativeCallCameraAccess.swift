//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import AVFoundation
import UIKit

/// What a call does about a camera that is to come on, from iOS's permission and whether the question can be seen.
///
/// Nobody else asks: LiveKit starts the capture without the permission, and iOS then gives black frames, which the other side
/// sees as a camera that is on.
nonisolated enum NativeCallCameraStep: Equatable {
    case goOn
    case ask
    /// Nobody was asked yet, and iOS can't show its question now: the camera stays off until it can.
    case askLater
    case stayOff

    /// iOS shows its question over an active app only: not on a locked phone, nor under another app. A call minimised to its bar
    /// doesn't ask either: the camera would wait until the call is seen anyway.
    init(permission: AVAuthorizationStatus, isAppActive: Bool, isCallSeen: Bool) {
        switch permission {
        case .authorized: self = .goOn
        case .notDetermined: self = isAppActive && isCallSeen ? .ask : .askLater
        default: self = .stayOff
        }
    }
}

/// iOS's camera permission, behind a seam: a test can neither set it nor answer the question.
struct NativeCallCameraAccess {
    var permission: () -> AVAuthorizationStatus
    var isAppActive: () -> Bool
    var request: () async -> Bool

    /// A test run replaces it with `granted`.
    static var system = NativeCallCameraAccess(permission: { AVCaptureDevice.authorizationStatus(for: .video) },
                                               isAppActive: { UIApplication.shared.applicationState == .active },
                                               request: { await AVCaptureDevice.requestAccess(for: .video) })

    static let granted = NativeCallCameraAccess(permission: { .authorized }, isAppActive: { true }, request: { true })
}
