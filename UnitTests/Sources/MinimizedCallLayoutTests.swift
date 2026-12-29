//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import SwiftUI
import Testing
import UIKit

/// AGENT-PLATFORM (1.0.5): a call's bar comes and goes above the tabs, and the screen under it starts right under its title in
/// every frame. The status bar's height stayed empty there from the moment the call went to its bar until the next change of tab.
@MainActor
@Suite(.serialized)
struct MinimizedCallLayoutTests {
    enum TestTab { case chats, calls }
    
    /// Both tabs are visited first: a tab that was on the screen is kept, and misses what changes while another is shown.
    enum Step: CaseIterable {
        case chats, calls
        case toItsBar, chatsWithTheBar, callsWithTheBar, back, toItsBarAgain
        case chatsBeforeTheEnd, endedOnChats, callsAfterTheEnd
        case anotherAtOnceOnItsBar, endedOnItsBar
        
        var showsAnotherTab: Bool {
            [.chats, .calls, .chatsWithTheBar, .callsWithTheBar, .chatsBeforeTheEnd, .callsAfterTheEnd].contains(self)
        }
    }
    
    /// What SwiftUI lays out by itself once more, such as a list of bare texts, never had the gap.
    enum Content: CaseIterable {
        case scrollView, list
    }
    
    enum Push: CaseIterable {
        /// A message's notification tapped during a call: the chat, then the call to its bar.
        case chatThenBar
        /// An assistant's profile opened from the call: the call to its bar, then the profile.
        case barThenProfile
        /// The notification again, with another tab under the call.
        case chatFromAnotherTab
    }
    
    @Test("No frame has a gap between the title and the screen", arguments: Content.allCases, [UserInterfaceSizeClass.compact, .regular])
    func noGap(content: Content, width: UserInterfaceSizeClass) async throws {
        let world = try World(content: content, width: width)
        defer { world.close() }
        
        for step in Step.allCases {
            let frames = try await world.frames {
                switch step {
                case .chats, .chatsWithTheBar, .chatsBeforeTheEnd: world.tabs.selectedTab = .chats
                case .calls, .callsWithTheBar, .callsAfterTheEnd: world.tabs.selectedTab = .calls
                case .toItsBar:
                    world.tabs.setOverlayCoordinator(CallCoordinator())
                    world.tabs.setOverlayPresentationMode(.minimized)
                case .back: world.tabs.setOverlayPresentationMode(.fullScreen)
                case .toItsBarAgain: world.tabs.setOverlayPresentationMode(.minimized)
                case .endedOnChats, .endedOnItsBar: world.tabs.setOverlayCoordinator(nil)
                case .anotherAtOnceOnItsBar: world.tabs.setOverlayCoordinator(CallCoordinator(), presentationMode: .minimized)
                }
            }
            // On a busy Mac a tab that comes back is read once where it was left, and iOS puts it right for the next frame.
            var read = frames.filter { !$0.gaps.isEmpty }[...]
            if step.showsAnotherTab { read = read.dropFirst() }
            #expect(read.allSatisfy { $0.gaps.allSatisfy { $0 == 0 } }, "\(step): \(frames.map(\.gaps))")
        }
    }
    
    @Test("A screen pushed in the same turn comes with its animation, and neither it nor the one under it has a gap", arguments: Push.allCases)
    func push(push: Push) async throws {
        let world = try World(content: .scrollView, width: .compact)
        defer { world.close() }
        try await world.frames { world.tabs.selectedTab = .calls }
        try await world.frames { world.tabs.selectedTab = push == .chatFromAnotherTab ? .calls : .chats }
        world.tabs.setOverlayCoordinator(CallCoordinator())
        
        let pushed = ScreenCoordinator(content: .scrollView)
        let frames = try await world.frames(of: [pushed]) {
            switch push {
            case .chatThenBar, .chatFromAnotherTab:
                world.tabs.selectedTab = .chats
                let stack = NavigationStackCoordinator(navigationSplitCoordinator: world.chats.split)
                stack.setRootCoordinator(pushed)
                world.chats.split.setDetailCoordinator(stack)
                world.tabs.setOverlayPresentationMode(.minimized)
            case .barThenProfile:
                world.tabs.setOverlayPresentationMode(.minimized)
                world.chats.stack.push(pushed)
            }
        }
        // A frame drawn before the screen is in the window reads nothing.
        #expect(frames.allSatisfy { $0.gaps.allSatisfy { $0 == 0 } }, "\(frames.map(\.gaps))")
        // A tab that wasn't on the screen comes with the chat already open.
        let placesOnTheWay = Set(frames.flatMap(\.drawnAt).filter { $0 > 0 })
        #expect(push == .chatFromAnotherTab ? placesOnTheWay.isEmpty : !placesOnTheWay.isEmpty, "\(placesOnTheWay)")
        
        let framesBack = try await world.frames {
            world.chats.split.setDetailCoordinator(nil)
            world.chats.stack.popToRoot()
        }
        #expect(framesBack.allSatisfy { $0.gaps.allSatisfy { $0 == 0 } }, "\(framesBack.map(\.gaps))")
    }
    
    @Test("A screen scrolled away from its top keeps its place", arguments: Content.allCases)
    func place(content: Content) async throws {
        let world = try World(content: content, width: .compact)
        defer { world.close() }
        try await world.frames { world.tabs.selectedTab = .calls }
        let scrollView = try #require(world.calls.sidebar.scrollView)
        scrollView.contentOffset.y = 300 - scrollView.adjustedContentInset.top
        
        for step in [Step.toItsBar, .back, .toItsBarAgain, .endedOnItsBar] {
            try await world.frames {
                switch step {
                case .toItsBar: world.tabs.setOverlayCoordinator(CallCoordinator(), presentationMode: .minimized)
                case .back: world.tabs.setOverlayPresentationMode(.fullScreen)
                case .toItsBarAgain: world.tabs.setOverlayPresentationMode(.minimized)
                default: world.tabs.setOverlayCoordinator(nil)
                }
            }
            #expect(scrollView.contentOffset.y + scrollView.adjustedContentInset.top == 300, "\(step)")
        }
    }
}

/// Two tabs in a window of their own, as the app has them: each a split with a stack in it, and a screen in the detail column.
@MainActor
private final class World {
    struct Tab {
        let split: NavigationSplitCoordinator
        let stack: NavigationStackCoordinator
        let sidebar: ScreenCoordinator
        let detail: ScreenCoordinator
        
        init(content: MinimizedCallLayoutTests.Content) {
            sidebar = ScreenCoordinator(content: content)
            detail = ScreenCoordinator(content: content)
            split = NavigationSplitCoordinator(placeholderCoordinator: detail)
            stack = NavigationStackCoordinator(navigationSplitCoordinator: split)
            split.setSidebarCoordinator(stack)
            stack.setRootCoordinator(sidebar)
        }
    }
    
    let tabs = NavigationTabCoordinator<MinimizedCallLayoutTests.TestTab>()
    let chats: Tab
    let calls: Tab
    
    private let window: UIWindow
    private let previousKeyWindow: UIWindow?
    private let isCompact: Bool
    /// Where the screens begin without a call's bar.
    private var top: CGFloat?
    
    init(content: MinimizedCallLayoutTests.Content, width: UserInterfaceSizeClass) throws {
        chats = Tab(content: content)
        calls = Tab(content: content)
        isCompact = width == .compact
        tabs.setTabs([.init(coordinator: chats.split, details: .init(tag: .chats, title: "Chats", icon: \.chat, selectedIcon: \.chatSolid)),
                      .init(coordinator: calls.split, details: .init(tag: .calls, title: "Calls", icon: \.voiceCall, selectedIcon: \.voiceCallSolid))])
        
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previousKeyWindow = scene.keyWindow
        window = UIWindow(windowScene: scene)
        if !isCompact { window.frame.size = CGSize(width: 1180, height: 820) } // Both columns, as on an iPad.
        window.traitOverrides.horizontalSizeClass = isCompact ? .compact : .regular
        window.rootViewController = UIHostingController(rootView: tabs.toPresentable())
        window.makeKeyAndVisible()
    }
    
    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previousKeyWindow?.makeKey()
    }
    
    /// Every frame drawn from the change until the shown tab's screens stand still where they belong.
    @discardableResult
    func frames(of screens: [ScreenCoordinator]? = nil, _ change: () -> Void) async throws -> [Frame] {
        change()
        let isOnItsBar = tabs.overlayCoordinator != nil && tabs.overlayPresentationMode == .minimized
        let tab = tabs.selectedTab == .chats ? chats : calls
        let screens = screens ?? (isCompact ? [tab.sidebar] : [tab.sidebar, tab.detail])
        let recorder = FrameRecorder { [window] in Frame(screens, in: window) }
        defer { recorder.stop() }
        
        for _ in 0..<500 {
            if let still = recorder.still?.tops, still.count == screens.count, let highest = still.max(), (highest > top ?? highest) == isOnItsBar {
                top = top ?? highest
                return recorder.frames
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The screens never came to stand where they belong: \(recorder.frames.suffix(3))")
        return recorder.frames
    }
}

/// The screens in the window as one frame has them.
@MainActor
private struct Frame: Equatable {
    /// From the bottom of the bar with a screen's title to its header.
    var gaps = [CGFloat]()
    var tops = [CGFloat]()
    /// Where the headers are drawn from the left, on their way in too.
    var drawnAt = [CGFloat]()
    var isOnTheWay = false
    
    init(_ screens: [ScreenCoordinator], in window: UIWindow) {
        for screen in screens {
            guard let header = screen.header, header.window === window, let navigationController = screen.navigationController else { continue }
            let bar = navigationController.navigationBar
            let top = header.convert(header.bounds, to: window).minY
            gaps.append((top - bar.convert(bar.bounds, to: window).maxY).rounded())
            tops.append(top.rounded())
            let layer = header.layer.presentation() ?? header.layer
            isOnTheWay = isOnTheWay || navigationController.transitionCoordinator != nil
            drawnAt.append(layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer).minX.rounded())
        }
    }
}

/// A display link runs before the next frame is laid out: it finds each one as it was drawn.
@MainActor
private final class FrameRecorder {
    private(set) var frames = [Frame]()
    private let read: () -> Frame
    private var link: CADisplayLink?
    
    init(_ read: @escaping () -> Frame) {
        self.read = read
        link = CADisplayLink(target: self, selector: #selector(frame))
        link?.add(to: .main, forMode: .common)
    }
    
    /// The last frame, once the ones before it were the same.
    var still: Frame? {
        let last = frames.suffix(5)
        return last.count == 5 && last.allSatisfy { $0 == last.first && !$0.isOnTheWay } ? last.last : nil
    }
    
    func stop() {
        link?.invalidate()
    }
    
    @objc private func frame() {
        frames.append(read())
    }
}

/// A header under the title and rows under that, as in the Calls and the Agents tab.
@MainActor
private final class ScreenCoordinator: CoordinatorProtocol {
    fileprivate(set) weak var header: UIView?
    private let content: MinimizedCallLayoutTests.Content
    
    init(content: MinimizedCallLayoutTests.Content) {
        self.content = content
    }
    
    var navigationController: UINavigationController? {
        sequence(first: header as UIResponder?) { $0?.next }.lazy.compactMap { $0 as? UINavigationController }.first
    }
    
    var scrollView: UIScrollView? {
        func scrollViews(in view: UIView) -> [UIScrollView] {
            [view as? UIScrollView].compactMap(\.self) + view.subviews.flatMap(scrollViews)
        }
        return navigationController.flatMap { scrollViews(in: $0.view).first { $0.contentSize.height > $0.bounds.height } }
    }
    
    func toPresentable() -> AnyView {
        AnyView(Group {
            switch content {
            case .scrollView: ScrollView { VStack(spacing: 8) { rows } }
            case .list: List { rows }.listStyle(.plain)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Header { self.header = $0 }.frame(height: 48)
        }
        .navigationTitle(Text(verbatim: "Calls"))
        .toolbarTitleDisplayMode(.inline))
    }
    
    private var rows: some View {
        ForEach(0..<60, id: \.self) { row in
            Text(verbatim: "\(row)")
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { _ in }
        }
    }
    
    private struct Header: UIViewRepresentable {
        let onMake: (UIView) -> Void
        
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.backgroundColor = .red
            onMake(view)
            return view
        }
        
        func updateUIView(_ uiView: UIView, context: Context) { }
    }
}

/// A call's screen and its bar, as `NativeCallScreen` lays them out.
private final class CallCoordinator: SelfMinimizingOverlayCoordinator {
    private struct CallView: View {
        @Environment(\.isOverlayMinimized) private var isMinimized
        
        var body: some View {
            if isMinimized {
                Color.green
                    .frame(height: 44)
                    .background(Color.green.ignoresSafeArea(edges: .top))
            } else {
                Color.black.ignoresSafeArea()
            }
        }
    }
    
    func toPresentable() -> AnyView {
        AnyView(CallView())
    }
}
