//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import UIKit

/// AGENT-PLATFORM (1.0.4 cold start): starts the session restore when the first scene enters the foreground, ahead of
/// its first frame, on a launch that `LaunchRestorePolicy` allows; once, whatever it decides. Otherwise `start()`, from
/// the scene's `task` or the background task handlers, stays responsible, as upstream.
final class EarlySessionRestore {
    private var cancellable: AnyCancellable?
    
    /// - Parameters:
    ///   - foregroundEntries: `UIScene.willEnterForegroundNotification` posts, delivered on the main thread; only the
    ///     first one counts.
    ///   - hasAccounts: whether an account is on the phone.
    ///   - isProtectedDataAvailable: whether the protected data is readable.
    ///   - start: starts the restore, given the scene entering the foreground.
    init(foregroundEntries: some Publisher<Notification, Never>,
         hasAccounts: @escaping () -> Bool,
         isProtectedDataAvailable: @escaping () -> Bool,
         start: @escaping (UIWindowScene?) -> Void) {
        cancellable = foregroundEntries
            .first()
            .sink { notification in
                MainActor.assumeIsolated {
                    let isProtectedDataAvailable = isProtectedDataAvailable()
                    guard LaunchRestorePolicy.startsRestoreEarly(hasAccounts: hasAccounts(),
                                                                 isSceneEnteringForeground: true,
                                                                 isProtectedDataAvailable: isProtectedDataAvailable) else {
                        MXLog.info("Session restore waits for start (protected data: \(isProtectedDataAvailable))")
                        return
                    }
                    start(notification.object as? UIWindowScene)
                }
            }
    }
}
