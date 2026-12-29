//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import Testing
import UIKit

struct LaunchRestorePolicyTests {
    @Test
    func foregroundLaunchWithAnAccountRestoresEarly() {
        #expect(LaunchRestorePolicy.startsRestoreEarly(hasAccounts: true, isSceneEnteringForeground: true, isProtectedDataAvailable: true))
    }
    
    @Test
    func backgroundLaunchWaitsForStart() {
        #expect(!LaunchRestorePolicy.startsRestoreEarly(hasAccounts: true, isSceneEnteringForeground: false, isProtectedDataAvailable: true))
    }
    
    @Test
    func lockedPhoneWaitsForStart() {
        #expect(!LaunchRestorePolicy.startsRestoreEarly(hasAccounts: true, isSceneEnteringForeground: true, isProtectedDataAvailable: false))
    }
    
    @Test
    func noAccountTakesTheAuthenticationPath() {
        #expect(!LaunchRestorePolicy.startsRestoreEarly(hasAccounts: false, isSceneEnteringForeground: true, isProtectedDataAvailable: true))
        #expect(LaunchRestorePolicy.startEvent(state: .initial, hasAccounts: false) == .startWithAuthentication)
    }
    
    @Test
    func startRestoresWhenNothingStartedEarly() {
        #expect(LaunchRestorePolicy.startEvent(state: .initial, hasAccounts: true) == .startWithExistingSession)
    }
    
    @Test(arguments: [AppCoordinatorStateMachine.State.restoringSession, .running])
    func startDoesNothingAfterAnEarlyRestore(state: AppCoordinatorStateMachine.State) {
        #expect(LaunchRestorePolicy.startEvent(state: state, hasAccounts: true) == nil)
    }
    
    // MARK: - The cached rooms (1.0.5)
    
    @Test(arguments: [UIScene.ActivationState.foregroundInactive, .foregroundActive])
    func aForegroundLaunchWaitsForItsCachedRooms(state: UIScene.ActivationState) {
        #expect(LaunchRestorePolicy.waitsForCachedRooms(sceneStates: [state], isCallInProgress: false))
    }
    
    @Test
    func aCallNeverWaitsForCachedRooms() {
        #expect(!LaunchRestorePolicy.waitsForCachedRooms(sceneStates: [.foregroundActive], isCallInProgress: true))
    }
    
    @Test(arguments: [[], [UIScene.ActivationState.background], [.unattached]])
    func aBackgroundLaunchDoesNotWaitForCachedRooms(states: [UIScene.ActivationState]) {
        #expect(!LaunchRestorePolicy.waitsForCachedRooms(sceneStates: states, isCallInProgress: false))
    }
}
