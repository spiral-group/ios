//
// Copyright 2025 Element Creations Ltd.
// Copyright 2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SwiftUI

/// Class responsible for displaying an arbitrary number of coordinators within the tab bar.
@Observable class NavigationTabCoordinator<Tag: Hashable>: CoordinatorProtocol, CustomStringConvertible {
    struct Tab {
        let coordinator: CoordinatorProtocol
        let details: TabDetails
        var dismissalCallback: (() -> Void)?
    }
    
    @Observable class TabDetails {
        /// A unique tab that identifies the tab for selection.
        let tag: Tag
        let title: String
        /// AGENT-PLATFORM (Brief 0083, decision 386): a Compound icon with its selected form, or one of Spiral's own
        /// symbols, which the tab bar sizes and tints as it does the system's.
        enum Glyph {
            case compound(icon: KeyPath<CompoundIcons, Image>, selectedIcon: KeyPath<CompoundIcons, Image>)
            case symbol(String)
        }

        let glyph: Glyph
        // AGENT-PLATFORM (Brief 0083, question 343): the person's tab draws their avatar in place of the glyph.
        var avatar: SpiralTabAvatar? {
            didSet { avatarImages = [:] }
        }
        
        /// The images rendered so far: a tab's label is rebuilt on every update, and a renderer is slow.
        @ObservationIgnored private var avatarImages = [SpiralTabAvatar.Appearance: UIImage]()
        /// The symbol drawn so far, per appearance (decision 386).
        @ObservationIgnored private var symbolImages = [SpiralTabAvatar.Appearance: UIImage]()
        let accessibilityIdentifier: String?
        var badgeCount = 0
        /// AGENT-PLATFORM (1.0.4, multi-account iOS-5): what VoiceOver says of the count; the Settings tab counts other accounts.
        @ObservationIgnored var badgeAccessibilityDescription: (Int) -> String = UntranslatedL10n.a11yTabBadgeCount
        
        // AGENT-PLATFORM (coverage walk F3): the badge itself is not in the accessibility
        // tree; the tab's value carries the count for VoiceOver and UI tests.
        var badgeAccessibilityValue: String? {
            badgeCount > 0 ? badgeAccessibilityDescription(badgeCount) : nil
        }
        
        /// Provide the tab's split coordinator in here to have the tab bar automatically hidden
        /// when pushing a child into the split view's details on iPhone/compact iPad.
        weak var navigationSplitCoordinator: NavigationSplitCoordinator?
        
        init(tag: Tag, title: String, icon: KeyPath<CompoundIcons, Image>, selectedIcon: KeyPath<CompoundIcons, Image>, accessibilityIdentifier: String? = nil) {
            self.tag = tag
            self.title = title
            glyph = .compound(icon: icon, selectedIcon: selectedIcon)
            self.accessibilityIdentifier = accessibilityIdentifier
        }

        init(tag: Tag, title: String, symbol: String, accessibilityIdentifier: String? = nil) {
            self.tag = tag
            self.title = title
            glyph = .symbol(symbol)
            self.accessibilityIdentifier = accessibilityIdentifier
        }
        
        // AGENT-PLATFORM (Brief 0083, question 343): a tab bar takes an image, so the avatar comes as one in its own colours.
        @MainActor @ViewBuilder
        func iconView(for appearance: SpiralTabAvatar.Appearance) -> some View {
            if let image = avatarImage(for: appearance) {
                Image(uiImage: image)
                    .renderingMode(.original)
            } else {
                switch glyph {
                case .compound(let icon, let selectedIcon):
                    // AGENT-PLATFORM (1.0.5): the bar names its button after the icon, and an icon's own name is the asset's:
                    // VoiceOver read the Calls tab as «voiceCallSolid».
                    CompoundIcon(appearance.isSelected ? selectedIcon : icon)
                        .accessibilityLabel(title)
                case .symbol(let name):
                    // Decision 386: the bar redraws any symbol it is given as a one-colour template, which flattens
                    // its layers, so the symbol comes drawn: hierarchical, the lighter layer lighter, in the colour the
                    // bar gives that state.
                    if let image = symbolImage(named: name, for: appearance) {
                        Image(uiImage: image)
                            .renderingMode(.original)
                    }
                }
            }
        }
        
        /// The tab's symbol drawn hierarchically at the size the bar draws its symbols, in the bar's colours (`SpiralTabGlyph`).
        @MainActor
        private func symbolImage(named name: String, for appearance: SpiralTabAvatar.Appearance) -> UIImage? {
            if let image = symbolImages[appearance] {
                return image
            }
            let renderer = ImageRenderer(content: Image(name)
                .symbolRenderingMode(appearance.isContrastIncreased ? .monochrome : .hierarchical)
                .foregroundStyle(SpiralTabGlyph.color(isSelected: appearance.isSelected))
                .font(.system(size: Self.symbolPointSize, weight: .medium))
                .tabImageEnvironment(appearance))
            renderer.scale = appearance.displayScale
            let image = renderer.uiImage?.withRenderingMode(.alwaysOriginal)
            symbolImages[appearance] = image
            return image
        }

        /// The point size the bar draws its symbols at (measured on iOS 26: 20 pt).
        private static var symbolPointSize: CGFloat {
            20
        }

        @MainActor
        private func avatarImage(for appearance: SpiralTabAvatar.Appearance) -> UIImage? {
            // AGENT-PLATFORM (Brief 0083): read first, so a pass served from the cache still depends on the avatar.
            guard let avatar else { return nil }
            if let image = avatarImages[appearance] {
                return image
            }
            let image = avatar.image(for: appearance)
            avatarImages[appearance] = image
            return image
        }
        
        func barVisibility(in horizontalSizeClass: UserInterfaceSizeClass?) -> Visibility {
            if horizontalSizeClass == .compact, navigationSplitCoordinator?.detailCoordinator != nil {
                // Whilst we support pushing screens on the stack in the sidebarCoordinator, in practice
                // we never do that, so simply checking that the detailCoordinator exists is enough.
                .hidden
            } else {
                .automatic
            }
        }
    }
    
    // MARK: Tabs
    
    fileprivate struct TabModule: Identifiable {
        let module: NavigationModule
        let details: TabDetails
        
        var id: ObjectIdentifier {
            module.id
        }
        
        var coordinator: CoordinatorProtocol? {
            module.coordinator
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-6): the identity of this coordinator's view (`toPresentable`). A stored
    /// value, not `ObjectIdentifier(self)`: a freed coordinator's address can be reused by the next one.
    private let identity = UUID()

    fileprivate var tabModules = [TabModule]() {
        didSet {
            let diffs = tabModules.map(\.module).difference(from: oldValue.map(\.module))
            diffs.forEach { change in
                switch change {
                case .insert(_, let module, _):
                    logPresentationChange("Set tab", module)
                    module.coordinator?.start()
                case .remove(_, let module, _):
                    logPresentationChange("Remove tab", module)
                    module.tearDown()
                }
            }
        }
    }
    
    /// The current set of coordinators displayed by the tabs.
    var tabCoordinators: [any CoordinatorProtocol] {
        tabModules.compactMap(\.module.coordinator)
    }
    
    /// AGENT-PLATFORM (decision 301): the tabs' tags in display order; the bar and the iPad rail both draw `tabModules`.
    var tabTags: [Tag] {
        tabModules.map(\.details.tag)
    }
    
    /// Updates the displayed tabs with the provided array.
    func setTabs(_ tabs: [Tab], animated: Bool = true) {
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            tabModules = tabs.map { TabModule(module: .init($0.coordinator, dismissalCallback: $0.dismissalCallback), details: $0.details) }
        }
        
        selectedTab = tabModules.first?.details.tag
    }
    
    /// The currently selected tab's tag.
    var selectedTab: Tag? {
        // AGENT-PLATFORM (1.0.3): the tab left behind stays alive, so a field focused in it would keep the keyboard.
        didSet {
            guard selectedTab != oldValue else { return }
            KeyboardDismissal.endEditing()
            if let selectedTab { tabSelected?(selectedTab) } // AGENT-PLATFORM (1.0.5)
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): another tab is being shown, before it is drawn: a person's tap or the app's own move.
    @ObservationIgnored var tabSelected: ((Tag) -> Void)?
    
    // MARK: - AGENT-PLATFORM (1.0.4, multi-account iOS-5): a long press on a tab
    
    /// A long press on one tab: on the iPhone bar, and on the iPad rail's button. The tab shown doesn't change.
    struct TabLongPress {
        let tag: Tag
        /// The same action for VoiceOver, which can't long-press.
        let accessibilityActionName: String
        let action: () -> Void
    }
    
    /// `nil`: no long press is installed, and the bar is as upstream's.
    var tabLongPress: TabLongPress? {
        didSet { if tabLongPress == nil { releaseHeldSelection() } }
    }
    
    /// The tab a long press is on, until a moment after it ends or until the sheet it opened closes, whichever is first:
    /// the bar may select it on release, and the rail's button on its tap, and neither is the person asking for it.
    @ObservationIgnored private var tabHeldFromSelection: Tag?
    @ObservationIgnored private var heldSelectionRelease: Task<Void, Never>?
    
    /// A selection from the bar or the rail, which the tab under a long press doesn't take.
    func selectFromTabBar(_ tag: Tag?) {
        guard tag != tabHeldFromSelection else {
            MXLog.info("Kept the tab shown: the selection came from a long press.")
            return
        }
        selectedTab = tag
    }
    
    /// The long press on `tabLongPress`'s tab began: its action runs, and its tab isn't selected by the press.
    func tabLongPressBegan() {
        guard let tabLongPress else { return }
        heldSelectionRelease?.cancel()
        tabHeldFromSelection = selectedTab == tabLongPress.tag ? nil : tabLongPress.tag
        tabLongPress.action()
    }
    
    /// The press ended. The bar's own selection on release lands just after, so the hold outlasts it a little.
    func tabLongPressEnded(holdingFor delay: Duration = .milliseconds(600)) {
        heldSelectionRelease?.cancel()
        heldSelectionRelease = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.tabHeldFromSelection = nil
        }
    }
    
    /// A tap after the press is the person's again.
    private func releaseHeldSelection() {
        heldSelectionRelease?.cancel()
        heldSelectionRelease = nil
        tabHeldFromSelection = nil
    }
    
    /// The details of the tab with `tag`.
    func tabDetails(for tag: Tag) -> TabDetails? {
        tabModules.first { $0.details.tag == tag }?.details
    }
    
    // MARK: Sheets
    
    fileprivate var sheetModule: NavigationModule? {
        didSet {
            if let oldValue {
                logPresentationChange("Remove sheet", oldValue)
                oldValue.tearDown()
            }
            
            // AGENT-PLATFORM (1.0.4, multi-account iOS-5): the sheet a long press opened has closed.
            if sheetModule == nil { releaseHeldSelection() }
            
            if let sheetModule {
                logPresentationChange("Set sheet", sheetModule)
                sheetModule.coordinator?.start()
            }
        }
    }
    
    var presentationDetents: Set<PresentationDetent> = []
    
    /// The currently presented sheet coordinator.
    var sheetCoordinator: (any CoordinatorProtocol)? {
        sheetModule?.coordinator
    }
    
    /// Present a sheet on top of the stack. If this NavigationStackCoordinator is embedded within a NavigationSplitCoordinator
    /// then the presentation will be proxied to the split
    /// - Parameters:
    ///   - coordinator: the coordinator to display
    ///   - animated: whether to animate the transition or not. Default is true
    ///   - dismissalCallback: called when the sheet has been dismissed, programatically or otherwise
    func setSheetCoordinator(_ coordinator: (any CoordinatorProtocol)?, animated: Bool = true, dismissalCallback: (() -> Void)? = nil) {
        guard let coordinator else {
            sheetModule = nil
            return
        }
        
        if sheetModule?.coordinator === coordinator {
            fatalError("Cannot use the same coordinator more than once")
        }
        
        // AGENT-PLATFORM (1.0.3): a field under it must not keep the keyboard; a sheet doesn't show over another one,
        // whose field is then still the one on screen.
        if !hasModalAboveTheOverlay { KeyboardDismissal.endEditing() }
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            sheetModule = NavigationModule(coordinator, dismissalCallback: dismissalCallback)
        }
    }
    
    // MARK: Full Screen Cover
    
    fileprivate var fullScreenCoverModule: NavigationModule? {
        didSet {
            if let oldValue {
                logPresentationChange("Remove fullscreen cover", oldValue)
                oldValue.tearDown()
            }
            
            if let fullScreenCoverModule {
                logPresentationChange("Set fullscreen cover", fullScreenCoverModule)
                fullScreenCoverModule.coordinator?.start()
            }
            
            // AGENT-PLATFORM (1.0.3, 1.0.4): a cover replaced or removed before it appeared isn't to be seen; if it still
            // comes, `fullScreenCoverIsOnScreen` takes it down.
            fullScreenCoverPresentationCallback.take()?()
        }
    }
    
    // AGENT-PLATFORM (1.0.3): called once the cover is on screen, or once it is gone without having appeared.
    @ObservationIgnored fileprivate var fullScreenCoverPresentationCallback: (() -> Void)?
    
    /// The currently presented fullscreen cover coordinator
    /// Fullscreen covers will be presented through the NavigationSplitCoordinator if provided
    var fullScreenCoverCoordinator: (any CoordinatorProtocol)? {
        fullScreenCoverModule?.coordinator
    }
    
    /// Present a fullscreen cover on top of the stack. If this NavigationStackCoordinator is embedded within a NavigationSplitCoordinator
    /// then the presentation will be proxied to the split
    /// - Parameters:
    ///   - coordinator: the coordinator to display
    ///   - animated: whether to animate the transition or not. Default is true
    ///   - dismissalCallback: called when the fullscreen cover has been dismissed, programatically or otherwise
    ///   - presentationCallback: AGENT-PLATFORM (1.0.3): called once the cover is on screen, or once it is replaced
    ///   or removed without having appeared
    func setFullScreenCoverCoordinator(_ coordinator: (any CoordinatorProtocol)?, animated: Bool = true, dismissalCallback: (() -> Void)? = nil,
                                       presentationCallback: (() -> Void)? = nil) {
        guard let coordinator else {
            fullScreenCoverModule = nil
            return
        }
        
        if fullScreenCoverModule?.coordinator === coordinator {
            fatalError("Cannot use the same coordinator more than once")
        }
        
        // AGENT-PLATFORM (1.0.3): a field under it must not keep the keyboard; a cover doesn't show over a sheet, whose
        // field is then still the one on screen.
        if !hasModalAboveTheOverlay { KeyboardDismissal.endEditing() }
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            fullScreenCoverModule = NavigationModule(coordinator, dismissalCallback: dismissalCallback)
        }
        fullScreenCoverPresentationCallback = presentationCallback // AGENT-PLATFORM (1.0.3)
    }
    
    /// AGENT-PLATFORM (1.0.3, 1.0.4): UIKit has a cover on screen. The current one calls back. One taken back or replaced
    /// before it got there goes: SwiftUI presents a cover it was asked for even when the request is withdrawn while its
    /// presenter is still busy (the sign-in's web page going away), and then never takes it down. Onboarding finished
    /// within that time after «Add account», and its logo stayed over the chats.
    fileprivate func fullScreenCoverIsOnScreen(_ module: NavigationModule, presentedBy controller: UIViewController) {
        guard module === fullScreenCoverModule else {
            guard let presenter = controller.presentingViewController else {
                MXLog.error("A fullscreen cover taken back before it was on screen has no presenter and can't be taken down")
                return
            }
            MXLog.info("Dismissing a fullscreen cover that was taken back before it was on screen")
            presenter.dismiss(animated: false)
            return
        }
        fullScreenCoverPresentationCallback.take()?()
    }
    
    // MARK: - Overlay
    
    fileprivate var overlayModule: NavigationModule? {
        didSet {
            if let oldValue {
                logPresentationChange("Remove overlay", oldValue)
                oldValue.tearDown()
            }
            
            if let overlayModule {
                logPresentationChange("Set overlay", overlayModule)
                overlayModule.coordinator?.start()
            }
        }
    }
    
    /// The currently displayed overlay coordinator
    var overlayCoordinator: (any CoordinatorProtocol)? {
        overlayModule?.coordinator
    }
    
    enum OverlayPresentationMode { case fullScreen, minimized }
    // AGENT-PLATFORM: readable, so a test can see a call route return to its screen.
    fileprivate(set) var overlayPresentationMode: OverlayPresentationMode = .minimized
    
    /// Present an overlay on top of the tab view
    /// - Parameters:
    ///   - coordinator: the coordinator to display
    ///   - presentationMode: how the coordinator should be presented
    ///   - animated: whether the transition should be animated
    ///   - dismissalCallback: called when the overlay has been dismissed, programatically or otherwise
    func setOverlayCoordinator(_ coordinator: (any CoordinatorProtocol)?,
                               presentationMode: OverlayPresentationMode = .fullScreen,
                               animated: Bool = true,
                               dismissalCallback: (() -> Void)? = nil) {
        guard let coordinator else {
            overlayModule = nil
            return
        }
        
        if overlayModule?.coordinator === coordinator {
            fatalError("Cannot use the same coordinator more than once")
        }
        
        // AGENT-PLATFORM (1.0.3): a field under it must not keep the keyboard — unless a modal the call spares stays
        // above it, whose field is still the one on screen.
        if !hasModalAboveTheOverlay { KeyboardDismissal.endEditing() }
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            overlayPresentationMode = presentationMode
            overlayModule = NavigationModule(coordinator, dismissalCallback: dismissalCallback)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, defect #30's remainder): the tab's screens are what the person sees: it is the selected tab,
    /// no overlay is full screen over the tabs (a minimised call is a bar above them and hides nothing), and this
    /// coordinator shows no sheet or full-screen cover of its own over them (the in-app ring, the invite welcome, session
    /// verification, the sign-out backup sheet). Observable, as it reads only observed properties, all of them on every call.
    func isShowingTab(_ tag: Tag) -> Bool {
        let isSelected = selectedTab == tag
        let hasOverlay = overlayModule != nil
        let isOverlayFullScreen = overlayPresentationMode == .fullScreen
        let hasModal = sheetModule != nil || fullScreenCoverModule != nil
        return isSelected && !(hasOverlay && isOverlayFullScreen) && !hasModal
    }

    /// Updates the presentation of the overlay coordinator.
    /// - Parameters:
    ///   - mode: The type of presentation to use.
    ///   - animated: whether the transition should be animated
    func setOverlayPresentationMode(_ mode: OverlayPresentationMode, animated: Bool = true) {
        // AGENT-PLATFORM (1.0.3): the call coming full screen over a field, or going to its bar over the chat with a field
        // in the call focused, takes the keyboard with it.
        if mode != overlayPresentationMode, mode == .minimized || !hasModalAboveTheOverlay { KeyboardDismissal.endEditing() }
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            overlayPresentationMode = mode
        }
    }
    
    // AGENT-PLATFORM (1.0.2, DEBT "a call under the sheet"): the overlay is drawn on the tab view, so every
    // sheet and cover (this coordinator's, and its tabs' splits' and stacks') sits above it. A call closes
    // the ones its owner lets go (the operator: the call wins); `spare` keeps the rest. A sheet's own
    // sheets go with it.
    enum OverlayCoveringModal { case sheet, fullScreenCover }
    
    /// AGENT-PLATFORM (1.0.3): a sheet or cover is up over the tab view (its own, or a tab's split's or stack's) — what the
    /// call spares stays above the call screen, so its field keeps the keyboard.
    var hasModalAboveTheOverlay: Bool {
        if sheetModule != nil || fullScreenCoverModule != nil { return true }
        return tabCoordinators.contains { coordinator in
            switch coordinator {
            case let split as NavigationSplitCoordinator: split.sheetCoordinator != nil || split.fullScreenCoverCoordinator != nil
            case let stack as NavigationStackCoordinator: stack.sheetCoordinator != nil || stack.fullScreenCoverCoordinator != nil
            default: false
            }
        }
    }

    /// Dismisses the sheets and fullscreen covers presented over the tab view that `spare` doesn't keep, through
    /// the same teardown as a swipe.
    /// - Parameters:
    ///   - spare: true for a modal that must stay above the overlay.
    ///   - animated: whether the dismissals are animated.
    func dismissModalsCoveringTheOverlay(sparing spare: (any CoordinatorProtocol, OverlayCoveringModal) -> Bool,
                                         animated: Bool = true) {
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        
        withTransaction(transaction) {
            if let sheetCoordinator, !spare(sheetCoordinator, .sheet) {
                sheetModule = nil
            }
            if let fullScreenCoverCoordinator, !spare(fullScreenCoverCoordinator, .fullScreenCover) {
                fullScreenCoverModule = nil
            }
            for coordinator in tabCoordinators {
                switch coordinator {
                case let split as NavigationSplitCoordinator:
                    if let sheet = split.sheetCoordinator, !spare(sheet, .sheet) { split.setSheetCoordinator(nil) }
                    if let cover = split.fullScreenCoverCoordinator, !spare(cover, .fullScreenCover) { split.setFullScreenCoverCoordinator(nil) }
                case let stack as NavigationStackCoordinator:
                    if let sheet = stack.sheetCoordinator, !spare(sheet, .sheet) { stack.setSheetCoordinator(nil) }
                    if let cover = stack.fullScreenCoverCoordinator, !spare(cover, .fullScreenCover) { stack.setFullScreenCoverCoordinator(nil) }
                default:
                    break
                }
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): whether `keep` holds one of the sheets and covers ``dismissModalsCoveringTheOverlay(sparing:animated:)``
    /// reaches. Observable, as it reads only observed properties.
    func hasModalCoveringTheOverlay(keptBy keep: (any CoordinatorProtocol, OverlayCoveringModal) -> Bool) -> Bool {
        if let sheetCoordinator, keep(sheetCoordinator, .sheet) { return true }
        if let fullScreenCoverCoordinator, keep(fullScreenCoverCoordinator, .fullScreenCover) { return true }
        return tabCoordinators.contains { coordinator in
            let modals: [(any CoordinatorProtocol)?] = switch coordinator {
            case let split as NavigationSplitCoordinator: [split.sheetCoordinator, split.fullScreenCoverCoordinator]
            case let stack as NavigationStackCoordinator: [stack.sheetCoordinator, stack.fullScreenCoverCoordinator]
            default: []
            }
            return zip(modals, [OverlayCoveringModal.sheet, .fullScreenCover]).contains { modal, kind in
                modal.map { keep($0, kind) } ?? false
            }
        }
    }
    
    /// Whether a modal shows a screen marked ``HoldsItsModalAboveACall``, anywhere in it or in the modals it
    /// presents itself. A stack's own `isInteractiveDismissDisabled` doesn't count: the post catalogue sets it
    /// against a gesture clash inside a post (question 412), not to keep anything, and a call closes it.
    static func modalRefusesToBeClosedByACall(_ coordinator: any CoordinatorProtocol) -> Bool {
        switch coordinator {
        case is HoldsItsModalAboveACall:
            return true
        case let stack as NavigationStackCoordinator:
            let shown = [stack.rootCoordinator, stack.sheetCoordinator, stack.fullScreenCoverCoordinator].compactMap(\.self) + stack.stackCoordinators
            return shown.contains { modalRefusesToBeClosedByACall($0) }
        case let split as NavigationSplitCoordinator:
            let shown = [split.sidebarCoordinator, split.detailCoordinator, split.sheetCoordinator, split.fullScreenCoverCoordinator].compactMap(\.self)
            return shown.contains { modalRefusesToBeClosedByACall($0) }
        default:
            return false
        }
    }
    
    /// AGENT-PLATFORM (1.0.5, Q9 review): whether anything is presented above the tabs: a sheet, a cover or the call's
    /// overlay (full screen or not), on the tabs or in any of them at any depth. Observable.
    var presentsAnything: Bool {
        sheetCoordinator != nil || fullScreenCoverCoordinator != nil || overlayCoordinator != nil
            || tabCoordinators.contains { coordinatorPresentsAnything($0) }
    }
    
    // MARK: - CoordinatorProtocol

    /// No idea if this is particuarly needed for the TabView but we do this for the NavigationStackCoordinator and NavigationSplitCoordinator so it
    /// doesn't seem to harm to also do it here.
    func stop() {
        sheetModule?.tearDown()
        fullScreenCoverModule?.tearDown()
        
        tabModules.forEach { $0.module.tearDown() }
    }
    
    func toPresentable() -> AnyView {
        // AGENT-PLATFORM (1.0.4, multi-account iOS-6): one view per coordinator. A sign-out that hands over to the next
        // account within a frame or two swaps one tab coordinator for another in the root's slot, and SwiftUI kept the
        // old `TabView`: its bar came back minimised, as the signed-out account's Settings had left it.
        AnyView(NavigationTabCoordinatorView(navigationTabCoordinator: self).id(identity))
    }
    
    // MARK: - CustomStringConvertible
    
    var description: String {
        guard !tabModules.isEmpty else { return "NavigationTabCoordinator(Empty)" }
        return "NavigationTabCoordinator(\(tabCoordinators)"
    }
    
    // MARK: - Private
    
    private func logPresentationChange(_ change: String, _ module: NavigationModule) {
        if let coordinator = module.coordinator {
            MXLog.info("\(self) \(change): \(coordinator)")
        }
    }
}

extension EnvironmentValues {
    /// The horizontal size class of the ``NavigationTabCoordinatorView`` that contains this view.
    /// This provides a stable value regardless of whether the ``TabRailView`` is in the layout hierarchy.
    ///
    /// The rail consumes width and can cause a layout loop with the ``NavigationSplitCoordinatorView``
    /// when the split becomes compact, hides the rail but then has enough space to become regular and so
    /// attempts to show the rail etc.
    @Entry var tabViewHorizontalSizeClass: UserInterfaceSizeClass?

    // AGENT-PLATFORM (Brief 0063, native call UI G9): whether the overlay is
    // currently minimized. A self-minimizing overlay reads it to render its
    // compact bar instead of being hidden entirely.
    @Entry var isOverlayMinimized = false
    
    /// AGENT-PLATFORM (1.0.5, Q9 group 5): whether the layout shown has the long press on a tab (``TabLongPressLayout``).
    @Entry var offersTabLongPress = false
}

/// AGENT-PLATFORM (1.0.5, Q9 group 5): which layouts of ``NavigationTabCoordinatorView`` have `tabLongPress`, and its
/// VoiceOver action. The rail (iOS 26+, regular width, no bar on a vertical edge) and the bar at compact width do; the
/// system bar at regular width (iPad on iOS 18–25, DECISIONS «iPad» of the 1.0.4 accounts on the Settings tab) has none.
enum TabLongPressLayout {
    static func offersTabLongPress(horizontalSizeClass: UserInterfaceSizeClass?, hasToolbarVerticalEdge: Bool, hasRail: Bool) -> Bool {
        if horizontalSizeClass == .regular, !hasToolbarVerticalEdge, hasRail {
            return true // `tabRailLayout`
        }
        return horizontalSizeClass == .compact // `tabViewLayout`, as `updateTabBarLongPress` installs it
    }
}

// AGENT-PLATFORM (Brief 0063, native call UI G9): an overlay coordinator that
// renders its own minimized representation — a call bar — instead of being
// faded out. Hiding a native call entirely would also hide a running
// recording, which is a disclosure regression, not a cosmetic one.
protocol SelfMinimizingOverlayCoordinator: CoordinatorProtocol { }

// AGENT-PLATFORM (1.0.2, DEBT "a call under the sheet"): a screen its person can't swipe away (a recovery key
// to note down, a PIN being set, a device-owner check holding a continuation). A call doesn't close the modal
// that shows it; the call stays under it, as a gate wins over a call.
protocol HoldsItsModalAboveACall: CoordinatorProtocol { }

private struct NavigationTabCoordinatorView<Tag: Hashable>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme // AGENT-PLATFORM (Brief 0083, question 343)
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast // AGENT-PLATFORM (1.0.3): Increase Contrast
    @Environment(\.legibilityWeight) private var legibilityWeight // AGENT-PLATFORM (1.0.3): Bold Text
    @Environment(\.displayScale) private var displayScale // AGENT-PLATFORM (Brief 0083, question 343)
    /// The edge the system places bars on (e.g. iPhone Duo), so we can keep the default tab bar there.
    @Environment(\.backportToolbarVerticalEdge) private var toolbarVerticalEdge
    
    @Bindable var navigationTabCoordinator: NavigationTabCoordinator<Tag>
    
    @State private var standardAppearance = UITabBarAppearance()
    @State private var railBackgroundColor: Color = .compound.bgCanvasDefault
    @State private var tabBarLongPress = TabBarLongPress() // AGENT-PLATFORM (1.0.4, multi-account iOS-5)
    
    var body: some View {
        // AGENT-PLATFORM (Brief 0063, G9): the minimized call bar is a
        // physical SIBLING of the app, stacked above it, so the app is
        // literally shorter while a call is minimized.
        //
        // A `.safeAreaInset` here was not enough. The tabs host SwiftUI
        // `NavigationStack`s, which are backed by `UINavigationController`s,
        // and a navigation bar positions itself from the WINDOW's safe area —
        // not from a SwiftUI inset applied outside it. So the app laid out
        // below the bar while the room's own navigation bar kept drawing at
        // the top, underneath the green (found on a device, and again after
        // the inset "fix"). Shrinking the container is the only version of
        // this that a nested navigation controller cannot ignore.
        VStack(spacing: 0) {
            minimizedOverlayBar

            appContent
        }
    }

    /// The bar a self-minimizing overlay draws for itself. Kept separate from
    /// the app content so the two are siblings in one stack rather than one
    /// being an inset or an overlay on the other.
    @ViewBuilder
    private var minimizedOverlayBar: some View {
        if let coordinator = navigationTabCoordinator.overlayModule?.coordinator,
           navigationTabCoordinator.overlayPresentationMode == .minimized,
           coordinator is SelfMinimizingOverlayCoordinator {
            coordinator.toPresentable()
                .environment(\.isOverlayMinimized, true)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var appContent: some View {
        tabView
            .background { // AGENT-PLATFORM (1.0.5): no gap under a title when the call's bar comes
                if #available(iOS 27, *) { NavigationContentRelayout().ignoresSafeArea().accessibilityHidden(true) }
            }
            .environment(\.tabViewHorizontalSizeClass, horizontalSizeClass)
            .onChange(of: horizontalSizeClass, initial: true) { navigationTabCoordinator.setSplitsCompact(horizontalSizeClass == .compact) } // AGENT-PLATFORM (1.0.5)
            .environment(\.offersTabLongPress, offersTabLongPress) // AGENT-PLATFORM (1.0.5, Q9 group 5)
            .sheet(item: $navigationTabCoordinator.sheetModule) { module in
                module.coordinator?.toPresentable()
                    .id(module.id)
            }
            .fullScreenCover(item: $navigationTabCoordinator.fullScreenCoverModule) { module in
                ZStack {
                    // AGENT-PLATFORM (1.0.4): see `fullScreenCoverIsOnScreen`.
                    FullScreenCoverAppearanceProbe { navigationTabCoordinator.fullScreenCoverIsOnScreen(module, presentedBy: $0) }
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                    
                    module.coordinator?.toPresentable()
                        .id(module.id)
                }
            }
            .accessibilityHidden(navigationTabCoordinator.overlayModule?.coordinator != nil && navigationTabCoordinator.overlayPresentationMode == .fullScreen)
            .overlay {
                Group {
                    if let coordinator = navigationTabCoordinator.overlayModule?.coordinator {
                        let isMinimized = navigationTabCoordinator.overlayPresentationMode == .minimized
                        // The self-minimizing overlay is drawn by the sibling
                        // bar above while minimized; a PiP-style overlay stays
                        // mounted here invisibly so its media keeps running.
                        if !(isMinimized && coordinator is SelfMinimizingOverlayCoordinator) {
                            coordinator.toPresentable()
                                .opacity(isMinimized ? 0 : 1)
                                .environment(\.isOverlayMinimized, isMinimized)
                                .transition(.opacity)
                        }
                    }
                }
                .animation(.elementDefault, value: navigationTabCoordinator.overlayPresentationMode)
                .animation(.elementDefault, value: navigationTabCoordinator.overlayModule)
            }
    }
    
    /// AGENT-PLATFORM (1.0.5, Q9 group 5): what Chats' gesture banner may teach, following the size class.
    private var offersTabLongPress: Bool {
        guard navigationTabCoordinator.tabLongPress != nil else { return false }
        var hasRail = false
        if #available(iOS 26, *) { hasRail = true }
        return TabLongPressLayout.offersTabLongPress(horizontalSizeClass: horizontalSizeClass,
                                                     hasToolbarVerticalEdge: toolbarVerticalEdge != nil,
                                                     hasRail: hasRail)
    }
    
    @ViewBuilder
    var tabView: some View {
        if horizontalSizeClass == .regular, toolbarVerticalEdge == nil, #available(iOS 26, *) {
            tabRailLayout
        } else {
            tabViewLayout
        }
    }
    
    var tabRailLayout: some View {
        // The rail is always shown. Removing it hands its width back to the split view, which then has
        // room for its sidebar again, which shows the rail, ad infinitum. Keeping it means the split's
        // width never depends on it and the two can't drive each other.
        HStack(spacing: 0) {
            TabRailView(navigationTabCoordinator: navigationTabCoordinator)
                .background(railBackgroundColor.ignoresSafeArea())
                .animation(.easeInOut(duration: 0.4).disabledDuringTests(), value: railBackgroundColor)
                .overlay(alignment: .trailing) { NavigationSidebarDivider() }
                .zIndex(1)
            
            if let module = navigationTabCoordinator.tabModules.first(where: { $0.details.tag == navigationTabCoordinator.selectedTab }) {
                module.coordinator?.toPresentable()
                    .id(module.id)
            }
        }
        // Match the rail's background to the colour of the split view's detail (or the root if there isn't a split).
        .onPreferenceChange(CompoundBackgroundPreferenceKey.self) { background in
            guard #unavailable(iOS 27) else { return } // The background is only necessary for iOS 26's inset sidebar.
            railBackgroundColor = background?.colorValue ?? .compound.bgCanvasDefault
        }
    }
    
    var tabViewLayout: some View {
        TabView(selection: Binding { navigationTabCoordinator.selectedTab } set: { navigationTabCoordinator.selectFromTabBar($0) }) {
            ForEach(navigationTabCoordinator.tabModules) { module in
                Tab(value: module.details.tag) {
                    module.coordinator?.toPresentable()
                        .id(module.id)
                        .toolbar(module.details.barVisibility(in: horizontalSizeClass), for: .tabBar)
                } label: {
                    Label {
                        Text(module.details.title)
                    } icon: {
                        // AGENT-PLATFORM (Brief 0083, question 343)
                        module.details.iconView(for: .init(isSelected: module.details.tag == navigationTabCoordinator.selectedTab,
                                                           colorScheme: colorScheme,
                                                           colorSchemeContrast: colorSchemeContrast,
                                                           legibilityWeight: legibilityWeight,
                                                           displayScale: displayScale))
                    }
                }
                .badge(module.details.badgeCount)
                .accessibilityValue(module.details.badgeAccessibilityValue ?? "", isEnabled: module.details.badgeAccessibilityValue != nil) // AGENT-PLATFORM (coverage walk F3)
                .accessibilityIdentifier(module.details.accessibilityIdentifier ?? "")
            }
        }
        .backportTabBarMinimizeBehaviorOnScrollDown()
        .introspect(.tabView, on: .supportedVersions, customize: configure)
        // AGENT-PLATFORM (1.0.4, multi-account iOS-5): `configure` attaches the bar; the long press follows its own inputs,
        // read here so a change of any of them redraws, from the first appearance on.
        .onChange(of: navigationTabCoordinator.tabLongPress?.tag, initial: true) { updateTabBarLongPress(isCompact: horizontalSizeClass == .compact) }
        .onChange(of: horizontalSizeClass) { updateTabBarLongPress(isCompact: horizontalSizeClass == .compact) }
        .onChange(of: navigationTabCoordinator.selectedTab) { updateTabBarLongPress(isCompact: horizontalSizeClass == .compact) }
    }
    
    private func configure(_ tabBarController: UITabBarController) {
        standardAppearance.configureWithDefaultBackground()
        // AGENT-PLATFORM (decision 306): the filled blue under the badge's white count (4.81:1; #0A84FF was 3.65:1 in dark).
        standardAppearance.stackedLayoutAppearance.normal.badgeBackgroundColor = .compound.bgAccentRest // iPhone Portrait
        standardAppearance.compactInlineLayoutAppearance.normal.badgeBackgroundColor = .compound.bgAccentRest // iPhone Landscape
        standardAppearance.inlineLayoutAppearance.normal.badgeBackgroundColor = .compound.bgAccentRest // iPadOS 17 (doesn't work for 18+)
        // AGENT-PLATFORM (Brief 0083): the selected state's too, on every layout. On iPhone (iOS 27 and 18.6) the app's
        // selected badge already took the normal colour; only the audit's preview window kept the system red (DECISIONS).
        standardAppearance.stackedLayoutAppearance.selected.badgeBackgroundColor = .compound.bgAccentRest
        standardAppearance.compactInlineLayoutAppearance.selected.badgeBackgroundColor = .compound.bgAccentRest
        standardAppearance.inlineLayoutAppearance.selected.badgeBackgroundColor = .compound.bgAccentRest
        // AGENT-PLATFORM (Brief 0083, decision 310): before Liquid Glass the selected title is white in dark and its
        // icon stays blue, as the storyboard draws it; the blue title read 3.9:1 over rows under the translucent bar.
        if #unavailable(iOS 26) {
            let selectedTitle: [NSAttributedString.Key: Any] = [.foregroundColor: Self.preGlassSelectedTitleColor]
            standardAppearance.stackedLayoutAppearance.selected.titleTextAttributes = selectedTitle
            standardAppearance.compactInlineLayoutAppearance.selected.titleTextAttributes = selectedTitle
            standardAppearance.inlineLayoutAppearance.selected.titleTextAttributes = selectedTitle
        }
        tabBarController.tabBar.standardAppearance = standardAppearance
        
        // AGENT-PLATFORM (Brief 0082 E2E): on iOS 27 a tab bar button copies its `UITab`'s identifier only
        // when the button is configured, which can be before SwiftUI has written the `Tab`'s identifier and
        // then never again: the E2E scenarios FD1, FD3, FD8 and FD10 found no Feed tab for 30 s. Each update
        // gives the identifier to the tab and to its buttons, found by title (unique per tab bar).
        let identifiers = navigationTabCoordinator.tabModules.reduce(into: [String: String]()) { identifiers, module in
            identifiers[module.details.title] = module.details.accessibilityIdentifier
        }
        for tab in tabBarController.tabs {
            if let identifier = identifiers[tab.title] {
                tab.accessibilityIdentifier = identifier
            }
        }
        Self.applyIdentifiers(identifiers, toButtonsIn: tabBarController.tabBar)
        
        // AGENT-PLATFORM (1.0.4, multi-account iOS-5): the long press goes on this bar, with whatever target it has now.
        tabBarLongPress.attach(to: tabBarController.tabBar)
        updateTabBarLongPress(isCompact: horizontalSizeClass == .compact)
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5): the long press on one tab, on iPhone (compact width); none without one.
    private func updateTabBarLongPress(isCompact: Bool) {
        let tags = navigationTabCoordinator.tabTags
        guard isCompact,
              let tabLongPress = navigationTabCoordinator.tabLongPress,
              let index = tags.firstIndex(of: tabLongPress.tag),
              let details = navigationTabCoordinator.tabDetails(for: tabLongPress.tag) else {
            tabBarLongPress.update(target: nil)
            return
        }
        tabBarLongPress.update(target: .init(index: index,
                                             tabCount: tags.count,
                                             title: details.title,
                                             accessibilityActionName: tabLongPress.accessibilityActionName,
                                             onBegan: { [weak navigationTabCoordinator] in navigationTabCoordinator?.tabLongPressBegan() },
                                             onEnded: { [weak navigationTabCoordinator] in navigationTabCoordinator?.tabLongPressEnded() }))
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 310): light keeps the tint's blue, dark takes the primary text colour.
    private static var preGlassSelectedTitleColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? .compound.textPrimary : .compound.textActionAccent
        }
    }
    
    /// The tab bar's buttons are UIKit's own views; each is labelled with its tab's title.
    private static func applyIdentifiers(_ identifiers: [String: String], toButtonsIn view: UIView) {
        if view is UIControl, let label = view.accessibilityLabel, let identifier = identifiers[label] {
            view.accessibilityIdentifier = identifier
        }
        for subview in view.subviews {
            applyIdentifiers(identifiers, toButtonsIn: subview)
        }
    }
}

struct TabRailView<Tag: Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme // AGENT-PLATFORM (Brief 0083, question 343)
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast // AGENT-PLATFORM (1.0.3): Increase Contrast
    @Environment(\.legibilityWeight) private var legibilityWeight // AGENT-PLATFORM (1.0.3): Bold Text
    @Environment(\.displayScale) private var displayScale // AGENT-PLATFORM (Brief 0083, question 343)
    
    let navigationTabCoordinator: NavigationTabCoordinator<Tag>
    
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(navigationTabCoordinator.tabModules) { module in
                    let isSelected = module.details.tag == navigationTabCoordinator.selectedTab
                    // AGENT-PLATFORM (1.0.4, multi-account iOS-5): the tab's long press, if it has one.
                    let tabLongPress = navigationTabCoordinator.tabLongPress.flatMap { $0.tag == module.details.tag ? $0 : nil }
                    Button {
                        navigationTabCoordinator.selectFromTabBar(module.details.tag) // AGENT-PLATFORM (1.0.4)
                    } label: {
                        Label {
                            Text(module.details.title)
                        } icon: {
                            // AGENT-PLATFORM (Brief 0083, question 343)
                            module.details.iconView(for: .init(isSelected: isSelected,
                                                               colorScheme: colorScheme,
                                                               colorSchemeContrast: colorSchemeContrast,
                                                               legibilityWeight: legibilityWeight,
                                                               displayScale: displayScale))
                                .foregroundStyle(SpiralTabGlyph.color(isSelected: isSelected)) // AGENT-PLATFORM (1.0.5): a Compound icon in the drawn ones' colours.
                        }
                    }
                    .buttonStyle(TabButtonStyle(isSelected: isSelected))
                    .modifier(TabRailLongPress(tabLongPress: tabLongPress, navigationTabCoordinator: navigationTabCoordinator)) // AGENT-PLATFORM (1.0.4)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier(module.details.accessibilityIdentifier ?? "")
                    .accessibilityValue(module.details.badgeAccessibilityValue ?? "", isEnabled: module.details.badgeAccessibilityValue != nil) // AGENT-PLATFORM (coverage walk F3)
                    .overlay(alignment: .topTrailing) {
                        if module.details.badgeCount > 0 {
                            NotificationCountBadge(count: module.details.badgeCount, size: .small)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom)
        }
        .scrollBounceBehavior(.basedOnSize)
        .backportContainerCornerOffset(.top, sizeToFit: true)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5): the rail's form of the bar's long press, and its VoiceOver action.
    private struct TabRailLongPress: ViewModifier {
        let tabLongPress: NavigationTabCoordinator<Tag>.TabLongPress?
        let navigationTabCoordinator: NavigationTabCoordinator<Tag>
        
        func body(content: Content) -> some View {
            if let tabLongPress {
                content
                    .simultaneousGesture(LongPressGesture(minimumDuration: TabBarLongPress.minimumPressDuration,
                                                          maximumDistance: TabBarLongPress.allowableMovement)
                            .onEnded { _ in
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                navigationTabCoordinator.tabLongPressBegan()
                                // The button's tap comes on release, which a long press can't tell. The sheet closing
                                // releases the hold; this is the backstop if no sheet opened.
                                navigationTabCoordinator.tabLongPressEnded(holdingFor: .seconds(3))
                            })
                    .accessibilityAction(named: tabLongPress.accessibilityActionName) {
                        navigationTabCoordinator.tabLongPressBegan()
                        navigationTabCoordinator.tabLongPressEnded()
                    }
            } else {
                content
            }
        }
    }
    
    struct TabButtonStyle: ButtonStyle {
        let isSelected: Bool
        
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .labelStyle(.iconOnly)
                .foregroundStyle(.compound.iconPrimary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(capsuleColor(isPressed: configuration.isPressed), in: .capsule)
                .contentShape(.capsule)
        }
        
        func capsuleColor(isPressed: Bool) -> Color {
            if isSelected {
                .compound.bgSubtleSecondary
            } else if isPressed {
                .compound.bgSubtleSecondary.opacity(0.5)
            } else {
                .clear
            }
        }
    }
}

/// AGENT-PLATFORM (1.0.4): calls back with itself once the full-screen cover holding it is on screen, as UIKit has it
/// (SwiftUI's `onAppear` can come before UIKit has presented the cover at all).
private struct FullScreenCoverAppearanceProbe: UIViewControllerRepresentable {
    let didAppear: (UIViewController) -> Void
    
    func makeUIViewController(context: Context) -> ProbeViewController {
        ProbeViewController(didAppear: didAppear)
    }
    
    func updateUIViewController(_ controller: ProbeViewController, context: Context) {
        controller.didAppear = didAppear
    }
    
    final class ProbeViewController: UIViewController {
        var didAppear: (UIViewController) -> Void
        
        init(didAppear: @escaping (UIViewController) -> Void) {
            self.didAppear = didAppear
            super.init(nibName: nil, bundle: nil)
        }
        
        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            didAppear(self)
        }
    }
}

// AGENT-PLATFORM (1.0.5, Q9 review): a coordinator that knows whether it presents anything above itself.
protocol PresentsAboveItself: AnyObject {
    var presentsAnything: Bool { get }
}

extension NavigationTabCoordinator: PresentsAboveItself { }

/// AGENT-PLATFORM (1.0.5, Q9 review): whether `coordinator` presents a sheet or a cover, or holds a coordinator that
/// does, at any depth. What a root's own modal would have to wait for: SwiftUI presents one modal at a time. Observable.
func coordinatorPresentsAnything(_ coordinator: any CoordinatorProtocol) -> Bool {
    switch coordinator {
    case let holder as any PresentsAboveItself:
        return holder.presentsAnything
    case let stack as NavigationStackCoordinator:
        guard stack.sheetCoordinator == nil, stack.fullScreenCoverCoordinator == nil else { return true }
        return ([stack.rootCoordinator].compactMap(\.self) + stack.stackCoordinators).contains { coordinatorPresentsAnything($0) }
    case let split as NavigationSplitCoordinator:
        guard split.sheetCoordinator == nil, split.fullScreenCoverCoordinator == nil else { return true }
        return [split.sidebarCoordinator, split.detailCoordinator].compactMap(\.self).contains { coordinatorPresentsAnything($0) }
    default:
        return false
    }
}

private extension UIWindow {
    var isFullScreen: Bool {
        frame.size == windowScene?.screen.bounds.size
    }
}
