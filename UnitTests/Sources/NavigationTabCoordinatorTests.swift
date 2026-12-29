//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
@testable import Spiral
import SwiftUI
import Synchronization
import Testing
import UIKit

@MainActor
struct NavigationTabCoordinatorTests {
    enum TestTab { case tab, chats, spaces }
    private var navigationTabCoordinator: NavigationTabCoordinator<TestTab>
    
    init() {
        navigationTabCoordinator = NavigationTabCoordinator()
    }
    
    @Test("Setting tabs replaces the previous ones")
    mutating func tabs() {
        #expect(navigationTabCoordinator.tabCoordinators.isEmpty)
        
        let someCoordinator = SomeTestCoordinator()
        navigationTabCoordinator.setTabs([.init(coordinator: someCoordinator, details: .init(tag: .tab, title: "Tab", icon: \.help, selectedIcon: \.helpSolid))])
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [someCoordinator])
        
        let chatsCoordinator = SomeTestCoordinator()
        let spacesCoordinator = SomeTestCoordinator()
        navigationTabCoordinator.setTabs([
            .init(coordinator: chatsCoordinator, details: .init(tag: .chats, title: "Chats", icon: \.chat, selectedIcon: \.chatSolid)),
            .init(coordinator: spacesCoordinator, details: .init(tag: .spaces, title: "Spaces", icon: \.space, selectedIcon: \.spaceSolid))
        ])
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [chatsCoordinator, spacesCoordinator])
    }
    
    // AGENT-PLATFORM (Brief 0083): a pass served from the cache must still depend on the avatar, or a new photo never redraws.
    @Test
    func aCachedAvatarStillRedrawsOnAChange() {
        let details = NavigationTabCoordinator<TestTab>.TabDetails(tag: .tab, title: "Settings", icon: \.userProfile, selectedIcon: \.userProfileSolid)
        details.avatar = SpiralTabAvatar(name: "Alice", contentID: "@alice:example.com")
        let render = { _ = details.iconView(for: .init(isSelected: false, colorScheme: .light, colorSchemeContrast: .standard, legibilityWeight: .regular, displayScale: 2)) }
        render()
        
        let didInvalidate = Mutex(false)
        withObservationTracking(render) {
            didInvalidate.withLock { $0 = true }
        }
        details.avatar = SpiralTabAvatar(name: "Bob", contentID: "@bob:example.com")
        
        #expect(didInvalidate.withLock { $0 })
    }
    
    // AGENT-PLATFORM (1.0.3): the pre-drawn images follow Bold Text and Increase Contrast, as the bar's own symbols do.
    @Test
    func boldTextAndIncreaseContrastRedrawTheTabImages() throws {
        let symbol = NavigationTabCoordinator<TestTab>.TabDetails(tag: .tab, title: "Chats", symbol: SpiralTabSymbol.chats)
        let calls = NavigationTabCoordinator<TestTab>.TabDetails(tag: .tab, title: "Calls", symbol: SpiralTabSymbol.calls)
        let avatar = NavigationTabCoordinator<TestTab>.TabDetails(tag: .tab, title: "Settings", icon: \.userProfile, selectedIcon: \.userProfileSolid)
        avatar.avatar = SpiralTabAvatar(name: "Alice", contentID: "@alice:example.com")
        
        for details in [symbol, calls, avatar] {
            let standard = try pixels(of: details, contrast: .standard, weight: .regular)
            #expect(try pixels(of: details, contrast: .standard, weight: .bold) != standard, "\(details.title) ignores Bold Text")
            #expect(try pixels(of: details, contrast: .increased, weight: .regular) != standard, "\(details.title) ignores Increase Contrast")
        }
    }
    
    // AGENT-PLATFORM (coverage walk F3): VoiceOver and UI tests read the badge from the tab's value.
    @Test
    func aBadgeIsTheTabsAccessibilityValue() {
        let details = NavigationTabCoordinator<TestTab>.TabDetails(tag: .tab, title: "Agents", icon: \.host, selectedIcon: \.host)
        #expect(details.badgeAccessibilityValue == nil)
        
        details.badgeCount = 1
        #expect(details.badgeAccessibilityValue == "1 waiting")
        details.badgeCount = 3
        #expect(details.badgeAccessibilityValue == "3 waiting")
    }
    
    @Test("A sheet shows above the tabs and can be removed")
    mutating func singleSheet() {
        let tabCoordinator = SomeTestCoordinator()
        navigationTabCoordinator.setTabs([.init(coordinator: tabCoordinator, details: .init(tag: .tab, title: "Tab", icon: \.help, selectedIcon: \.helpSolid))])
        
        let coordinator = SomeTestCoordinator()
        navigationTabCoordinator.setSheetCoordinator(coordinator)
        
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [tabCoordinator])
        assertCoordinatorsEqual(coordinator, navigationTabCoordinator.sheetCoordinator)
        
        navigationTabCoordinator.setSheetCoordinator(nil)
        
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [tabCoordinator])
        #expect(navigationTabCoordinator.sheetCoordinator == nil)
    }
    
    @Test("A new sheet replaces the previous one")
    mutating func multipleSheets() {
        let tabCoordinator = SomeTestCoordinator()
        navigationTabCoordinator.setTabs([.init(coordinator: tabCoordinator, details: .init(tag: .tab, title: "Tab", icon: \.help, selectedIcon: \.helpSolid))])
        
        let sheetCoordinator = SomeTestCoordinator()
        navigationTabCoordinator.setSheetCoordinator(sheetCoordinator)
        
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [tabCoordinator])
        assertCoordinatorsEqual(sheetCoordinator, navigationTabCoordinator.sheetCoordinator)
        
        let someOtherSheetCoordinator = SomeTestCoordinator()
        navigationTabCoordinator.setSheetCoordinator(someOtherSheetCoordinator)
        
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [tabCoordinator])
        assertCoordinatorsEqual(someOtherSheetCoordinator, navigationTabCoordinator.sheetCoordinator)
    }
    
    @Test("A full screen cover shows above the tabs and can be removed")
    mutating func fullScreenCover() {
        let tabCoordinator = SomeTestCoordinator()
        navigationTabCoordinator.setTabs([.init(coordinator: tabCoordinator, details: .init(tag: .tab, title: "Tab", icon: \.help, selectedIcon: \.helpSolid))])
        
        let coordinator = SomeTestCoordinator()
        navigationTabCoordinator.setFullScreenCoverCoordinator(coordinator)
        
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [tabCoordinator])
        assertCoordinatorsEqual(coordinator, navigationTabCoordinator.fullScreenCoverCoordinator)
        
        navigationTabCoordinator.setFullScreenCoverCoordinator(nil)
        
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [tabCoordinator])
        #expect(navigationTabCoordinator.fullScreenCoverCoordinator == nil)
    }
    
    /// AGENT-PLATFORM (1.0.3): whoever waits for a cover to be on screen (the sign-in's logo) is never left waiting
    /// on one that went before it appeared.
    @Test
    mutating func aCoverGoneBeforeItAppearedStillCallsBack() {
        var replacedCalls = 0
        // swiftlint:disable:next trailing_closure - a trailing closure would be taken as the dismissal callback
        navigationTabCoordinator.setFullScreenCoverCoordinator(SomeTestCoordinator(), presentationCallback: { replacedCalls += 1 })
        #expect(replacedCalls == 0, "Not yet on screen.")
        
        var removedCalls = 0
        // swiftlint:disable:next trailing_closure - a trailing closure would be taken as the dismissal callback
        navigationTabCoordinator.setFullScreenCoverCoordinator(SomeTestCoordinator(), presentationCallback: { removedCalls += 1 })
        #expect(replacedCalls == 1, "Replaced before it appeared.")
        #expect(removedCalls == 0, "The replacement is the one now waiting.")
        
        navigationTabCoordinator.setFullScreenCoverCoordinator(nil)
        #expect(removedCalls == 1, "Removed before it appeared.")
        
        navigationTabCoordinator.setFullScreenCoverCoordinator(SomeTestCoordinator())
        navigationTabCoordinator.setFullScreenCoverCoordinator(nil)
        #expect(replacedCalls == 1 && removedCalls == 1, "Each callback runs once.")
    }
    
    @Test
    mutating func overlay() {
        let tabCoordinator = SomeTestCoordinator()
        navigationTabCoordinator.setTabs([.init(coordinator: tabCoordinator, details: .init(tag: .tab, title: "Tab", icon: \.help, selectedIcon: \.helpSolid))])
        
        let overlayCoordinator = SomeTestCoordinator()
        navigationTabCoordinator.setOverlayCoordinator(overlayCoordinator)
        
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [tabCoordinator])
        assertCoordinatorsEqual(overlayCoordinator, navigationTabCoordinator.overlayCoordinator)
        
        // The coordinator should still be retained when changing the presentation mode.
        navigationTabCoordinator.setOverlayPresentationMode(.minimized)
        assertCoordinatorsEqual(overlayCoordinator, navigationTabCoordinator.overlayCoordinator)
        navigationTabCoordinator.setOverlayPresentationMode(.fullScreen)
        assertCoordinatorsEqual(overlayCoordinator, navigationTabCoordinator.overlayCoordinator)
        
        navigationTabCoordinator.setOverlayCoordinator(nil)
        
        assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [tabCoordinator])
        #expect(navigationTabCoordinator.overlayCoordinator == nil)
    }
    
    // MARK: - Dismissal Callbacks
    
    @Test("Replacing the tabs runs their dismissal callbacks")
    mutating func tabDismissalCallbacks() async {
        let chatsCoordinator = SomeTestCoordinator()
        let spacesCoordinator = SomeTestCoordinator()
        
        await confirmation("Wait for callback", expectedCount: 2) { confirm in
            navigationTabCoordinator.setTabs([
                .init(coordinator: chatsCoordinator, details: .init(tag: .chats, title: "Chats", icon: \.chat, selectedIcon: \.chatSolid)) { confirm() },
                .init(coordinator: spacesCoordinator, details: .init(tag: .spaces, title: "Spaces", icon: \.space, selectedIcon: \.spaceSolid)) { confirm() }
            ])
            assertCoordinatorsEqual(navigationTabCoordinator.tabCoordinators, [chatsCoordinator, spacesCoordinator])
            
            navigationTabCoordinator.setTabs([.init(coordinator: SomeTestCoordinator(), details: .init(tag: .tab, title: "Tab", icon: \.help, selectedIcon: \.helpSolid))])
        }
    }
    
    @Test("Removing the sheet runs its dismissal callback")
    mutating func sheetDismissalCallback() async {
        let coordinator = SomeTestCoordinator()
        await confirmation("Wait for callback") { confirm in
            navigationTabCoordinator.setSheetCoordinator(coordinator) {
                confirm()
            }
            
            navigationTabCoordinator.setSheetCoordinator(nil)
        }
    }
    
    @Test("Removing the full screen cover runs its dismissal callback")
    mutating func fullScreenCoverDismissalCallback() async {
        let coordinator = SomeTestCoordinator()
        await confirmation("Wait for callback") { confirm in
            navigationTabCoordinator.setFullScreenCoverCoordinator(coordinator) {
                confirm()
            }
            
            navigationTabCoordinator.setFullScreenCoverCoordinator(nil)
        }
    }
    
    // MARK: - Stopping
    
    @Test("Stopping tears down the tabs and everything presented over them")
    mutating func stop() {
        let tabCoordinator = StopTrackingCoordinator()
        let sheetCoordinator = StopTrackingCoordinator()
        let fullScreenCoverCoordinator = StopTrackingCoordinator()
        
        navigationTabCoordinator.setTabs([.init(coordinator: tabCoordinator, details: .init(tag: .tab, title: "Tab", icon: \.help, selectedIcon: \.helpSolid))])
        navigationTabCoordinator.setSheetCoordinator(sheetCoordinator)
        navigationTabCoordinator.setFullScreenCoverCoordinator(fullScreenCoverCoordinator)
        
        navigationTabCoordinator.stop()
        
        #expect(tabCoordinator.didStop)
        #expect(sheetCoordinator.didStop)
        #expect(fullScreenCoverCoordinator.didStop)
    }
    
    // MARK: - Private
    
    private func pixels(of details: NavigationTabCoordinator<TestTab>.TabDetails, contrast: ColorSchemeContrast, weight: LegibilityWeight) throws -> Data {
        let appearance = SpiralTabAvatar.Appearance(isSelected: true, colorScheme: .light, colorSchemeContrast: contrast, legibilityWeight: weight, displayScale: 2)
        let renderer = ImageRenderer(content: details.iconView(for: appearance))
        return try #require(renderer.uiImage?.pngData())
    }
    
    private func assertCoordinatorsEqual(_ lhs: CoordinatorProtocol?, _ rhs: CoordinatorProtocol?) {
        guard let lhs = lhs as? SomeTestCoordinator,
              let rhs = rhs as? SomeTestCoordinator else {
            Issue.record("Coordinators are not the same")
            return
        }
        
        #expect(lhs.id == rhs.id)
    }
    
    private func assertCoordinatorsEqual(_ lhs: [CoordinatorProtocol], _ rhs: [CoordinatorProtocol]) {
        guard lhs.count == rhs.count else {
            Issue.record("Coordinators are not the same")
            return
        }
        
        for (index, coordinator) in lhs.enumerated() {
            assertCoordinatorsEqual(coordinator, rhs[index])
        }
    }
}

// MARK: - 1.0.4 (defect #30's remainder): whether a tab's screens are in front of the person

/// AGENT-PLATFORM (1.0.4, defect #30's remainder): a chat in a tab that isn't selected, or under the call screen, isn't
/// watched. `isShowingTab(_:)` says whether a tab's screens are what the person sees, and is observable, so the chat's
/// observer hears each change.
@MainActor
struct NavigationTabShowingTests {
    enum TestTab { case chats, feed }
    private let tabs = NavigationTabCoordinator<TestTab>()

    init() {
        tabs.setTabs([.init(coordinator: SomeTestCoordinator(), details: .init(tag: .chats, title: "Chats", icon: \.chat, selectedIcon: \.chatSolid)),
                      .init(coordinator: SomeTestCoordinator(), details: .init(tag: .feed, title: "Feed", icon: \.help, selectedIcon: \.helpSolid))])
    }

    @Test
    func onlyTheSelectedTabIsShowing() {
        #expect(tabs.isShowingTab(.chats), "the first tab is selected")
        #expect(!tabs.isShowingTab(.feed))

        tabs.selectedTab = .feed
        #expect(!tabs.isShowingTab(.chats))
        #expect(tabs.isShowingTab(.feed))
    }

    @Test
    func aFullScreenCallHidesEveryTabAndItsBarHidesNone() {
        tabs.setOverlayCoordinator(SomeTestCoordinator())
        #expect(!tabs.isShowingTab(.chats), "the call screen is over the tabs")
        #expect(!tabs.isShowingTab(.feed))

        tabs.setOverlayPresentationMode(.minimized)
        #expect(tabs.isShowingTab(.chats), "a minimised call is a bar above the chat")

        tabs.setOverlayPresentationMode(.fullScreen)
        #expect(!tabs.isShowingTab(.chats))

        tabs.setOverlayCoordinator(nil)
        #expect(tabs.isShowingTab(.chats))
    }

    /// The tab coordinator's own sheet and cover (the in-app ring, the invite welcome, session verification) are over
    /// every tab, as the call screen is.
    @Test
    func theTabsOwnSheetAndCoverHideEveryTab() {
        tabs.setSheetCoordinator(SomeTestCoordinator())
        #expect(!tabs.isShowingTab(.chats), "a sheet over the tabs")
        tabs.setSheetCoordinator(nil)
        #expect(tabs.isShowingTab(.chats))

        tabs.setFullScreenCoverCoordinator(SomeTestCoordinator())
        #expect(!tabs.isShowingTab(.chats), "a cover over the tabs, as the in-app ring is")
        tabs.setOverlayCoordinator(SomeTestCoordinator(), presentationMode: .minimized)
        #expect(!tabs.isShowingTab(.chats), "a minimised call doesn't uncover what the cover hides")
        tabs.setFullScreenCoverCoordinator(nil)
        #expect(tabs.isShowingTab(.chats))
    }

    @Test
    func theTabsOwnSheetAndCoverComingAndGoingAreObservable() {
        #expect(changes(of: .chats) { tabs.setSheetCoordinator(SomeTestCoordinator()) })
        #expect(changes(of: .chats) { tabs.setSheetCoordinator(nil) })
        #expect(changes(of: .chats) { tabs.setFullScreenCoverCoordinator(SomeTestCoordinator()) })
        #expect(changes(of: .chats) { tabs.setFullScreenCoverCoordinator(nil) })
    }

    @Test
    func aCallStartedMinimisedHidesNothing() {
        tabs.setOverlayCoordinator(SomeTestCoordinator(), presentationMode: .minimized)

        #expect(tabs.isShowingTab(.chats))
    }

    @Test
    func choosingAnotherTabIsObservable() {
        #expect(changes(of: .chats) { tabs.selectedTab = .feed })
        #expect(changes(of: .chats) { tabs.selectedTab = .chats })
    }

    @Test
    func theCallComingFullScreenGoingToItsBarAndEndingAreObservable() {
        tabs.setOverlayCoordinator(SomeTestCoordinator(), presentationMode: .minimized)

        #expect(changes(of: .chats) { tabs.setOverlayPresentationMode(.fullScreen) }, "coming full screen")
        #expect(changes(of: .chats) { tabs.setOverlayPresentationMode(.minimized) }, "going to its bar")
        tabs.setOverlayPresentationMode(.fullScreen)
        #expect(changes(of: .chats) { tabs.setOverlayCoordinator(nil) }, "ending")
    }

    /// Whether `change` invalidates a reading of `isShowingTab(tag)`.
    private func changes(of tag: TestTab, by change: () -> Void) -> Bool {
        let didChange = Mutex(false)
        withObservationTracking {
            _ = tabs.isShowingTab(tag)
        } onChange: {
            didChange.withLock { $0 = true }
        }
        change()
        return didChange.withLock { $0 }
    }
}

// MARK: - 1.0.3: a screen over a focused field takes the keyboard

/// AGENT-PLATFORM (1.0.3, operator 2026-11-21): the keyboard stayed over the call screen when going back to the call from
/// a chat being typed in. A real field in a real window has focus; each presentation must take it away.
@MainActor
struct NavigationKeyboardDismissalTests {
    enum TestTab { case chats, spaces }

    @Test
    func theCallComingFullScreenTakesTheKeyboard() throws {
        let tabs = NavigationTabCoordinator<TestTab>()
        tabs.setOverlayCoordinator(SomeTestCoordinator(), presentationMode: .minimized)
        let (window, field) = try focusedField()
        defer { window.isHidden = true }

        // The same mode again (the PiP window starting while already on the bar) leaves typing alone.
        tabs.setOverlayPresentationMode(.minimized)
        #expect(field.isFirstResponder)

        tabs.setOverlayPresentationMode(.fullScreen)
        #expect(!field.isFirstResponder)
    }

    @Test
    func aNewCallScreenTakesTheKeyboard() throws {
        let tabs = NavigationTabCoordinator<TestTab>()
        let (window, field) = try focusedField()
        defer { window.isHidden = true }

        tabs.setOverlayCoordinator(SomeTestCoordinator())

        #expect(!field.isFirstResponder)
    }

    @Test
    func aSheetOrACoverTakesTheKeyboard() throws {
        // A fresh coordinator each: a modal left up by the previous one would rightly keep the next from taking it.
        for present in [{ NavigationTabCoordinator<TestTab>().setSheetCoordinator(SomeTestCoordinator()) },
                        { NavigationTabCoordinator<TestTab>().setFullScreenCoverCoordinator(SomeTestCoordinator()) },
                        { NavigationStackCoordinator().setSheetCoordinator(SomeTestCoordinator()) },
                        { NavigationStackCoordinator().setFullScreenCoverCoordinator(SomeTestCoordinator()) }] {
            let (window, field) = try focusedField()
            present()
            #expect(!field.isFirstResponder)
            window.isHidden = true
        }
    }

    /// Review finding: going to the bar with a field in the call focused takes the keyboard too.
    @Test
    func theCallGoingToItsBarTakesTheKeyboard() throws {
        let tabs = NavigationTabCoordinator<TestTab>()
        tabs.setOverlayCoordinator(SomeTestCoordinator(), presentationMode: .fullScreen)
        let (window, field) = try focusedField()
        defer { window.isHidden = true }

        tabs.setOverlayPresentationMode(.minimized)

        #expect(!field.isFirstResponder)
    }

    /// Review finding: a sheet the call spares stays above it, so typing in it goes on when a call comes.
    @Test
    func aCallUnderASparedSheetLeavesItsFieldAlone() throws {
        let tabs = NavigationTabCoordinator<TestTab>()
        tabs.setSheetCoordinator(SomeTestCoordinator())
        let (window, field) = try focusedField()
        defer { window.isHidden = true }

        tabs.setOverlayCoordinator(SomeTestCoordinator())
        #expect(field.isFirstResponder)
        tabs.setFullScreenCoverCoordinator(SomeTestCoordinator())
        #expect(field.isFirstResponder)
    }

    /// Follow-up review: a tab-level sheet (a verification request) can't show over a tab's own sheet being typed in.
    @Test
    func aSheetThatCantShowLeavesTheFieldUnderneathAlone() throws {
        let tabs = NavigationTabCoordinator<TestTab>()
        let split = NavigationSplitCoordinator(placeholderCoordinator: SomeTestCoordinator())
        tabs.setTabs([.init(coordinator: split, details: .init(tag: .chats, title: "Chats", icon: \.chat, selectedIcon: \.chatSolid))])
        split.setSheetCoordinator(SomeTestCoordinator())
        let (window, field) = try focusedField()
        defer { window.isHidden = true }

        tabs.setSheetCoordinator(SomeTestCoordinator())

        #expect(field.isFirstResponder)
    }

    @Test
    func aSplitsSheetOrCoverTakesTheKeyboard() throws {
        let split = NavigationSplitCoordinator(placeholderCoordinator: SomeTestCoordinator())
        for present in [{ split.setSheetCoordinator(SomeTestCoordinator()) }, { split.setFullScreenCoverCoordinator(SomeTestCoordinator()) }] {
            let (window, field) = try focusedField()
            present()
            #expect(!field.isFirstResponder)
            window.isHidden = true
        }
    }

    @Test
    func switchingTabsTakesTheKeyboard() throws {
        let tabs = NavigationTabCoordinator<TestTab>()
        tabs.setTabs([.init(coordinator: SomeTestCoordinator(), details: .init(tag: .chats, title: "Chats", icon: \.chat, selectedIcon: \.chatSolid)),
                      .init(coordinator: SomeTestCoordinator(), details: .init(tag: .spaces, title: "Spaces", icon: \.space, selectedIcon: \.spaceSolid))])
        let (window, field) = try focusedField()
        defer { window.isHidden = true }

        tabs.selectedTab = .chats
        #expect(field.isFirstResponder)

        tabs.selectedTab = .spaces
        #expect(!field.isFirstResponder)
    }

    /// A field with focus in a window of its own; `close` hides it and gives the key back to the window that had it, so
    /// other suites holding a key window aren't disturbed.
    private func focusedField() throws -> (FocusedWindow, UITextField) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        window.addSubview(field)
        window.makeKeyAndVisible()
        field.becomeFirstResponder()
        try #require(field.isFirstResponder)
        return (FocusedWindow(window: window, previousKey: previousKey), field)
    }

    struct FocusedWindow {
        let window: UIWindow
        let previousKey: UIWindow?

        var isHidden: Bool {
            get { window.isHidden }
            nonmutating set {
                window.isHidden = newValue
                if newValue { previousKey?.makeKey() }
            }
        }
    }
}

/// AGENT-PLATFORM (DEBT, 1.0.3): the Settings tab's avatar over the person's profile updates.
@MainActor
struct SpiralTabAvatarUpdateTests {
    private let photoURL = URL.mockMXCAvatar
    private let otherURL = URL.mockMXCImage

    /// A profile update with the same photo keeps the one drawn: it used to flash to the monogram on every one.
    @Test
    func theSamePhotoStaysThroughAProfileUpdate() {
        let photo = UIImage()
        let drawn = SpiralTabAvatar(name: "Alice", contentID: "@alice:spiral.md", photo: photo)

        let renamed = SpiralTabAvatar.updated(drawn, photoURL: photoURL, name: "Alice K", contentID: "@alice:spiral.md", newPhotoURL: photoURL)
        #expect(renamed.avatar.photo === photo)
        #expect(renamed.avatar.name == "Alice K")
        #expect(!renamed.loadsPhoto)
    }

    @Test
    func aNewPhotoLoadsAndNoneIsTheMonogram() {
        let drawn = SpiralTabAvatar(name: "Alice", contentID: "@alice:spiral.md", photo: UIImage())

        let changed = SpiralTabAvatar.updated(drawn, photoURL: photoURL, name: "Alice", contentID: "@alice:spiral.md", newPhotoURL: otherURL)
        #expect(changed.avatar.photo == nil)
        #expect(changed.loadsPhoto)

        let removed = SpiralTabAvatar.updated(drawn, photoURL: photoURL, name: "Alice", contentID: "@alice:spiral.md", newPhotoURL: nil)
        #expect(removed.avatar.photo == nil)
        #expect(!removed.loadsPhoto)

        let first = SpiralTabAvatar.updated(nil, photoURL: nil, name: "Alice", contentID: "@alice:spiral.md", newPhotoURL: photoURL)
        #expect(first.loadsPhoto)
    }

    /// A photo that failed to load is tried again on the next update with the same URL; once drawn, the same URL keeps
    /// it and tells nothing.
    @Test
    func aFailedLoadIsTriedAgainAndADrawnPhotoStays() async throws {
        let photo = UIImage()
        var loads = 0
        var fails = true
        var told = 0
        let loader = SpiralTabAvatarLoader { _ in
            loads += 1
            return fails ? nil : photo
        } onChange: { _ in
            told += 1
        }

        loader.update(name: "Alice", contentID: "@alice:spiral.md", photoURL: photoURL)
        try await Self.waitUntil { loads == 1 }
        try await Task.sleep(for: .milliseconds(20))
        #expect(loader.avatar?.photo == nil)

        fails = false
        loader.update(name: "Alice", contentID: "@alice:spiral.md", photoURL: photoURL)
        try await Self.waitUntil { loader.avatar?.photo != nil }
        #expect(loads == 2)
        #expect(loader.avatar?.photo === photo)

        let toldBefore = told
        loader.update(name: "Alice", contentID: "@alice:spiral.md", photoURL: photoURL)
        #expect(loads == 2)
        #expect(told == toldBefore, "the same profile again changes nothing on the tab")
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

private class SomeTestCoordinator: CoordinatorProtocol {
    let id = UUID()
}

private class StopTrackingCoordinator: CoordinatorProtocol {
    private(set) var didStop = false
    
    func stop() {
        didStop = true
    }
}

/// AGENT-PLATFORM (1.0.4): what a full-screen cover leaves on screen, hosted in a window. After «Add account» onboarding
/// asked for its cover while the sign-in's web page was still going away and finished a moment later, with nothing to ask;
/// SwiftUI still presented the cover once its presenter was free, and its logo stayed over the chats.
@MainActor
@Suite(.serialized)
struct NavigationTabCoordinatorPresentationTests {
    enum TestTab { case chats }
    
    @Test("A cover taken back while its presenter is busy doesn't stay on screen", arguments: [50, 250])
    func coverTakenBackWhilePresenterIsBusy(milliseconds: Int) async throws {
        let screen = try await showSignInWebPageGoingAway()
        defer { screen.window.isHidden = true }
        var presentationCalls = 0
        
        // swiftlint:disable:next trailing_closure - a trailing closure would be taken as the dismissal callback
        screen.tabs.setFullScreenCoverCoordinator(CoverTestCoordinator(), animated: false, presentationCallback: { presentationCalls += 1 })
        try await Task.sleep(for: .milliseconds(milliseconds))
        screen.tabs.setFullScreenCoverCoordinator(nil) // Onboarding had nothing to ask.
        screen.root.setCoverCoordinator(nil)
        
        try await settle(screen)
        #expect(screen.host.presentedViewController == nil, "A cover stayed on screen: \(String(describing: screen.host.presentedViewController))")
        #expect(screen.tabs.fullScreenCoverCoordinator == nil)
        #expect(screen.root.coverCoordinator == nil)
        #expect(presentationCalls == 1)
    }
    
    @Test("A cover replaced while its presenter is busy shows the replacement", arguments: [50, 250])
    func coverReplacedWhilePresenterIsBusy(milliseconds: Int) async throws {
        let screen = try await showSignInWebPageGoingAway()
        defer { screen.window.isHidden = true }
        var firstCalls = 0
        var secondCalls = 0
        
        // swiftlint:disable:next trailing_closure - a trailing closure would be taken as the dismissal callback
        screen.tabs.setFullScreenCoverCoordinator(CoverTestCoordinator(), animated: false, presentationCallback: { firstCalls += 1 })
        try await Task.sleep(for: .milliseconds(milliseconds))
        let second = CoverTestCoordinator() // An incoming call's screen, say.
        // swiftlint:disable:next trailing_closure - a trailing closure would be taken as the dismissal callback
        screen.tabs.setFullScreenCoverCoordinator(second, animated: false, presentationCallback: { secondCalls += 1 })
        
        try await settle(screen)
        #expect(screen.tabs.fullScreenCoverCoordinator === second)
        #expect(screen.host.presentedViewController != nil, "The replacement isn't on screen")
        #expect(firstCalls == 1)
        #expect(secondCalls == 1)
        
        screen.tabs.setFullScreenCoverCoordinator(nil)
        try await waitUntil { screen.host.presentedViewController == nil }
    }
    
    @Test("A cover after one that was taken down presents and calls back once")
    func coverAfterATakenDownOne() async throws {
        let screen = try await showSignInWebPageGoingAway()
        defer { screen.window.isHidden = true }
        screen.tabs.setFullScreenCoverCoordinator(CoverTestCoordinator(), animated: false)
        try await Task.sleep(for: .milliseconds(50))
        screen.tabs.setFullScreenCoverCoordinator(nil)
        try await settle(screen)
        try #require(screen.host.presentedViewController == nil)
        var presentationCalls = 0
        
        // swiftlint:disable:next trailing_closure - a trailing closure would be taken as the dismissal callback
        screen.tabs.setFullScreenCoverCoordinator(CoverTestCoordinator(), animated: false, presentationCallback: { presentationCalls += 1 })
        try await waitUntil { screen.host.presentedViewController != nil && presentationCalls == 1 }
        try await Task.sleep(for: .milliseconds(300)) // Nothing more comes.
        #expect(screen.host.presentedViewController != nil)
        #expect(presentationCalls == 1)
        
        screen.tabs.setFullScreenCoverCoordinator(nil)
        try await waitUntil { screen.host.presentedViewController == nil }
    }
    
    @Test("A cover calls back once it is on screen, and goes when removed")
    func coverOnScreen() async throws {
        let screen = try await showSignInWebPageGoingAway(animated: false)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.webPage.presentingViewController == nil }
        var presentationCalls = 0
        
        // swiftlint:disable:next trailing_closure - a trailing closure would be taken as the dismissal callback
        screen.tabs.setFullScreenCoverCoordinator(CoverTestCoordinator(), animated: false, presentationCallback: { presentationCalls += 1 })
        try await waitUntil { screen.host.presentedViewController != nil && presentationCalls == 1 }
        #expect(screen.tabs.fullScreenCoverCoordinator != nil)
        
        screen.tabs.setFullScreenCoverCoordinator(nil)
        try await waitUntil { screen.host.presentedViewController == nil }
        #expect(presentationCalls == 1)
    }
    
    // MARK: - Helpers
    
    private struct Screen {
        let root: NavigationRootCoordinator
        let tabs: NavigationTabCoordinator<TestTab>
        let host: UIViewController
        let webPage: UIViewController
        let window: UIWindow
    }
    
    /// The sign-in's web page going away as the session starts: the tabs become the root under the sign-in's logo.
    private func showSignInWebPageGoingAway(animated: Bool = true) async throws -> Screen {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let root = NavigationRootCoordinator()
        root.setRootCoordinator(CoverTestCoordinator())
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: root.toPresentable())
        window.rootViewController = host
        window.makeKeyAndVisible()
        
        let webPage = UIViewController()
        host.present(webPage, animated: true)
        try await waitUntil { webPage.viewIfLoaded?.window != nil && !webPage.isBeingPresented }
        
        host.dismiss(animated: animated)
        root.setCoverCoordinator(CoverTestCoordinator())
        let tabs = NavigationTabCoordinator<TestTab>()
        tabs.setTabs([.init(coordinator: CoverTestCoordinator(), details: .init(tag: .chats, title: "Chats", icon: \.chat, selectedIcon: \.chatSolid))])
        root.setRootCoordinator(tabs)
        return Screen(root: root, tabs: tabs, host: host, webPage: webPage, window: window)
    }
    
    /// Once the web page is gone, SwiftUI presents what it held back within a few frames.
    private func settle(_ screen: Screen) async throws {
        try await waitUntil { screen.webPage.presentingViewController == nil }
        try await Task.sleep(for: .milliseconds(500))
    }
    
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(condition())
    }
}

private class CoverTestCoordinator: CoordinatorProtocol { }
