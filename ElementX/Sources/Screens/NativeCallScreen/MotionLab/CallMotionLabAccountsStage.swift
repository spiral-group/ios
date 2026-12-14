//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, multi-account iOS-5, operator 2026-11-30): the account switcher on the Settings tab, as a
// probe. The operator asked whether the quick switch could live on the Settings tab, which already carries the
// person's avatar (as Instagram's profile tab and WhatsApp's Settings tab do). The system tab bar on iPhone has no menu
// of its own for a tab (SwiftUI's `TabContent.contextMenu` is for the iPad sidebar), and on iOS 26 a long press on the
// bar is the system's: it lifts the glass selection bubble to drag between tabs. This stage puts a real `TabView`
// with Spiral's four tabs on screen and tries both ways in:
//
// - Long press: a `UILongPressGestureRecognizer` on the `UITabBar`, recognised alongside the bar's own gestures, that
//   opens the accounts sheet when the press stays on the Settings tab.
// - Context menu: SwiftUI's `contextMenu` on the Settings tab, to see whether the iPhone bar shows it at all.
//
// The log at the top of Chats says what fired and where. Picking an account swaps the tab's avatar.
//
// `-SpiralCallMotionLabStage Accounts`. Staging and Debug builds only.

#if DEBUG || SPIRAL_STAGING

import Compound
import SpiralTokens
import SwiftUI
import UIKit

struct CallMotionLabAccountsStage: View {
    enum Tag: Hashable { case chats, feed, agents, settings }

    enum Mechanism: String, CaseIterable, Identifiable {
        case longPress = "Long press"
        case contextMenu = "Context menu"

        var id: Self {
            self
        }
    }

    struct Account: Identifiable {
        let id: String
        let name: String
        let unreadCount: Int
        let photo: UIImage?

        var avatar: SpiralTabAvatar {
            SpiralTabAvatar(name: name, contentID: id, photo: photo)
        }
    }

    @State private var selection = Tag.chats
    @State private var mechanism = Mechanism.longPress
    @State private var currentID = Self.accounts[0].id
    @State private var isAccountsShown = false
    @State private var log: [String] = ["Long-press the Settings tab."]

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        TabView(selection: $selection) {
            ForEach(Self.tabs, id: \.tag) { details in
                Tab(value: details.tag) {
                    tabContent(details.tag)
                        .background {
                            CallMotionLabTabBarLongPress(isEnabled: mechanism == .longPress,
                                                         onLog: { append($0) },
                                                         onLongPressOnLastTab: openAccounts)
                        }
                } label: {
                    Label {
                        Text(details.title)
                    } icon: {
                        icon(details)
                    }
                }
                .contextMenu {
                    if mechanism == .contextMenu, details.tag == .settings {
                        accountMenuItems
                    }
                }
            }
        }
        .sheet(isPresented: $isAccountsShown) {
            accountsSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Tabs

    @ViewBuilder
    private func tabContent(_ tag: Tag) -> some View {
        ElementNavigationStack {
            Group {
                switch tag {
                case .settings:
                    settingsList
                default:
                    probeLog
                }
            }
            .navigationTitle(Self.tabs.first { $0.tag == tag }?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top) { controls }
        }
    }

    /// The way in, clear of the lab's Controls button in the top trailing corner.
    private var controls: some View {
        HStack {
            Picker("Way in", selection: $mechanism) {
                ForEach(Mechanism.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)

            Spacer(minLength: 0)
        }
        .padding(.leading, CompoundDesignTokens.space4X)
        .padding(.trailing, 56)
        .padding(.vertical, CompoundDesignTokens.space2X)
    }

    private var probeLog: some View {
        List {
            Section("Shown: \(current.name)") {
                ForEach(Array(log.enumerated().reversed()), id: \.offset) { _, line in
                    Text(line)
                        .font(.compound.bodySM)
                        .foregroundStyle(.compound.textSecondary)
                }
            }
        }
    }

    private var settingsList: some View {
        List {
            Section(UntranslatedL10n.screenAccountSwitcherTitle) {
                accountRows
            }
        }
    }

    // MARK: - Accounts

    private var accountsSheet: some View {
        ElementNavigationStack {
            List {
                accountRows
            }
            .navigationTitle(UntranslatedL10n.screenAccountSwitcherTitle)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private var accountRows: some View {
        ForEach(Self.accounts) { account in
            Button { switchTo(account) } label: {
                HStack(spacing: CompoundDesignTokens.space3X) {
                    avatar(account, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name)
                            .font(.compound.bodyLG)
                            .foregroundStyle(.compound.textPrimary)
                        Text(account.id)
                            .font(.compound.bodySM)
                            .foregroundStyle(.compound.textSecondary)
                    }
                    Spacer(minLength: 0)
                    if account.unreadCount > 0 {
                        Text("\(account.unreadCount)")
                            .font(.compound.bodyXSSemibold)
                            .foregroundStyle(.compound.textOnSolidPrimary)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(.compound.iconAccentPrimary, in: Capsule())
                    }
                    if account.id == currentID {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.compound.iconAccentTertiary)
                    }
                }
            }
        }
        Button {
            append("Add account tapped.")
            isAccountsShown = false
        } label: {
            Label(L10n.commonAddAnotherAccount, systemImage: "plus")
        }
    }

    @ViewBuilder
    private var accountMenuItems: some View {
        ForEach(Self.accounts) { account in
            Button { switchTo(account) } label: {
                if account.id == currentID {
                    Label(account.name, systemImage: "checkmark")
                } else {
                    Text(account.name)
                }
            }
        }
        Divider()
        Button(L10n.commonAddAnotherAccount, systemImage: "plus") { append("Add account tapped.") }
    }

    private func avatar(_ account: Account, size: CGFloat) -> some View {
        Group {
            if let photo = account.photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
            } else {
                PlaceholderAvatarImage(name: account.name, contentID: account.id)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
    }

    private var current: Account {
        Self.accounts.first { $0.id == currentID } ?? Self.accounts[0]
    }

    private func openAccounts() {
        append("Long press on the last tab: the accounts sheet.")
        isAccountsShown = true
    }

    private func switchTo(_ account: Account) {
        append(account.id == currentID ? "Picked the shown account." : "Switched to \(account.name).")
        currentID = account.id
        isAccountsShown = false
    }

    private func append(_ line: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        log.append("\(time) · \(line)")
    }

    // MARK: - The bar

    @ViewBuilder
    private func icon(_ details: NavigationTabCoordinator<Tag>.TabDetails) -> some View {
        let appearance = SpiralTabAvatar.Appearance(isSelected: details.tag == selection,
                                                    colorScheme: colorScheme,
                                                    colorSchemeContrast: colorSchemeContrast,
                                                    legibilityWeight: legibilityWeight,
                                                    displayScale: displayScale)
        if details.tag == .settings, let image = current.avatar.image(for: appearance) {
            Image(uiImage: image)
                .renderingMode(.original)
        } else {
            details.iconView(for: appearance)
        }
    }

    private static let tabs: [NavigationTabCoordinator<Tag>.TabDetails] = [
        .init(tag: .chats, title: L10n.screenHomeTabChats, symbol: SpiralTabSymbol.chats),
        .init(tag: .feed, title: UntranslatedL10n.screenHomeTabFeed, symbol: SpiralTabSymbol.feed),
        .init(tag: .agents, title: UntranslatedL10n.screenHomeTabAgents, symbol: SpiralTabSymbol.agents),
        .init(tag: .settings, title: L10n.commonSettings, icon: \.userProfile, selectedIcon: \.userProfileSolid)
    ]

    /// The development assets' person, as the mock media provider serves it, and two more accounts without a photo.
    private static let accounts: [Account] = [
        Account(id: "@dan:matrix.org", name: "Dan", unreadCount: 0,
                photo: Bundle.main.url(forResource: "preview_avatar_user", withExtension: "jpg")
                    .flatMap { try? Data(contentsOf: $0) }
                    .flatMap(UIImage.init(data:))),
        Account(id: "@dan.studio:matrix.org", name: "Dan — Studio", unreadCount: 3, photo: nil),
        Account(id: "@bob:matrix.org", name: "Bob", unreadCount: 0, photo: nil)
    ]
}

/// Puts one long press on the tab bar of the `UITabBarController` this view sits in. The press is recognised alongside
/// the bar's own gestures, so a tap still selects a tab and the system's long press still lifts its bubble; it calls
/// back only when it begins on the last tab (Settings) and the finger hasn't moved.
private struct CallMotionLabTabBarLongPress: UIViewRepresentable {
    let isEnabled: Bool
    let onLog: (String) -> Void
    let onLongPressOnLastTab: () -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.recognizer?.isEnabled = isEnabled
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class ProbeView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            coordinator?.install(from: self)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: CallMotionLabTabBarLongPress
        weak var recognizer: UILongPressGestureRecognizer?

        private static let recognizerName = "spiral.lab.accounts-long-press"

        init(parent: CallMotionLabTabBarLongPress) {
            self.parent = parent
        }

        func install(from view: UIView) {
            guard let tabBar = Self.tabBar(from: view) else {
                parent.onLog("No UITabBar found from the tab's view.")
                return
            }
            if let existing = tabBar.gestureRecognizers?.first(where: { $0.name == Self.recognizerName }) as? UILongPressGestureRecognizer {
                // Another tab's probe installed it: take it over, so the callbacks are this stage's.
                existing.removeTarget(nil, action: nil)
                existing.addTarget(self, action: #selector(handle(_:)))
                existing.delegate = self
                recognizer = existing
                existing.isEnabled = parent.isEnabled
                return
            }
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
            press.name = Self.recognizerName
            press.minimumPressDuration = 0.45
            press.allowableMovement = 10
            press.cancelsTouchesInView = false
            press.delegate = self
            press.isEnabled = parent.isEnabled
            tabBar.addGestureRecognizer(press)
            recognizer = press
            let buttons = Self.tabButtons(in: tabBar)
            parent.onLog("Installed on \(type(of: tabBar)); \(buttons.count) tab buttons (\(Set(buttons.map { String(describing: type(of: $0)) }).sorted().joined(separator: ", "))).")
        }

        @objc private func handle(_ press: UILongPressGestureRecognizer) {
            guard press.state == .began, let tabBar = press.view as? UITabBar else { return }
            let point = press.location(in: tabBar)
            let buttons = Self.tabButtons(in: tabBar)
            let isOnLastTab: Bool
            let how: String
            if let last = buttons.last, buttons.count >= 4 {
                isOnLastTab = last.convert(last.bounds, to: tabBar).insetBy(dx: -8, dy: -8).contains(point)
                how = "by the last tab button's frame"
            } else {
                isOnLastTab = point.x >= tabBar.bounds.width * 0.75
                how = "by the bar's last quarter (\(buttons.count) buttons found)"
            }
            guard isOnLastTab else {
                parent.onLog("Long press at x \(Int(point.x)) not on Settings (\(how)).")
                return
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            parent.onLog("Hit Settings \(how).")
            parent.onLongPressOnLastTab()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        /// The tab controller from the responder chain; failing that, the first tab bar in the window.
        private static func tabBar(from view: UIView) -> UITabBar? {
            var responder: UIResponder? = view
            while let current = responder {
                if let controller = current as? UITabBarController {
                    return controller.tabBar
                }
                responder = current.next
            }
            return view.window.flatMap { firstTabBar(in: $0) }
        }

        private static func firstTabBar(in view: UIView) -> UITabBar? {
            if let tabBar = view as? UITabBar { return tabBar }
            for subview in view.subviews {
                if let found = firstTabBar(in: subview) { return found }
            }
            return nil
        }

        /// The bar's tab buttons, one per tab, left to right. The bar's view classes are private, so they are found by
        /// name: a control whose class names a tab button. The same frame drawn twice (the glass's layers) counts once.
        static func tabButtons(in tabBar: UITabBar) -> [UIView] {
            var found: [UIView] = []
            var seenFrames: [CGRect] = []
            func walk(_ view: UIView) {
                let name = String(describing: type(of: view))
                // `_UITabButton` on iOS 26+, `UITabBarButton` before; not `UITabBarButtonLabel`, the title inside one.
                if name.hasSuffix("TabButton") || name.hasSuffix("TabBarButton") {
                    let frame = view.convert(view.bounds, to: tabBar).integral
                    if view.bounds.width > 20, !view.isHidden, !seenFrames.contains(frame) {
                        seenFrames.append(frame)
                        found.append(view)
                    }
                }
                view.subviews.forEach(walk)
            }
            walk(tabBar)
            return found.sorted { $0.convert($0.bounds, to: tabBar).minX < $1.convert($1.bounds, to: tabBar).minX }
        }
    }
}

#endif
