//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 low defect #30, W3 Q8): whether a chat is the screen on top of its navigation stack, as the
// room's flow tells its timeline. A screen pushed over it, a sheet or a full-screen cover means a row arriving isn't
// watched, so it gets "New". 1.0.4 (defect #30's remainder): so does the call screen full screen over the tabs, or
// another tab, which the flow hears through `isShowing`.
//

import Foundation
import Observation

@MainActor
final class ChatOnTopObserver {
    private let stack: NavigationStackCoordinator
    private weak var screen: (any CoordinatorProtocol)?
    private let isShowing: () -> Bool
    private let onChange: (Bool) -> Void
    private var isOnTop: Bool?

    /// Tells `onChange` at once, and again after every change to the stack or to `isShowing`, for as long as this and the
    /// screen live. `isShowing` says whether the stack's screens are in front of the person (its tab selected, no call
    /// screen over the tabs); it must read observable state, so that a change to it is heard.
    init(stack: NavigationStackCoordinator,
         screen: any CoordinatorProtocol,
         isShowing: @escaping () -> Bool = { true },
         onChange: @escaping (Bool) -> Void) {
        self.stack = stack
        self.screen = screen
        self.isShowing = isShowing
        self.onChange = onChange
        observe()
    }

    /// The screen is the top of the stack, and neither the stack nor the split it presents through shows a sheet or a
    /// full-screen cover.
    static func isOnTop(_ screen: any CoordinatorProtocol, in stack: NavigationStackCoordinator) -> Bool {
        let topCoordinator = stack.stackCoordinators.last ?? stack.rootCoordinator
        return topCoordinator === screen && stack.sheetCoordinator == nil && stack.fullScreenCoverCoordinator == nil
    }

    private func observe() {
        guard let screen else { return }
        let isOnTop = withObservationTracking {
            // Both are read every time, so a change to either is heard whatever the other says.
            let isShowing = isShowing()
            let isOnTopOfStack = Self.isOnTop(screen, in: stack)
            return isShowing && isOnTopOfStack
        } onChange: { [weak self] in
            // Called before the change lands, so the stack is read again a turn later.
            Task { @MainActor [weak self] in self?.observe() }
        }
        guard isOnTop != self.isOnTop else { return }
        self.isOnTop = isOnTop
        onChange(isOnTop)
    }
}
