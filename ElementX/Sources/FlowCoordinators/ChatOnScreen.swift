//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): which chat, or which thread of it, the person has in front of them, in whatever tab or sheet, so
// that its own messages drop no banner and everybody else's do. Read from the navigation itself each time it is asked:
// nothing is remembered, so a thread that closed can't still count as open, nor the chat under it as closed.
//

import Foundation

nonisolated struct ChatOnScreen: Equatable {
    let roomID: String
    /// The thread's root; `nil` for the chat itself.
    var threadRootEventID: String?
}

/// A screen that is a chat or one of its threads.
protocol ShowsAChat: CoordinatorProtocol {
    var chatShown: ChatOnScreen { get }
}

/// A low sheet over a chat, which goes on showing above it: the sheet itself, or the page on top of the sheet's stack.
protocol LeavesTheChatInView: CoordinatorProtocol { }

extension RoomScreenCoordinator: ShowsAChat { }
extension ThreadTimelineScreenCoordinator: ShowsAChat { }
extension ExpressionPickerScreenCoordinator: LeavesTheChatInView { }
extension ResolveVerifiedUserSendFailureScreenCoordinator: LeavesTheChatInView { }
extension ArmToolScreenCoordinator: LeavesTheChatInView { }

extension ChatOnScreen {
    /// Whether a message is among those this chat or thread shows. With threads off a chat shows its threads' messages too.
    func shows(messageIn roomID: String, threadRootEventID: String?, threadsEnabled: Bool) -> Bool {
        guard roomID == self.roomID else { return false }
        return threadRootEventID == self.threadRootEventID || (self.threadRootEventID == nil && !threadsEnabled)
    }
    
    /// The chat in front of the person, `nil` when there is none or something covers it: another screen, a sheet, the call
    /// screen or its ring. A call's bar covers nothing.
    @MainActor static func current(in root: NavigationRootCoordinator) -> ChatOnScreen? {
        guard let tabs = root.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>, root.isShowing(tabs),
              let tab = tabs.selectedTab, tabs.isShowingTab(tab),
              let shown = zip(tabs.tabTags, tabs.tabCoordinators).first(where: { $0.0 == tab })?.1 else {
            return nil
        }
        return onTop(of: shown)
    }
    
    @MainActor private static func onTop(of coordinator: any CoordinatorProtocol) -> ChatOnScreen? {
        switch coordinator {
        case let split as NavigationSplitCoordinator:
            if let modal = modal(cover: split.fullScreenCoverCoordinator, sheet: split.sheetCoordinator) {
                return onTop(of: modal)
            }
            // The list's own stack is in front only while nothing is open beside it, or over it on an iPhone.
            let detailStack = split.detailCoordinator as? NavigationStackCoordinator
            let isDetailEmpty = detailStack.map { $0.rootCoordinator == nil && $0.stackCoordinators.isEmpty } ?? (split.detailCoordinator == nil)
            return (isDetailEmpty ? split.sidebarCoordinator : split.detailCoordinator).flatMap(onTop)
        case let stack as NavigationStackCoordinator:
            if let modal = modal(cover: stack.fullScreenCoverCoordinator, sheet: stack.sheetCoordinator) {
                return onTop(of: modal)
            }
            return (stack.stackCoordinators.last ?? stack.rootCoordinator).flatMap(onTop)
        default:
            return (coordinator as? ShowsAChat)?.chatShown
        }
    }
    
    /// What covers a screen, if anything does.
    @MainActor private static func modal(cover: (any CoordinatorProtocol)?, sheet: (any CoordinatorProtocol)?) -> (any CoordinatorProtocol)? {
        cover ?? (sheet.map(leavesTheChatInView) == true ? nil : sheet)
    }
    
    @MainActor private static func leavesTheChatInView(_ sheet: any CoordinatorProtocol) -> Bool {
        guard let stack = sheet as? NavigationStackCoordinator else { return sheet is LeavesTheChatInView }
        return modal(cover: stack.fullScreenCoverCoordinator, sheet: stack.sheetCoordinator) == nil
            && (stack.stackCoordinators.last ?? stack.rootCoordinator) is LeavesTheChatInView
    }
}
