//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): where the Calls tab's search and switch stand in the bar.
//

@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct CallsSearchableTests {
    /// In the iPad's sidebar the bar's end has the system's button: a second one there lay over the bar's switch.
    @Test(arguments: [true, false])
    @available(iOS 26, *)
    func theSearchIsNoButtonInTheSidebar(isInSidebar: Bool) async throws {
        let item = try await navigationItem(isInSidebar: isInSidebar, isAvailable: true)
        #expect(item.searchController?.searchBar.isEnabled == true)
        #expect(item.preferredSearchBarPlacement == (isInSidebar ? .stacked : .integratedButton))
        #expect(item.hidesSearchBarWhenScrolling == !isInSidebar)
    }
    
    /// While calls are chosen there is nothing to search: the button goes, the field stays in its place and takes no touch.
    @Test(arguments: [true, false])
    @available(iOS 26, *)
    func nothingMovesInTheSidebarWhileCallsAreChosen(isInSidebar: Bool) async throws {
        let item = try await navigationItem(isInSidebar: isInSidebar, isAvailable: false)
        #expect(item.searchController?.searchBar.isEnabled == (isInSidebar ? false : nil))
    }
    
    /// The screen is made anew as an iPad's window becomes too narrow for the sidebar, or a large iPhone turns: once the results
    /// stayed there without the field they answer.
    @Test("A search goes on in the next bar with its letters, and only the person closes it")
    @available(iOS 26, *)
    func theSearchGoesOnInTheNextBar() async throws {
        let search = Search()
        let sidebar = screen(search, isInSidebar: true)
        let window = try window(showing: sidebar)
        defer { window.isHidden = true }
        try await waitFor { sidebar.navigationItem.searchController?.isActive == true && search.isFocused }
        
        let stack = screen(search, isInSidebar: false)
        let navigationController = try #require(window.rootViewController as? UINavigationController)
        navigationController.setViewControllers([stack], animated: false)
        try await waitFor { stack.navigationItem.searchController?.isActive == true }
        #expect(sidebar.navigationItem.searchController?.isActive != true)
        #expect(search.isPresented)
        #expect(stack.navigationItem.searchController?.searchBar.text == "ol")
        try await waitFor { stack.navigationItem.searchController?.searchBar.searchTextField.isFirstResponder == true }
        
        stack.navigationItem.searchController?.isActive = false
        #expect(!search.isPresented)
        #expect(search.query.isEmpty)
    }
    
    /// A tab chosen again and a window made narrower with the keyboard away open the field for what it found, not for typing.
    @Test("A search nobody types in goes on without the keyboard, which a tap still brings", arguments: [true, false])
    @available(iOS 26, *)
    func theSearchGoesOnWithoutTheKeyboard(isInSidebar: Bool) async throws {
        let search = Search()
        search.isFocused = false
        let controller = screen(search, isInSidebar: isInSidebar)
        let window = try window(showing: controller)
        defer { window.isHidden = true }
        try await waitFor { controller.navigationItem.searchController?.isActive == true }
        let field = try #require(controller.navigationItem.searchController?.searchBar.searchTextField)
        var wasFocused = field.isFirstResponder
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(10))
            wasFocused = wasFocused || field.isFirstResponder
        }
        #expect(!wasFocused)
        #expect(!search.isFocused)
        #expect(search.isPresented)
        #expect(field.text == "ol")
        
        #expect(field.becomeFirstResponder())
        #expect(search.isFocused)
    }
    
    /// Between the bar's margins and a button with its gap on each side; in an iPad's small window its controls take their part.
    @Test
    func roomForTheSwitch() {
        #expect(CallsScreen.roomForSwitch(barWidth: 312, windowControlsWidth: 0) == 176)
        #expect(CallsScreen.roomForSwitch(barWidth: 375, windowControlsWidth: 0) == 239)
        #expect(CallsScreen.roomForSwitch(barWidth: 375, windowControlsWidth: 66) == 173, "as much less as the controls take")
        #expect(CallsScreen.roomForSwitch(barWidth: 0, windowControlsWidth: 0) == .infinity, "not measured yet")
    }
    
    // MARK: - Helpers
    
    private func navigationItem(isInSidebar: Bool, isAvailable: Bool) async throws -> UINavigationItem {
        let search = Search()
        search.isPresented = false
        let controller = screen(search, isInSidebar: isInSidebar, isAvailable: isAvailable)
        let window = try window(showing: controller)
        defer { window.isHidden = true }
        try await waitFor { controller.navigationItem.preferredSearchBarPlacement != .automatic }
        return controller.navigationItem
    }
    
    private func screen(_ search: Search, isInSidebar: Bool, isAvailable: Bool = true) -> UIViewController {
        @Bindable var search = search
        return UIHostingController(rootView: Color.clear
            .callsSearchable(query: $search.query, isPresented: $search.isPresented, isFocused: $search.isFocused, isAvailable: isAvailable)
            .environment(\.isInSidebar, isInSidebar))
    }
    
    private func window(showing controller: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.makeKeyAndVisible()
        return window
    }
    
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}

/// What the tab's view model keeps of it.
@Observable
private final class Search {
    var query = "ol"
    var isPresented = true
    var isFocused = true
}
