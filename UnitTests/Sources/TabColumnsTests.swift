//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the one rule of our tabs with two columns. The tabs' own pages are in FeedTabFlowCoordinatorStateTests
// (Feed) and UserSessionFlowCoordinatorTests (Calls).
//

import Observation
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct TabColumnsTests {
    private let split = NavigationSplitCoordinator(placeholderCoordinator: Page())
    private let columns: TabColumns
    private let list = Page()
    
    init() {
        columns = TabColumns(navigationSplitCoordinator: split)
        columns.setList(list)
    }
    
    private var pages: [ObjectIdentifier] {
        split.compactLayoutStackCoordinators.map { ObjectIdentifier($0) }
    }
    
    @Test("A page opened from the list goes to the right column, and the left keeps the list alone")
    func opensOnTheRight() {
        let page = Page()
        #expect(columns.topPage == nil)
        
        columns.open(page, from: list)
        
        #expect(columns.pageStack.rootCoordinator === page)
        #expect(split.detailCoordinator === columns.pageStack)
        #expect(columns.listStack.stackCoordinators.isEmpty)
        #expect(split.sidebarCoordinator === columns.listStack)
        #expect(columns.topPage === page)
    }
    
    @Test("From the list a page takes the place of everything on the right; from a page, or by itself, it goes over it")
    func replacesOrPushes() {
        let (first, second, third, fourth) = (Page(), Page(), Page(), Page())
        columns.open(first, from: list)
        columns.open(second, from: first)
        columns.open(third, from: nil)
        #expect(pages == [first, second, third].map { ObjectIdentifier($0) })
        #expect(columns.topPage === third)
        
        columns.open(fourth, from: list)
        
        #expect(pages == [ObjectIdentifier(fourth)])
        #expect([first, second, third].map(\.didStop) == [true, true, true])
        #expect(!fourth.didStop)
    }
    
    @Test("A page in front is asked for once more in vain; from the list, only while nothing is under it")
    func isInFront() {
        let (first, second) = (Page(), Page())
        columns.open(first, from: list)
        #expect(columns.isInFront(from: list) { $0 === first })
        #expect(columns.isInFront(from: nil) { $0 === first })
        #expect(!columns.isInFront(from: list) { $0 === second })
        
        columns.open(second, from: first)
        #expect(columns.isInFront(from: first) { $0 === second })
        #expect(!columns.isInFront(from: list) { $0 === second })
    }
    
    @Test("With nothing open, a page the app or a closed screen opens takes the right column")
    func opensWithNothingOpen() {
        let page = Page()
        columns.open(page, from: nil)
        #expect(columns.pageStack.rootCoordinator === page)
        columns.closeAll(animated: false)
        
        let next = Page()
        columns.open(next, from: page)
        #expect(pages == [ObjectIdentifier(next)])
    }
    
    @Test("Closing goes back to what a page was opened from, and to the list alone from the first one")
    func closes() {
        let (first, second, third) = (Page(), Page(), Page())
        columns.open(first, from: list)
        columns.open(second, from: first)
        columns.open(third, from: second)
        
        columns.close(second)
        #expect(pages == [ObjectIdentifier(first)])
        #expect(third.didStop)
        
        columns.close(first)
        #expect(split.detailCoordinator == nil)
        #expect(columns.topPage == nil)
        #expect(first.didStop)
    }
    
    @Test("A page that another has replaced closes nothing")
    func closesOnlyItself() {
        let (replaced, shown) = (Page(), Page())
        columns.open(replaced, from: list)
        columns.open(shown, from: list)
        
        columns.close(replaced)
        columns.close(nil)
        
        #expect(pages == [ObjectIdentifier(shown)])
    }
    
    @Test("In one column the pages are over the list in the order they were opened, and Back takes them off one by one")
    func oneColumn() {
        let (first, second) = (Page(), Page())
        columns.open(first, from: list)
        columns.open(second, from: first)
        #expect(split.compactLayoutRootCoordinator === list)
        #expect(pages == [first, second].map { ObjectIdentifier($0) })
        
        // What Back and the swipe from the edge do to the merged stack.
        split.compactLayoutStackModules.removeLast()
        #expect(columns.topPage === first)
        split.compactLayoutStackModules.removeLast()
        #expect(split.detailCoordinator == nil)
        #expect(columns.topPage == nil)
        
        let next = Page()
        columns.open(next, from: list)
        #expect(pages == [ObjectIdentifier(next)])
    }
    
    @Test("The list is in sight beside its pages, and not under them or with its column put away")
    func listInSight() {
        #expect(split.isCompact)
        #expect(columns.isListInSight)
        columns.open(Page(), from: list)
        #expect(!columns.isListInSight)
        
        split.isCompact = false
        #expect(columns.isListInSight)
        split.columnVisibility = .detailOnly
        #expect(!columns.isListInSight)
        split.columnVisibility = .all
        
        split.isCompact = true
        columns.closeAll(animated: false)
        #expect(columns.isListInSight)
    }
    
    @Test("The list marks what it opened itself, beside two columns alone, until the right is empty or another's")
    func theItemBesideTheList() async throws {
        var marks = [String?]()
        let list = Page()
        columns.setList(list) { marks.append($0) }
        columns.open(Page(), from: list, itemID: "a")
        #expect(columns.itemBesideList == nil, "in one column")
        
        split.isCompact = false
        try await waitFor { marks == ["a"] }
        columns.open(Page(), from: columns.topPage, itemID: "b")
        #expect(columns.itemBesideList == "a", "another page over it leaves the row marked, as Chats' is")
        columns.open(Page(), from: list, itemID: "c")
        try await waitFor { marks == ["a", "c"] }
        columns.closeAll(animated: false)
        try await waitFor { marks == ["a", "c", nil] }
        
        columns.open(Page(), from: nil, itemID: "d")
        #expect(columns.itemBesideList == nil, "a link's")
        columns.open(Page(), from: list)
        #expect(columns.itemBesideList == nil, "Activity is no row")
        columns.open(Page(), from: columns.topPage, itemID: "e")
        #expect(columns.itemBesideList == nil, "opened from Activity")
        columns.open(Page(), from: list, itemID: "f")
        split.isCompact = true
        #expect(columns.itemBesideList == nil)
        split.isCompact = false
        #expect(columns.itemBesideList == "f")
        split.setDetailCoordinator(nil)
        #expect(columns.itemBesideList == nil)
    }
    
    @Test("What a page replaces has stopped before the page is made, whatever was over it")
    func stopsBeforeTheNextIsMade() {
        let (first, over) = (Page(), Page())
        columns.open(first, from: list)
        columns.open(over, from: first)
        var stopped = [Bool]()
        func makePage() -> Page {
            stopped = [first.didStop, over.didStop]
            return Page()
        }
        
        let page = columns.open(makePage(), from: list)
        
        #expect(stopped == [true, true])
        #expect(pages == [ObjectIdentifier(page)])
    }
    
    @Test("The end of the session stops the list and every page once")
    func stopsOnce() {
        let (first, second) = (Page(), Page())
        columns.open(first, from: list)
        columns.open(second, from: first)
        
        split.stop()
        
        #expect([list, first, second].map(\.stopCount) == [1, 1, 1])
    }
    
    @Test("Every tab hears the layout, the ones off screen too, and after one column every list is back")
    func theLayoutReachesEveryTab() async throws {
        let others = NavigationSplitCoordinator(placeholderCoordinator: Page())
        others.setSidebarCoordinator(Page())
        let splits = [split, others]
        let tabs = NavigationTabCoordinator<Int>()
        tabs.setTabs(splits.enumerated().map { index, split in
            .init(coordinator: split, details: .init(tag: index, title: "", icon: \.chat, selectedIcon: \.chatSolid))
        })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1200, height: 800) // Two columns in a phone's width lay themselves out without end.
        let controller = UIHostingController(rootView: tabs.toPresentable())
        controller.traitOverrides.horizontalSizeClass = .regular
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        
        try await waitFor { splits.map(\.isCompact) == [false, false] }
        splits.forEach { $0.columnVisibility = .detailOnly }
        tabs.selectedTab = 1
        try await Task.sleep(for: .milliseconds(100))
        #expect(splits.map(\.columnVisibility) == [.detailOnly, .detailOnly], "a list put away stays away in two columns")
        
        controller.traitOverrides.horizontalSizeClass = .compact
        try await waitFor { splits.map(\.isCompact) == [true, true] }
        controller.traitOverrides.horizontalSizeClass = .regular
        try await waitFor { splits.map(\.isCompact) == [false, false] }
        #expect(splits.map(\.columnVisibility) == [.all, .all])
    }
    
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(condition())
    }
}

private final class Page: CoordinatorProtocol {
    private(set) var stopCount = 0
    var didStop: Bool {
        stopCount > 0
    }
    
    func stop() {
        stopCount += 1
    }
    
    func toPresentable() -> AnyView {
        AnyView(Color.clear)
    }
}
