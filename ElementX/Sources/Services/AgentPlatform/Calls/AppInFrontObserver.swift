//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, the Calls tab): whether what the app draws is before the person's eyes: not in the background,
// and not under the app lock. A list of calls left «on the screen» there would mark missed calls seen on every device for
// whoever holds the phone.
//

import Combine
import UIKit

/// The lock is a window over the main one (`WindowManager.switchToAlternate`), up from the moment the app resigns active
/// until it is unlocked. The window's own visibility is read, so nothing of Element's lock is changed.
final class AppInFrontObserver {
    private let windowManager: WindowManagerProtocol
    private let onChange: (Bool) -> Void
    private var isInBackground: Bool
    private var cancellables = Set<AnyCancellable>()
    
    private(set) var isInFront = false
    
    /// Tells `onChange` at each change, within the system's own call, so the app isn't suspended before it.
    init(windowManager: WindowManagerProtocol,
         isInBackground: Bool = UIApplication.shared.applicationState == .background,
         notificationCenter: NotificationCenter = .default,
         onChange: @escaping (Bool) -> Void) {
        self.windowManager = windowManager
        self.isInBackground = isInBackground
        self.onChange = onChange
        isInFront = !isInBackground && !isLockShown
        
        notificationCenter.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.setInBackground(true) }
            .store(in: &cancellables)
        notificationCenter.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in self?.setInBackground(false) }
            .store(in: &cancellables)
        Publishers.Merge(notificationCenter.publisher(for: UIWindow.didBecomeVisibleNotification),
                         notificationCenter.publisher(for: UIWindow.didBecomeHiddenNotification))
            .sink { [weak self] notification in
                guard let self, let window = notification.object as? UIWindow, window === windowManager.alternateWindow else { return }
                update()
            }
            .store(in: &cancellables)
    }
    
    private var isLockShown: Bool {
        windowManager.alternateWindow.map { !$0.isHidden } ?? false
    }
    
    private func setInBackground(_ isInBackground: Bool) {
        self.isInBackground = isInBackground
        update()
    }
    
    private func update() {
        let isInFront = !isInBackground && !isLockShown
        guard isInFront != self.isInFront else { return }
        self.isInFront = isInFront
        onChange(isInFront)
    }
}
