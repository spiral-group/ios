//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the Calls tab's search field, the system's own, always in the navigation bar: a bar at the foot
// would stand on the app's tab bar.
//

import SwiftUI

extension View {
    /// The system's search in the navigation bar: from iOS 26 a button at its end that opens into the field, on iOS 18 the
    /// field in its drawer, as Chats has it. In the sidebar (an iPad, a large iPhone on its side) it is the field on every
    /// system, as in Chats beside it: the bar's end has the system's sidebar button there, and with a second one the switch in
    /// its middle lay under both ends.
    ///
    /// - Parameters:
    ///   - query: What is typed.
    ///   - isPresented: Whether the field is open. The system's to change; a preview may begin with it open.
    ///   - isFocused: Whether the person types in it, for the field that goes on when the bar is made anew (iOS 26).
    ///   - isAvailable: Whether there is anything to open now.
    func callsSearchable(query: Binding<String>, isPresented: Binding<Bool>, isFocused: Binding<Bool>, isAvailable: Bool) -> some View {
        modifier(CallsSearchable(query: query, isPresented: isPresented, isFocused: isFocused, isAvailable: isAvailable))
    }
}

private struct CallsSearchable: ViewModifier {
    @Binding var query: String
    @Binding var isPresented: Bool
    @Binding var isFocused: Bool
    let isAvailable: Bool
    
    @Environment(\.isInSidebar) private var isInSidebar
    
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            // Not `searchable` with `searchToolbarBehavior(.minimize)`: on iOS 27.2 SwiftUI opens that field again as soon as
            // it has closed.
            content.background {
                CallsSearchController(query: $query, isPresented: $isPresented, isFocused: $isFocused, isAvailable: isAvailable, hasOwnLine: isInSidebar)
                    .accessibilityHidden(true)
            }
        } else {
            content
                .isSearching($isPresented)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L10n.actionSearch)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }
}

@available(iOS 26, *)
private struct CallsSearchController: UIViewControllerRepresentable {
    @Binding var query: String
    @Binding var isPresented: Bool
    @Binding var isFocused: Bool
    let isAvailable: Bool
    /// Whether it is a field on a line under the bar, not a button in it.
    let hasOwnLine: Bool
    
    func makeCoordinator() -> Coordinator {
        Coordinator(query: $query, isPresented: $isPresented, isFocused: $isFocused)
    }
    
    func makeUIViewController(context: Context) -> Host {
        let host = Host(searchController: context.coordinator.searchController, hasOwnLine: hasOwnLine, startsActive: isPresented, startsFocused: isFocused)
        context.coordinator.host = host
        return host
    }
    
    func updateUIViewController(_ host: Host, context: Context) {
        host.isAvailable = isAvailable
        let searchBar = context.coordinator.searchController.searchBar
        if searchBar.text != query { searchBar.text = query }
    }
    
    final class Coordinator: NSObject, UISearchBarDelegate, UISearchControllerDelegate {
        let searchController = UISearchController()
        weak var host: Host?
        
        @Binding private var query: String
        @Binding private var isPresented: Bool
        @Binding private var isFocused: Bool
        
        init(query: Binding<String>, isPresented: Binding<Bool>, isFocused: Binding<Bool>) {
            _query = query
            _isPresented = isPresented
            _isFocused = isFocused
            super.init()
            
            searchController.delegate = self
            searchController.obscuresBackgroundDuringPresentation = false
            searchController.hidesNavigationBarDuringPresentation = false
            searchController.searchBar.delegate = self
            searchController.searchBar.placeholder = L10n.actionSearch
            searchController.searchBar.autocapitalizationType = .none
            searchController.searchBar.autocorrectionType = .no
        }
        
        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            query = searchText
        }
        
        func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
            isFocused = true
        }
        
        /// Of a screen that goes it is said a moment before the screen knows it: its field was left by nobody.
        func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
            Task {
                guard host?.isOnScreen == true, searchBar.window != nil, !searchBar.searchTextField.isFirstResponder else { return }
                isFocused = false
            }
        }
        
        func willPresentSearchController(_ searchController: UISearchController) {
            isPresented = true
        }
        
        /// At the start of the closing, so that the half is back while the bar still turns into its button. Taken away with its
        /// bar, as the window becomes too narrow for the sidebar, it was closed by nobody: the field of the next bar goes on.
        func willDismissSearchController(_ searchController: UISearchController) {
            guard searchController.searchBar.window != nil else { return }
            query = ""
            isPresented = false
        }
    }
    
    /// Puts the search into the bar of the screen it is in.
    final class Host: UIViewController {
        private let searchController: UISearchController
        private let hasOwnLine: Bool
        private var startsActive: Bool
        private let startsFocused: Bool
        /// Until the screen begins to go; its bar is in the window for a moment more.
        private(set) var isOnScreen = false
        
        var isAvailable = true {
            didSet { if isAvailable != oldValue { updateBar() } }
        }
        
        init(searchController: UISearchController, hasOwnLine: Bool, startsActive: Bool, startsFocused: Bool) {
            self.searchController = searchController
            self.hasOwnLine = hasOwnLine
            self.startsActive = startsActive
            self.startsFocused = startsFocused
            super.init(nibName: nil, bundle: nil)
            view.isHidden = true
        }
        
        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            updateBar()
        }
        
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isOnScreen = true
        }
        
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isOnScreen = false
        }
        
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard startsActive else { return }
            startsActive = false
            searchController.isActive = true
            if startsFocused { searchController.searchBar.becomeFirstResponder() }
        }
        
        private func updateBar() {
            guard let parent else { return }
            // Somebody's profile is pushed over the search, not under it.
            parent.definesPresentationContext = true
            let item = parent.navigationItem
            // A field that went would take its line with it, and the calls would jump up as they begin to be chosen.
            item.searchController = isAvailable || hasOwnLine ? searchController : nil
            searchController.searchBar.isEnabled = isAvailable
            item.preferredSearchBarPlacement = hasOwnLine ? .stacked : .integratedButton
            item.hidesSearchBarWhenScrolling = !hasOwnLine
            item.searchBarPlacementAllowsToolbarIntegration = false
        }
    }
}
