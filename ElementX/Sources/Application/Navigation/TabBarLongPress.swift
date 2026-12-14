//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import SwiftUI

/// Whether a long press on the iPhone tab bar is on a given tab (1.0.4, multi-account iOS-5: the accounts on the
/// Settings tab). Pure, so the tests can feed it frames.
enum TabBarLongPressHitTest {
    /// How far outside its button a press still counts as on the tab: above and below it, and past the bar's outer edge,
    /// never into the next tab.
    static let slop: CGFloat = 8

    /// Whether `point`, in the bar's coordinates, is on the tab at `index` of `tabCount`.
    ///
    /// With one button frame per tab, the press is on the tab whose button (widened by ``slop``) holds it; the buttons
    /// stand in reading order, so right to left the first tab is the rightmost. Otherwise, as when the bar's buttons
    /// weren't found, only the last tab answers, from the bar's last quarter in the reading direction.
    static func isPress(at point: CGPoint,
                        onTabAt index: Int,
                        of tabCount: Int,
                        buttonFrames: [CGRect],
                        barBounds: CGRect,
                        layoutDirection: UIUserInterfaceLayoutDirection) -> Bool {
        guard index >= 0, index < tabCount else { return false }
        let isRightToLeft = layoutDirection == .rightToLeft

        if buttonFrames.count == tabCount {
            let leftToRight = buttonFrames.sorted { $0.minX < $1.minX }
            let readingOrder = isRightToLeft ? Array(leftToRight.reversed()) : leftToRight
            var frame = readingOrder[index].insetBy(dx: 0, dy: -slop)
            // Only the bar's outer edges widen: the first tab's leading side and the last tab's trailing side.
            let widensLeft = isRightToLeft ? index == tabCount - 1 : index == 0
            let widensRight = isRightToLeft ? index == 0 : index == tabCount - 1
            if widensLeft {
                frame.origin.x -= slop
                frame.size.width += slop
            }
            if widensRight {
                frame.size.width += slop
            }
            return frame.contains(point)
        }

        guard index == tabCount - 1, barBounds.contains(point) else { return false }
        let quarter = barBounds.width / 4
        return isRightToLeft ? point.x <= barBounds.minX + quarter : point.x >= barBounds.maxX - quarter
    }
}

/// One long press on a `UITabBar`, for one of its tabs. It is recognised alongside the bar's own gestures and lets its
/// touches through, so a tap still selects a tab and iOS 26's glass bubble still drags between tabs; it answers only
/// when the press begins on its tab. The same tab's button gets an accessibility action, as VoiceOver can't long-press.
/// Probed in the call lab's Accounts stage on iOS 27 and iOS 18 (`DECISIONS.md`, 2026-11-30).
@MainActor
final class TabBarLongPress: NSObject, UIGestureRecognizerDelegate {
    struct Target {
        /// The tab's place among the bar's tabs, and their number.
        let index: Int
        let tabCount: Int
        /// The tab's title: its button carries it as its accessibility label.
        let title: String
        let accessibilityActionName: String
        /// The press began on the tab.
        let onBegan: () -> Void
        /// A press that began on the tab ended, however it ended.
        let onEnded: () -> Void
    }

    static let recognizerName = "spiral.tab-bar-long-press"
    static let minimumPressDuration: TimeInterval = 0.45
    static let allowableMovement: CGFloat = 10

    private weak var tabBar: UITabBar?
    private weak var recognizer: UILongPressGestureRecognizer?
    /// The tab's buttons carrying the VoiceOver action: the bar draws a tab's button twice under iOS 26's glass lens.
    private let accessibleButtons = NSHashTable<UIView>.weakObjects()
    private var target: Target?
    private var isPressOnTarget = false

    /// The bar the long press goes on, with the target it has. Another bar takes it from the previous one.
    func attach(to tabBar: UITabBar) {
        guard self.tabBar !== tabBar else { return }
        remove()
        self.tabBar = tabBar
        if let target {
            update(target: target)
        }
    }

    /// Puts the long press on the attached bar for `target`, or takes it off with `nil`.
    func update(target: Target?) {
        guard let target else {
            remove()
            self.target = nil
            return
        }
        self.target = target
        guard let tabBar else { return }
        if recognizer == nil {
            MXLog.info("Installing the long press on tab \(target.index + 1) of \(target.tabCount).")
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
            press.name = Self.recognizerName
            press.minimumPressDuration = Self.minimumPressDuration
            press.allowableMovement = Self.allowableMovement
            press.cancelsTouchesInView = false
            press.delegate = self
            tabBar.addGestureRecognizer(press)
            recognizer = press
        }
        updateAccessibilityAction(on: tabBar, for: target)
    }

    /// Answers a press that began at `point` in the bar: on the target's tab, its `onBegan`. Returns whether it was on it.
    @discardableResult
    func pressBegan(at point: CGPoint, in tabBar: UITabBar) -> Bool {
        guard let target else { return false }
        let isOnTarget = TabBarLongPressHitTest.isPress(at: point,
                                                        onTabAt: target.index,
                                                        of: target.tabCount,
                                                        buttonFrames: Self.tabButtons(in: tabBar).map { $0.convert($0.bounds, to: tabBar) },
                                                        barBounds: tabBar.bounds,
                                                        layoutDirection: tabBar.effectiveUserInterfaceLayoutDirection)
        guard isOnTarget else { return false }
        isPressOnTarget = true
        Self.cancelTheBarsOwnPress(in: tabBar, keeping: recognizer)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        target.onBegan()
        return true
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    // MARK: - Private

    @objc private func handle(_ press: UILongPressGestureRecognizer) {
        guard let tabBar = press.view as? UITabBar else { return }
        switch press.state {
        case .began:
            pressBegan(at: press.location(in: tabBar), in: tabBar)
        case .ended, .cancelled, .failed:
            guard isPressOnTarget else { return }
            isPressOnTarget = false
            target?.onEnded()
        default:
            break
        }
    }

    /// Takes the long press off its bar. A press under way on its tab ends here, as the recognizer won't report its end.
    private func remove() {
        if let recognizer {
            MXLog.info("Removing the tab bar's long press.")
            recognizer.view?.removeGestureRecognizer(recognizer)
        }
        recognizer = nil
        clearAccessibilityActions()
        if isPressOnTarget {
            isPressOnTarget = false
            target?.onEnded()
        }
    }

    /// Ends what the bar itself was doing with this press, so its release selects no tab (iOS 27's bar selects the
    /// pressed tab on release): its gestures are reset, as a recognizer switched off and on again is, and its controls
    /// stop tracking the touch.
    private static func cancelTheBarsOwnPress(in view: UIView, keeping press: UIGestureRecognizer?) {
        for recognizer in view.gestureRecognizers ?? [] where recognizer !== press && recognizer.isEnabled {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
        if let control = view as? UIControl, control.isTracking {
            control.cancelTracking(with: nil)
        }
        for subview in view.subviews {
            cancelTheBarsOwnPress(in: subview, keeping: press)
        }
    }
    
    /// The tab's buttons are found as the hit test finds them, by their frame among the bar's tab buttons, since their
    /// accessibility labels exist only once an assistive technology is on; failing that, by the label. A bar update can
    /// rebuild its buttons, so this runs on every update.
    private func updateAccessibilityAction(on tabBar: UITabBar, for target: Target) {
        let buttons = Self.buttons(for: target, in: tabBar)
        guard !buttons.isEmpty else { return }
        if Set(buttons.map(ObjectIdentifier.init)) != Set(accessibleButtons.allObjects.map(ObjectIdentifier.init)) {
            clearAccessibilityActions()
        }
        for button in buttons where button.accessibilityCustomActions?.first?.name != target.accessibilityActionName {
            button.accessibilityCustomActions = [UIAccessibilityCustomAction(name: target.accessibilityActionName) { [weak self] _ in
                self?.target?.onBegan()
                self?.target?.onEnded()
                return true
            }]
            accessibleButtons.add(button)
        }
    }
    
    private func clearAccessibilityActions() {
        for button in accessibleButtons.allObjects {
            button.accessibilityCustomActions = nil
        }
        accessibleButtons.removeAllObjects()
    }
    
    /// Every button the bar draws for the target's tab: each tab button standing where the target's does.
    private static func buttons(for target: Target, in tabBar: UITabBar) -> [UIView] {
        let tabs = tabButtons(in: tabBar)
        guard tabs.count == target.tabCount else {
            return control(labelled: target.title, in: tabBar).map { [$0] } ?? []
        }
        let leftToRight = tabs.sorted { $0.convert($0.bounds, to: tabBar).minX < $1.convert($1.bounds, to: tabBar).minX }
        let readingOrder = tabBar.effectiveUserInterfaceLayoutDirection == .rightToLeft ? Array(leftToRight.reversed()) : leftToRight
        let frame = readingOrder[target.index].convert(readingOrder[target.index].bounds, to: tabBar).integral
        return allTabButtons(in: tabBar).filter { $0.convert($0.bounds, to: tabBar).integral == frame }
    }
    
    private static func control(labelled title: String, in view: UIView) -> UIView? {
        if view is UIControl, view.accessibilityLabel == title {
            return view
        }
        for subview in view.subviews {
            if let found = control(labelled: title, in: subview) {
                return found
            }
        }
        return nil
    }
    
    /// The bar's tab buttons, one per tab. Their classes are private, so they are found by name: `_UITabButton` on
    /// iOS 26+, `UITabBarButton` before (not `UITabBarButtonLabel`, the title inside one). The same frame drawn twice
    /// (the glass's layers) counts once.
    private static func tabButtons(in tabBar: UITabBar) -> [UIView] {
        var found: [UIView] = []
        var seenFrames: [CGRect] = []
        for button in allTabButtons(in: tabBar) {
            let frame = button.convert(button.bounds, to: tabBar).integral
            if !seenFrames.contains(frame) {
                seenFrames.append(frame)
                found.append(button)
            }
        }
        return found
    }
    
    /// Every visible tab button in the bar, the glass lens's copies included.
    private static func allTabButtons(in tabBar: UITabBar) -> [UIView] {
        var found: [UIView] = []
        func walk(_ view: UIView) {
            guard !view.isHidden else { return }
            let name = String(describing: type(of: view))
            if name.hasSuffix("TabButton") || name.hasSuffix("TabBarButton"), view.bounds.width > 20 {
                found.append(view)
            }
            view.subviews.forEach(walk)
        }
        walk(tabBar)
        return found
    }
}
