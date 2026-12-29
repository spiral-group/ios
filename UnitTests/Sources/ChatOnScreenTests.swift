//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): which chat or thread is in front of the person, in every tab and sheet.
//

@testable import Spiral
import Testing
import UserNotifications

@MainActor
struct ChatOnScreenTests {
    private typealias HomeTab = UserSessionFlowCoordinator.HomeTab
    
    private let root = NavigationRootCoordinator()
    private let tabs = NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>()
    private let chats = NavigationSplitCoordinator(placeholderCoordinator: Screen())
    private let agents = NavigationSplitCoordinator(placeholderCoordinator: Screen())
    /// The stack of the chat opened in the Chats tab.
    private let stack: NavigationStackCoordinator
    
    private let chat = ChatOnScreen(roomID: "!chat")
    private let thread = ChatOnScreen(roomID: "!chat", threadRootEventID: "$thread")
    private let assistantsThread = ChatOnScreen(roomID: "!assistant", threadRootEventID: "$post")
    
    init() {
        stack = NavigationStackCoordinator(navigationSplitCoordinator: chats)
        let list = NavigationStackCoordinator(navigationSplitCoordinator: chats)
        list.setRootCoordinator(Screen())
        chats.setSidebarCoordinator(list)
        let agentsList = NavigationStackCoordinator(navigationSplitCoordinator: agents)
        agentsList.setRootCoordinator(Screen())
        agents.setSidebarCoordinator(agentsList)
        tabs.setTabs([.init(coordinator: chats, details: .init(tag: .chats, title: "Chats", icon: \.chat, selectedIcon: \.chatSolid)),
                      .init(coordinator: agents, details: .init(tag: .agents, title: "Agents", icon: \.help, selectedIcon: \.helpSolid))])
        root.setRootCoordinator(tabs)
    }
    
    // MARK: - What is on the screen
    
    @Test
    func theListAloneIsNoChat() {
        #expect(ChatOnScreen.current(in: root) == nil)
    }
    
    @Test
    func aThreadOverItsChatAndTheChatOnceTheThreadCloses() {
        openChat()
        #expect(ChatOnScreen.current(in: root) == chat)
        stack.push(ChatScreen(thread))
        #expect(ChatOnScreen.current(in: root) == thread)
        stack.pop()
        #expect(ChatOnScreen.current(in: root) == chat)
    }
    
    /// Making a post: the assistant's thread is pushed in the catalogue's sheet, over another chat.
    @Test
    func theAssistantsThreadInASheetAndTheChatOnceTheSheetCloses() {
        openChat()
        let sheet = NavigationStackCoordinator()
        sheet.setRootCoordinator(Screen())
        stack.setSheetCoordinator(sheet)
        #expect(ChatOnScreen.current(in: root) == nil, "the catalogue covers the chat")
        sheet.push(ChatScreen(assistantsThread))
        #expect(ChatOnScreen.current(in: root) == assistantsThread)
        stack.setSheetCoordinator(nil)
        #expect(ChatOnScreen.current(in: root) == chat)
    }
    
    @Test
    func aChatOpenedInAnotherTab() {
        openChat()
        tabs.selectedTab = .agents
        #expect(ChatOnScreen.current(in: root) == nil, "the chat of the Chats tab is behind")
        let agentsStack = NavigationStackCoordinator(navigationSplitCoordinator: agents)
        agentsStack.setRootCoordinator(ChatScreen(assistantsThread))
        agents.setDetailCoordinator(agentsStack)
        #expect(ChatOnScreen.current(in: root) == assistantsThread)
        tabs.selectedTab = .chats
        #expect(ChatOnScreen.current(in: root) == chat)
    }
    
    @Test
    func aChatPushedOnTheListsOwnStack() throws {
        tabs.selectedTab = .agents
        let list = try #require(agents.sidebarCoordinator as? NavigationStackCoordinator)
        list.push(ChatScreen(chat))
        #expect(ChatOnScreen.current(in: root) == chat)
        agents.setDetailCoordinator(NavigationStackCoordinator(navigationSplitCoordinator: agents))
        #expect(ChatOnScreen.current(in: root) == chat, "a detail with no screen yet shows nothing over it")
    }
    
    // MARK: - What covers it
    
    @Test
    func theCallScreenCoversItAndItsBarDoesNot() {
        openChat()
        tabs.setOverlayCoordinator(Screen())
        #expect(ChatOnScreen.current(in: root) == nil)
        tabs.setOverlayPresentationMode(.minimized)
        #expect(ChatOnScreen.current(in: root) == chat)
    }
    
    @Test
    func aPushedScreenACoverAndASheetCoverIt() {
        openChat()
        stack.push(Screen())
        #expect(ChatOnScreen.current(in: root) == nil, "the chat's details, say")
        stack.pop()
        chats.setFullScreenCoverCoordinator(Screen())
        #expect(ChatOnScreen.current(in: root) == nil)
        chats.setFullScreenCoverCoordinator(nil)
        tabs.setFullScreenCoverCoordinator(Screen())
        #expect(ChatOnScreen.current(in: root) == nil, "the ring of a call")
        tabs.setFullScreenCoverCoordinator(nil)
        tabs.setSheetCoordinator(Screen())
        #expect(ChatOnScreen.current(in: root) == nil)
        tabs.setSheetCoordinator(nil)
        root.setSheetCoordinator(Screen())
        #expect(ChatOnScreen.current(in: root) == nil, "a share into the app")
        root.setSheetCoordinator(nil)
        #expect(ChatOnScreen.current(in: root) == chat)
        root.setRootCoordinator(Screen())
        #expect(ChatOnScreen.current(in: root) == nil, "signed out")
    }
    
    /// Picking a reaction: the chat shows above the half-height sheet, as it did for the banner all along.
    @Test
    func aSheetThatLeavesTheChatInViewDoesNotCoverIt() {
        openChat()
        stack.setSheetCoordinator(LowSheet())
        #expect(ChatOnScreen.current(in: root) == chat)
        
        let sheet = NavigationStackCoordinator()
        sheet.setRootCoordinator(ChatScreen(assistantsThread))
        stack.setSheetCoordinator(sheet)
        sheet.setSheetCoordinator(LowSheet())
        #expect(ChatOnScreen.current(in: root) == assistantsThread, "over a thread in a sheet too")
        
        // Turning a tool on: a low page pushed over the sheet's own full one.
        let tools = NavigationStackCoordinator()
        tools.setRootCoordinator(Screen())
        stack.setSheetCoordinator(tools)
        #expect(ChatOnScreen.current(in: root) == nil)
        tools.push(LowSheet())
        #expect(ChatOnScreen.current(in: root) == chat)
    }
    
    // MARK: - Whose messages it shows
    
    @Test
    func aChatShowsItsOwnMessagesAndNoThreads() {
        #expect(chat.shows(messageIn: "!chat", threadRootEventID: nil, threadsEnabled: true))
        #expect(!chat.shows(messageIn: "!chat", threadRootEventID: "$thread", threadsEnabled: true))
        #expect(!chat.shows(messageIn: "!other", threadRootEventID: nil, threadsEnabled: true))
        #expect(chat.shows(messageIn: "!chat", threadRootEventID: "$thread", threadsEnabled: false), "threads off: all messages are in the chat")
    }
    
    @Test
    func aThreadShowsItsOwnMessagesAlone() {
        #expect(thread.shows(messageIn: "!chat", threadRootEventID: "$thread", threadsEnabled: true))
        #expect(!thread.shows(messageIn: "!chat", threadRootEventID: "$another", threadsEnabled: true))
        #expect(!thread.shows(messageIn: "!chat", threadRootEventID: nil, threadsEnabled: true))
        #expect(!thread.shows(messageIn: "!other", threadRootEventID: "$thread", threadsEnabled: true))
    }
    
    // MARK: - The banner
    
    @Test
    func aBannerIsAskedAboutTheThreadItsMessageIsIn() {
        let content = UNMutableNotificationContent()
        content.roomID = thread.roomID
        content.receiverID = "@alice:spiral.md"
        func drops(over shown: ChatOnScreen, activeUserID: String = "@alice:spiral.md") -> Bool {
            AppCoordinator.shouldDisplayInAppNotification(content: content, activeUserID: activeUserID) {
                shown.shows(messageIn: $0, threadRootEventID: $1, threadsEnabled: true)
            }
        }
        #expect(!drops(over: chat))
        #expect(drops(over: thread))
        
        content.threadRootEventID = thread.threadRootEventID
        #expect(!drops(over: thread))
        #expect(drops(over: chat))
        #expect(drops(over: thread, activeUserID: "@bob:spiral.md"), "another account's")
    }
    
    // MARK: - Helpers
    
    private func openChat() {
        stack.setRootCoordinator(ChatScreen(chat))
        chats.setDetailCoordinator(stack)
    }
    
    private final class Screen: CoordinatorProtocol { }
    private final class LowSheet: LeavesTheChatInView { }
    
    private final class ChatScreen: ShowsAChat {
        let chatShown: ChatOnScreen
        
        init(_ chat: ChatOnScreen) {
            chatShown = chat
        }
    }
}
