//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import UIKit

/// AGENT-PLATFORM (1.0.4 cold start): when a launch starts restoring the accounts on the phone.
enum LaunchRestorePolicy {
    /// Whether `AppCoordinator` starts the restore itself, ahead of `start()`, so it overlaps the scene's first frame.
    ///
    /// Only a launch into the foreground with the protected data readable does: the first scene entering the foreground
    /// is the sign. A background launch (PushKit, a silent push, a notification action, a background task) connects no
    /// scene, and it may find the phone locked or the stores held by the notification extension, where a failed restore
    /// deletes the session; it keeps upstream's path, where `start()` or the background task handlers start the restore.
    static func startsRestoreEarly(hasAccounts: Bool, isSceneEnteringForeground: Bool, isProtectedDataAvailable: Bool) -> Bool {
        hasAccounts && isSceneEnteringForeground && isProtectedDataAvailable
    }
    
    /// AGENT-PLATFORM (1.0.5): whether the first account is shown only once its cached rooms are in (at most 250 ms,
    /// `UserSessionManager`): only for a person looking at the launch logo, never while a call rings or runs.
    static func waitsForCachedRooms(sceneStates: [UIScene.ActivationState], isCallInProgress: Bool) -> Bool {
        !isCallInProgress && sceneStates.contains { $0 == .foregroundActive || $0 == .foregroundInactive }
    }
    
    /// The event `start()` sends: none once the coordinator has left `.initial`, as after a restore started early;
    /// otherwise upstream's choice, authentication without an account and the restore with one.
    static func startEvent(state: AppCoordinatorStateMachine.State, hasAccounts: Bool) -> AppCoordinatorStateMachine.Event? {
        guard state == .initial else { return nil }
        return hasAccounts ? .startWithExistingSession : .startWithAuthentication
    }
}
