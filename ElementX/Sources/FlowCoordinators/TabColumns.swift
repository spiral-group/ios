//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, operator 2026-12-28): the one rule of our tabs with two columns. The left one holds the tab's list,
// whatever is opened from it goes to the right one, and a tab doesn't choose. In one column (an upright iPhone) the split shows
// the same pages over the list, in the same order, so there the rule changes nothing.
//

import Observation
import SwiftUI

/// A tab gives it the split it is shown in, sets its list, and opens every page through `open(_:from:animated:)`.
///
/// The tab's `TabDetails.navigationSplitCoordinator` stays unset: with it the tab bar hides in one column under anything on the
/// right, as under a chat. Our pages keep it, as they did when they were pushed over the list.
final class TabColumns {
    private let navigationSplitCoordinator: NavigationSplitCoordinator
    /// The left column: the list alone, no page is ever pushed over it.
    let listStack: NavigationStackCoordinator
    /// The right column. For what pushes further pages by itself, once a page is open there (`InvitePeopleFlow`, `PushedProfiles`).
    let pageStack: NavigationStackCoordinator
    /// The page the list opened last, and what of the list it shows.
    private weak var itemPage: (any CoordinatorProtocol)?
    private var itemID: String?
    private var markItem: ((String?) -> Void)?
    private var markedItem: String?
    
    init(navigationSplitCoordinator: NavigationSplitCoordinator) {
        self.navigationSplitCoordinator = navigationSplitCoordinator
        listStack = NavigationStackCoordinator(navigationSplitCoordinator: navigationSplitCoordinator)
        pageStack = NavigationStackCoordinator(navigationSplitCoordinator: navigationSplitCoordinator)
        navigationSplitCoordinator.setSidebarCoordinator(listStack)
    }
    
    /// The page in front on the right; `nil` while nothing is open there. A closed column's stack is stopped but keeps its
    /// modules, so whether the split shows it is asked first.
    var topPage: (any CoordinatorProtocol)? {
        guard navigationSplitCoordinator.detailCoordinator === pageStack else { return nil }
        return pageStack.stackCoordinators.last ?? pageStack.rootCoordinator
    }
    
    /// Whether a page is in front already, so that opening it again, as a second tap does, changes nothing. From the list only while
    /// it is the one page on the right: what it was opened from there goes with a tap in the list.
    func isInFront(from opener: (any CoordinatorProtocol)?, where matches: (any CoordinatorProtocol) -> Bool) -> Bool {
        guard let topPage, matches(topPage) else { return false }
        return !isList(opener) || pageStack.stackCoordinators.isEmpty
    }
    
    /// Whether the list is there to be seen: beside its pages unless the person has put the column away, under them in one
    /// column. Observable.
    var isListInSight: Bool {
        if navigationSplitCoordinator.isCompact {
            navigationSplitCoordinator.detailCoordinator == nil
        } else {
            navigationSplitCoordinator.columnVisibility != .detailOnly
        }
    }
    
    /// What of the list stands open beside it, for the list to mark, as Chats marks the open room: only what the list itself
    /// opened, whatever was opened over it since, and only while there are two columns. Observable.
    var itemBesideList: String? {
        guard !navigationSplitCoordinator.isCompact, navigationSplitCoordinator.detailCoordinator === pageStack,
              let page = pageStack.rootCoordinator, page === itemPage else { return nil }
        return itemID
    }
    
    /// - Parameter markItem: Hears of `itemBesideList` at each change.
    func setList(_ coordinator: any CoordinatorProtocol, markItem: ((String?) -> Void)? = nil) {
        listStack.setRootCoordinator(coordinator)
        self.markItem = markItem
        observeItem()
    }
    
    /// Opened from the list, a page takes the place of everything on the right. Opened from anything else, it goes over what is
    /// open there, with the way back to it.
    /// - Parameter page: Made only once what it replaces has stopped: two pages of a kind share the id of their loader, which the
    ///   one that stops takes away.
    /// - Parameter opener: The screen it was opened from, for a sheet's page the one under the sheet; `nil` when the app opens it itself.
    /// - Parameter itemID: Which of the list's rows it is of, if it is one's.
    @discardableResult
    func open<Page: CoordinatorProtocol>(_ page: @autoclosure () -> Page,
                                         from opener: (any CoordinatorProtocol)?,
                                         itemID: String? = nil,
                                         animated: Bool = true) -> Page {
        let isFromList = isList(opener)
        guard isFromList || topPage == nil else {
            let page = page()
            pageStack.push(page, animated: animated)
            return page
        }
        // The list's search field stays in the window beside the page, and its keyboard would lie over it.
        if isFromList, !navigationSplitCoordinator.isCompact { KeyboardDismissal.endEditing() }
        return withAnimations(animated) {
            pageStack.popToRoot(animated: false)
            pageStack.setRootCoordinator(nil)
            let page = page()
            itemPage = isFromList ? page : nil
            self.itemID = itemID
            pageStack.setRootCoordinator(page, animated: animated)
            if navigationSplitCoordinator.detailCoordinator !== pageStack {
                navigationSplitCoordinator.setDetailCoordinator(pageStack, animated: animated)
            }
            return page
        }
    }
    
    /// Closes a page and what was opened from it. One that isn't there any more closes nothing: beside the list another may have
    /// taken its place while it was still busy.
    func close(_ page: (any CoordinatorProtocol)?, animated: Bool = true) {
        guard let page, topPage != nil else { return }
        if page === pageStack.rootCoordinator {
            closeAll(animated: animated)
        } else if pageStack.stackCoordinators.contains(where: { $0 === page }) {
            withAnimations(animated) {
                pageStack.pop(to: page, animated: animated)
                pageStack.pop(animated: animated)
            }
        }
    }
    
    /// Back to the list alone, with the placeholder beside it.
    func closeAll(animated: Bool) {
        guard navigationSplitCoordinator.detailCoordinator === pageStack else { return }
        withAnimations(animated) {
            navigationSplitCoordinator.setDetailCoordinator(nil, animated: animated)
        }
    }
    
    private func observeItem() {
        let item = withObservationTracking {
            itemBesideList
        } onChange: { [weak self] in
            // Called before the change lands, so it is read again a turn later.
            Task { @MainActor [weak self] in self?.observeItem() }
        }
        guard item != markedItem else { return }
        markedItem = item
        markItem?(item)
    }
    
    private func isList(_ opener: (any CoordinatorProtocol)?) -> Bool {
        opener != nil && opener === listStack.rootCoordinator
    }
    
    private func withAnimations<Result>(_ animated: Bool, _ change: () -> Result) -> Result {
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        return withTransaction(transaction, change)
    }
}

extension NavigationTabCoordinator {
    /// The tabs' view says in how many columns they are shown, to every split at once: one in a tab that isn't selected has no
    /// view to hear it from.
    ///
    /// In one column every list is back. As a phone is turned upright SwiftUI itself writes «detail only» into the split on
    /// screen, and the list stayed away the next time the phone lay on its side. That can't be told from a list the person has
    /// put away, so theirs stays away for as long as there are two columns, through other tabs too, and no longer.
    /// It is said on the way out of one column too: Element's split view undoes a change made while the app is in the background.
    func setSplitsCompact(_ isCompact: Bool) {
        for case let split as NavigationSplitCoordinator in tabCoordinators {
            if isCompact || split.isCompact { split.columnVisibility = .all }
            split.isCompact = isCompact
        }
    }
}
