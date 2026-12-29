//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4, multi-account iOS-5, DECISIONS 2026-11-30 «The account switcher moves to the Settings tab»):
// the long press on the iPhone tab bar answers only on its tab, found by the tab buttons' frames or, without them, by
// the bar's last quarter in the reading direction; it is installed only while a tab asks for one, and the tab it is on
// isn't selected by it.

@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct TabBarLongPressTests {
    /// Four tabs of 90 pt across a 360 pt bar, left to right; Settings is the fourth.
    private static let barBounds = CGRect(x: 0, y: 0, width: 360, height: 50)
    private static let buttonFrames = (0..<4).map { CGRect(x: CGFloat($0) * 90, y: 0, width: 90, height: 50) }
    private static let settingsIndex = 3

    // MARK: - Which layouts have it (1.0.5, Q9 group 5: Chats' gesture banner shows only where it can be used)

    @Test("The bar at compact width and the rail at regular width have the long press")
    func layoutsWithTheLongPress() {
        #expect(TabLongPressLayout.offersTabLongPress(horizontalSizeClass: .compact, hasToolbarVerticalEdge: false, hasRail: true))
        #expect(TabLongPressLayout.offersTabLongPress(horizontalSizeClass: .compact, hasToolbarVerticalEdge: false, hasRail: false))
        #expect(TabLongPressLayout.offersTabLongPress(horizontalSizeClass: .regular, hasToolbarVerticalEdge: false, hasRail: true))
    }

    @Test("The system bar at regular width (iPad on iOS 18–25, a bar on a vertical edge) has none")
    func layoutsWithoutTheLongPress() {
        #expect(!TabLongPressLayout.offersTabLongPress(horizontalSizeClass: .regular, hasToolbarVerticalEdge: false, hasRail: false))
        #expect(!TabLongPressLayout.offersTabLongPress(horizontalSizeClass: .regular, hasToolbarVerticalEdge: true, hasRail: true))
        #expect(!TabLongPressLayout.offersTabLongPress(horizontalSizeClass: nil, hasToolbarVerticalEdge: false, hasRail: true))
    }

    @Test("A split view that turns iPad on iOS 18–25 compact brings the long press, and back to regular takes it away")
    func sizeClassChangesFollow() {
        let compact = TabLongPressLayout.offersTabLongPress(horizontalSizeClass: .compact, hasToolbarVerticalEdge: false, hasRail: false)
        let regular = TabLongPressLayout.offersTabLongPress(horizontalSizeClass: .regular, hasToolbarVerticalEdge: false, hasRail: false)
        #expect(compact && !regular)
    }

    // MARK: - The hit test

    @Test("A press on the Settings tab's button is on Settings")
    func pressOnSettingsButton() {
        #expect(isOnSettings(CGPoint(x: 315, y: 25), frames: Self.buttonFrames))
    }

    @Test("Just above the Settings button or past the bar's outer edge counts; inside the Agents button doesn't")
    func pressNearSettingsButton() {
        #expect(isOnSettings(CGPoint(x: 315, y: -5), frames: Self.buttonFrames))
        #expect(isOnSettings(CGPoint(x: 365, y: 25), frames: Self.buttonFrames))
        #expect(!isOnSettings(CGPoint(x: 265, y: 25), frames: Self.buttonFrames))
        #expect(!isOnSettings(CGPoint(x: 315, y: -10), frames: Self.buttonFrames))
    }
    
    @Test("A tab between two others doesn't widen into either")
    func middleTabDoesNotWiden() {
        #expect(!TabBarLongPressHitTest.isPress(at: CGPoint(x: 185, y: 25), onTabAt: 1, of: 4, buttonFrames: Self.buttonFrames,
                                                barBounds: Self.barBounds, layoutDirection: .leftToRight))
        #expect(TabBarLongPressHitTest.isPress(at: CGPoint(x: 135, y: 55), onTabAt: 1, of: 4, buttonFrames: Self.buttonFrames,
                                               barBounds: Self.barBounds, layoutDirection: .leftToRight))
    }

    @Test("A press on another tab isn't on Settings", arguments: [45.0, 135, 225])
    func pressOnAnotherTab(_ x: Double) {
        #expect(!isOnSettings(CGPoint(x: x, y: 25), frames: Self.buttonFrames))
    }

    @Test("The buttons' order doesn't matter, only where they stand")
    func buttonsInAnyOrder() {
        #expect(isOnSettings(CGPoint(x: 315, y: 25), frames: Self.buttonFrames.reversed()))
    }

    @Test("Without one button per tab, the bar's last quarter is Settings")
    func fallbackLastQuarter() {
        #expect(isOnSettings(CGPoint(x: 300, y: 25), frames: []))
        #expect(!isOnSettings(CGPoint(x: 250, y: 25), frames: []))
        #expect(isOnSettings(CGPoint(x: 300, y: 25), frames: Array(Self.buttonFrames.prefix(3))), "a button not found")
    }

    @Test("Without the buttons, only the last tab answers from the last quarter")
    func fallbackOnlyForTheLastTab() {
        #expect(!TabBarLongPressHitTest.isPress(at: CGPoint(x: 300, y: 25), onTabAt: 2, of: 4, buttonFrames: [],
                                                barBounds: Self.barBounds, layoutDirection: .leftToRight))
    }

    @Test("Right to left, Settings is the leftmost button, widened past the bar's left edge, not into Agents")
    func rightToLeftButtons() {
        #expect(isOnSettings(CGPoint(x: 45, y: 25), frames: Self.buttonFrames, layoutDirection: .rightToLeft))
        #expect(isOnSettings(CGPoint(x: -5, y: 25), frames: Self.buttonFrames, layoutDirection: .rightToLeft))
        #expect(!isOnSettings(CGPoint(x: 95, y: 25), frames: Self.buttonFrames, layoutDirection: .rightToLeft))
        #expect(!isOnSettings(CGPoint(x: 315, y: 25), frames: Self.buttonFrames, layoutDirection: .rightToLeft))
    }

    @Test("Right to left, the fallback is the bar's leftmost quarter")
    func rightToLeftFallback() {
        #expect(isOnSettings(CGPoint(x: 60, y: 25), frames: [], layoutDirection: .rightToLeft))
        #expect(!isOnSettings(CGPoint(x: 300, y: 25), frames: [], layoutDirection: .rightToLeft))
    }

    // MARK: - Installing it

    @Test("With a target the bar gets one long press, recognised alongside its own gestures; without one, none")
    func installsOnlyWithATarget() throws {
        let tabBar = UITabBar(frame: Self.barBounds)
        let longPress = TabBarLongPress()
        longPress.attach(to: tabBar)

        longPress.update(target: target())
        longPress.update(target: target())
        let presses = recognizers(on: tabBar)
        let press = try #require(presses.first)
        #expect(presses.count == 1)
        #expect(press.minimumPressDuration == 0.45)
        #expect(press.allowableMovement == 10)
        #expect(!press.cancelsTouchesInView, "a tap still selects a tab, and the glass bubble still drags")

        longPress.update(target: nil)
        #expect(recognizers(on: tabBar).isEmpty)
    }
    
    @Test("Attached while no tab asks for one, it installs once a target arrives")
    func installsWhenTheTargetArrivesLater() {
        let tabBar = UITabBar(frame: Self.barBounds)
        let longPress = TabBarLongPress()
        longPress.attach(to: tabBar)
        longPress.update(target: nil)
        #expect(recognizers(on: tabBar).isEmpty)
        
        longPress.update(target: target())
        
        #expect(recognizers(on: tabBar).count == 1)
    }
    
    @Test("Taken off during a press on Settings, the press ends, so the tab isn't left held")
    func removalEndsThePress() {
        let tabBar = UITabBar(frame: Self.barBounds)
        let longPress = TabBarLongPress()
        var ended = 0
        longPress.attach(to: tabBar)
        longPress.update(target: target { } onEnded: { ended += 1 })
        longPress.pressBegan(at: CGPoint(x: 330, y: 25), in: tabBar)
        
        longPress.update(target: nil)
        longPress.update(target: nil)
        
        #expect(ended == 1)
    }

    @Test("A press beginning on Settings calls its target, one beginning elsewhere doesn't")
    func pressBeganCallsTheTarget() {
        let tabBar = UITabBar(frame: Self.barBounds)
        let longPress = TabBarLongPress()
        var began = 0
        longPress.attach(to: tabBar)
        longPress.update(target: target { began += 1 })

        // A bar outside a window has no tab buttons: the last quarter answers.
        #expect(!longPress.pressBegan(at: CGPoint(x: 100, y: 25), in: tabBar))
        #expect(began == 0)
        #expect(longPress.pressBegan(at: CGPoint(x: 330, y: 25), in: tabBar))
        #expect(began == 1)
    }

    @Test("A bar attached before the target arrives gets the long press, and the target carried to a new bar comes with it")
    func attachCarriesTheTarget() {
        let first = UITabBar(frame: Self.barBounds)
        let second = UITabBar(frame: Self.barBounds)
        let longPress = TabBarLongPress()
        longPress.update(target: target())
        
        longPress.attach(to: first)
        #expect(recognizers(on: first).count == 1)
        
        longPress.attach(to: second)
        #expect(recognizers(on: first).isEmpty)
        #expect(recognizers(on: second).count == 1)
    }
    
    @Test("The Settings button gets the VoiceOver action «Accounts», and loses it when the long press goes")
    func accessibilityActionFollowsTheTarget() {
        let tabBar = UITabBar(frame: Self.barBounds)
        let settings = UIControl(frame: Self.buttonFrames[Self.settingsIndex])
        settings.accessibilityLabel = "Settings"
        tabBar.addSubview(settings)
        let longPress = TabBarLongPress()
        var began = 0
        longPress.attach(to: tabBar)
        
        longPress.update(target: target { began += 1 })
        #expect(settings.accessibilityCustomActions?.map(\.name) == ["Accounts"])
        if let action = settings.accessibilityCustomActions?.first {
            _ = action.actionHandler?(action)
        }
        #expect(began == 1)
        
        longPress.update(target: nil)
        #expect(settings.accessibilityCustomActions?.isEmpty ?? true)
    }
    
    // MARK: - The tab bar on screen
    
    @Test("On screen, the bar's long press follows the coordinator's after the bar is made")
    func barOnScreenFollowsTheCoordinator() async throws {
        let tabs = makeTabs()
        // The window goes in the test host's scene: a window without one is never shown, so SwiftUI never builds the
        // TabView and there is no bar to find.
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
                                 "The test host has a window scene to show the tab bar in")
        let previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(rootView: tabs.toPresentable())
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKeyWindow?.makeKey()
        }
        let tabBar = try await waitFor("SwiftUI drew the TabView as a UITabBar in the window") { Self.firstTabBar(in: window) }
        #expect(recognizers(on: tabBar).isEmpty, "A bar whose coordinator asks for no long press has none")
        
        tabs.tabLongPress = .init(tag: .settings, accessibilityActionName: "Accounts") { }
        _ = try await waitFor("The long press was installed on the bar after the coordinator asked for one") { recognizers(on: tabBar).count == 1 ? true : nil }
        
        tabs.tabLongPress = nil
        _ = try await waitFor("The long press went from the bar after the coordinator dropped it") { recognizers(on: tabBar).isEmpty ? true : nil }
    }
    
    // MARK: - The tab shown

    @Test("A long press on Settings runs its action and keeps the tab shown, even when the bar selects Settings on release")
    func longPressKeepsTheShownTab() async throws {
        let tabs = makeTabs()
        var opened = 0
        tabs.tabLongPress = .init(tag: .settings, accessibilityActionName: "Accounts") { opened += 1 }
        tabs.selectedTab = .chats

        tabs.tabLongPressBegan()
        tabs.tabLongPressEnded(holdingFor: .milliseconds(50))
        tabs.selectFromTabBar(.settings) // iOS 27's bar, on release.

        #expect(opened == 1)
        #expect(tabs.selectedTab == .chats)

        try await Task.sleep(for: .milliseconds(150))
        tabs.selectFromTabBar(.settings) // A tap, once the press is over.
        #expect(tabs.selectedTab == .settings)
    }

    @Test("A tap on Settings right after the sheet closes selects it")
    func tapAfterTheSheetClosesSelects() {
        let tabs = makeTabs()
        tabs.tabLongPress = .init(tag: .settings, accessibilityActionName: "Accounts") {
            tabs.setSheetCoordinator(BlankTabCoordinator(), animated: false)
        }
        tabs.selectedTab = .chats
        
        tabs.tabLongPressBegan()
        tabs.tabLongPressEnded(holdingFor: .seconds(10))
        tabs.setSheetCoordinator(nil, animated: false) // A pick, or a swipe down.
        tabs.selectFromTabBar(.settings)
        
        #expect(tabs.selectedTab == .settings)
    }
    
    @Test("Turning the long press off lets Settings be selected again")
    func turningItOffReleasesTheHold() {
        let tabs = makeTabs()
        tabs.tabLongPress = .init(tag: .settings, accessibilityActionName: "Accounts") { }
        tabs.selectedTab = .chats
        tabs.tabLongPressBegan()
        
        tabs.tabLongPress = nil
        tabs.selectFromTabBar(.settings)
        
        #expect(tabs.selectedTab == .settings)
    }
    
    @Test("Another tab is still selected while the press holds Settings back")
    func otherTabsStillSelect() {
        let tabs = makeTabs()
        tabs.tabLongPress = .init(tag: .settings, accessibilityActionName: "Accounts") { }
        tabs.selectedTab = .chats

        tabs.tabLongPressBegan()
        tabs.selectFromTabBar(.feed)

        #expect(tabs.selectedTab == .feed)
    }

    // MARK: - Helpers

    private enum Tag: Hashable { case chats, feed, agents, settings }

    private func makeTabs() -> NavigationTabCoordinator<Tag> {
        let tabs = NavigationTabCoordinator<Tag>()
        tabs.setTabs([Tag.chats, .feed, .agents, .settings].map { tag in
            .init(coordinator: BlankTabCoordinator(), details: .init(tag: tag, title: "\(tag)", symbol: SpiralTabSymbol.chats))
        }, animated: false)
        return tabs
    }

    private func isOnSettings(_ point: CGPoint, frames: [CGRect], layoutDirection: UIUserInterfaceLayoutDirection = .leftToRight) -> Bool {
        TabBarLongPressHitTest.isPress(at: point, onTabAt: Self.settingsIndex, of: 4, buttonFrames: frames,
                                       barBounds: Self.barBounds, layoutDirection: layoutDirection)
    }

    private func target(onBegan: @escaping () -> Void = { }, onEnded: @escaping () -> Void = { }) -> TabBarLongPress.Target {
        .init(index: Self.settingsIndex, tabCount: 4, title: "Settings", accessibilityActionName: "Accounts",
              onBegan: onBegan, onEnded: onEnded)
    }

    /// Waits up to two seconds for `value` to give something, letting the run loop draw meanwhile.
    private func waitFor<T>(_ what: @autoclosure () -> String, _ value: () -> T?) async throws -> T {
        for _ in 0..<40 {
            if let found = value() {
                return found
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(value(), Comment(rawValue: what()))
    }
    
    private static func firstTabBar(in view: UIView) -> UITabBar? {
        if let tabBar = view as? UITabBar {
            return tabBar
        }
        for subview in view.subviews {
            if let found = firstTabBar(in: subview) {
                return found
            }
        }
        return nil
    }
    
    private func recognizers(on tabBar: UITabBar) -> [UILongPressGestureRecognizer] {
        (tabBar.gestureRecognizers ?? []).compactMap { $0 as? UILongPressGestureRecognizer }.filter { $0.name == TabBarLongPress.recognizerName }
    }
}

private final class BlankTabCoordinator: CoordinatorProtocol {
    func toPresentable() -> AnyView {
        AnyView(EmptyView())
    }
}
