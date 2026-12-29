//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the Calls tab's calls.
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import SwiftUI
import Testing

struct CallsScreenViewModelTests {
    private let rust = RustCallHistory()
    private let rooms = CurrentValueSubject<[RoomSummary], Never>(CallHistoryFixture.rooms)
    private let loadingState = CurrentValueSubject<ClientProxyLoadingState, Never>(.notLoading)
    private let notificationCenter = NotificationCenter()
    private let members = ChatMembers()
    private let clock = TestTime()
    private let service: CallHistoryService
    private let contacts = SearchedContacts()
    private let viewModel: CallsScreenViewModel
    
    private var context: CallsScreenViewModel.Context {
        viewModel.context
    }
    
    init() {
        let clientProxy = ClientProxyMock(.init(userID: "@me:spiral.md"))
        let roomSummaryProvider = RoomSummaryProviderMock(.init())
        roomSummaryProvider.roomListPublisher = rooms.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = roomSummaryProvider
        clientProxy.loadingStatePublisher = loadingState.asCurrentValuePublisher()
        service = rust.makeService()
        viewModel = CallsScreenViewModel(callHistory: service,
                                         clientProxy: clientProxy,
                                         mediaProvider: MediaProviderMock(.init()),
                                         contacts: contacts,
                                         readPerson: { [members] in try await members.read($0) },
                                         notificationCenter: notificationCenter,
                                         today: { [clock] in clock.today },
                                         clock: { [clock] in clock.now })
    }
    
    // MARK: - On the screen
    
    /// Each of the three alone would mark the missed calls seen on every device for nobody's eyes.
    @Test("The list is on the screen only while its tab shows, the app is in front, and it is the calls' half")
    func onScreen() {
        viewModel.setTabShown(true)
        #expect(rust.subscribed.isEmpty, "locked, or in the background: nothing is asked for")
        viewModel.setAppInFront(true)
        #expect(rust.onScreen == ["0 true"])
        
        viewModel.setAppInFront(false)
        #expect(rust.onScreen.last == "0 false")
        viewModel.setAppInFront(true)
        viewModel.setTabShown(false)
        #expect(rust.onScreen.last == "0 false")
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        #expect(rust.onScreen == ["0 true", "0 false", "0 true", "0 false"], "another tab is open")
        
        viewModel.setTabShown(true)
        context.part = .contacts
        context.send(viewAction: .partChanged)
        #expect(rust.onScreen.last == "0 false")
        context.part = .calls
        context.send(viewAction: .partChanged)
        #expect(rust.onScreen.last == "0 true")
        #expect(rust.subscribed.count == 1)
    }
    
    // MARK: - What the list says
    
    @Test("Only everything read, with nothing unreadable, is «no calls»", arguments: [
        (SpiralCallCoverage.loading, UInt32(0), CallsScreenContent.loading),
        (.filling, 0, .loading),
        (.resting, 0, .loading),
        (.waitingForNetwork, 0, .empty(.notKnown)),
        (.complete(sinceTsMillis: 0), 1, .empty(.notKnown)),
        (.complete(sinceTsMillis: 0), 0, .empty(.noCalls))
    ])
    func emptyList(coverage: SpiralCallCoverage, unreadCalls: UInt32, content: CallsScreenContent) async throws {
        #expect(context.viewState.content == .loading)
        show()
        // A row first, so that every answer is a change.
        try await update(.mock(rows: [.mock("a")]))
        
        try await update(.mock(coverage: coverage, unreadCalls: unreadCalls)) { $0.rows.isEmpty }
        
        #expect(context.viewState.content == content)
        #expect(!context.viewState.isLoadingOlder)
    }
    
    @Test("An empty list of missed calls says that, and keeps the way back to all of them")
    func noMissedCalls() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        #expect(context.viewState.showsFilter)
        context.send(viewAction: .setFilter(.missed))
        #expect(context.viewState.filter == .missed)
        #expect(context.viewState.rows.count == 1, "until the other filter's rows come")
        
        try await update(.mock(), to: 1) { $0.rows.isEmpty }
        
        #expect(context.viewState.content == .empty(.noMissedCalls))
        #expect(context.viewState.showsFilter)
        context.send(viewAction: .setFilter(.all))
        try await update(.mock(), to: 2) { $0.content == .empty(.noCalls) }
        #expect(!context.viewState.showsFilter)
    }
    
    @Test("The loader under the rows is for calls on their way, and for nothing else")
    func loadingOlder() async throws {
        show()
        try await update(.mock(rows: [.mock("a")], hasMore: true, coverage: .filling)) { $0.isLoadingOlder }
        try await update(.mock(rows: [.mock("a")], hasMore: true, coverage: .resting)) { !$0.isLoadingOlder }
        try await update(.mock(rows: [.mock("a")], hasMore: true, coverage: .filling)) { $0.isLoadingOlder }
        try await update(.mock(rows: [.mock("a")], hasMore: true, coverage: .waitingForNetwork)) { !$0.isLoadingOlder }
        try await update(.mock(rows: [.mock("a"), .mock("b")], hasMore: true)) { $0.rows.count == 2 }
        #expect(!context.viewState.isLoadingOlder)
    }
    
    @Test("While offline the rows and the title stay")
    func connecting() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        
        let deferred = deferFulfillment(context.observe(\.viewState.isConnecting)) { $0 }
        loadingState.send(.loading)
        try await deferred.fulfill()
        
        #expect(context.viewState.title == "Calls")
        #expect(context.viewState.rows.count == 1)
    }
    
    @Test("The end of the list asks for more only while Rust has more")
    func reachedEnd() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        context.send(viewAction: .reachedEnd)
        #expect(rust.loadMoreCount == 0)
        
        try await update(.mock(rows: [.mock("a"), .mock("b")], hasMore: true)) { $0.rows.count == 2 }
        #expect(rust.loadMoreCount == 0, "never because an update came")
        context.send(viewAction: .reachedEnd)
        #expect(rust.loadMoreCount == 1)
    }
    
    // MARK: - Names
    
    @Test("A row has the name Rust gives it, which is the one searched, and its chat's picture, which it follows")
    func names() async throws {
        show()
        try await update(.mock(rows: [.mock("a", name: "Lena"), .mock("b", name: nil, roomID: "!lviv", outcome: .ended, isDM: false),
                                      .mock("c", name: nil, roomID: "!gone", peerUserID: "@taras:spiral.md")])) { $0.rows.count == 3 }
        #expect(context.viewState.rows.map(\.name) == ["Lena", nil, "@taras:spiral.md"], "the room list has other names")
        #expect(context.viewState.rows.map(\.displayName) == ["Lena", L10n.commonNoRoomName, "@taras:spiral.md"], "never a chat's ID")
        #expect(context.viewState.rows[0].avatar == .heroes([.init(userID: "@olena:spiral.md", displayName: "Olena Koval")]))
        
        try await update(.mock(rows: [.mock("a", name: "Olena K.")])) { $0.rows.first?.name == "Olena K." }
        
        // She takes a new picture while another tab is open.
        viewModel.setTabShown(false)
        let picture: URL = "mxc://spiral.md/olena"
        rooms.send([.mock(id: "!olena", name: "Olena K.", isDirect: true, heroes: [.init(userID: "@olena:spiral.md", displayName: "Olena K.", avatarURL: picture)])])
        try await Task.sleep(for: .milliseconds(100))
        #expect(context.viewState.rows.first?.avatar == .heroes([.init(userID: "@olena:spiral.md", displayName: "Olena Koval")]), "nobody looks")
        viewModel.setTabShown(true)
        #expect(context.viewState.rows.first?.avatar == .heroes([.init(userID: "@olena:spiral.md", displayName: "Olena K.", avatarURL: picture)]))
    }
    
    @Test("A chat everybody left is titled as in Chats; any other has the row's own name", arguments: [
        ("Maria, Oleh (not in chat)", "Maria, Oleh (not in chat)"),
        (String?.none, "Maria, Oleh")
    ])
    func emptyChat(emptyTitle: String?, title: String) async throws {
        var room = RoomSummary.mock(id: "!lviv", name: emptyTitle ?? "Summer in Lviv")
        room.emptyTitle = emptyTitle
        rooms.send([room])
        show()
        try await update(.mock(rows: [.mock("a", name: "Maria, Oleh", roomID: "!lviv", outcome: .ended, isDM: false)]))
        #expect(context.viewState.rows.first?.title == title)
    }
    
    @Test("Somebody who couldn't be read is read again when the room list changes and when the tab comes back, and not before")
    func readingAgain() async throws {
        let picture: URL = "mxc://spiral.md/olena"
        rooms.send([.mock(id: "!olena", name: "Empty Room", isDirect: true)])
        members.known = [:]
        members.fails = true
        show()
        try await update(.mock(rows: [.mock("a")]))
        try await waitFor { members.asked.count == 1 }
        try await update(.mock(rows: [.mock("a"), .mock("b")])) { $0.rows.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(members.asked.count == 1, "not with every update of the calls")
        #expect(context.viewState.rows.first?.name == "Olena Koval", "the name is Rust's")
        
        rooms.send([.mock(id: "!olena", name: "Empty Room", isDirect: true)])
        try await waitFor { members.asked.count == 2 }
        members.fails = false
        members.known = ["@olena:spiral.md": .init(name: "Olena Koval", avatarURL: picture)]
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        try await waitFor { context.viewState.rows.first?.avatar == .heroes([.init(userID: "@olena:spiral.md", displayName: "Olena Koval", avatarURL: picture)]) }
        
        rooms.send([.mock(id: "!olena", name: "Empty Room", isDirect: true)])
        try await Task.sleep(for: .milliseconds(100))
        #expect(members.asked.count == 3, "an answer is kept")
    }
    
    @Test("The picture of somebody their chat doesn't name any more is read from it once")
    func pictureOfSomebodyWhoLeft() async throws {
        rooms.send([.mock(id: "!olena", name: "Empty Room", isDirect: true)])
        let picture: URL = "mxc://spiral.md/olena"
        members.known = ["@olena:spiral.md": .init(name: "Olena Koval", avatarURL: picture)]
        let avatar = RoomAvatar.heroes([.init(userID: "@olena:spiral.md", displayName: "Olena Koval", avatarURL: picture)])
        show()
        try await update(.mock(rows: [.mock("a"), .mock("b", roomID: "!gone", peerUserID: "@taras:spiral.md")])) { $0.rows.first?.avatar == avatar }
        
        try await update(.mock(rows: [.mock("a"), .mock("b", roomID: "!gone", peerUserID: "@taras:spiral.md"), .mock("c")])) { $0.rows.count == 3 }
        #expect(members.asked.sorted() == ["@olena:spiral.md", "@taras:spiral.md"])
    }
    
    @Test("A new day draws the times again")
    func newDay() async throws {
        show()
        try await update(.mock(rows: [.mock("a", rangAt: .mock)]))
        let time = context.viewState.rows.first?.time
        #expect(time == Date.mock.formatted(date: .omitted, time: .shortened))
        
        let deferred = deferFulfillment(context.observe(\.viewState.rows)) { $0.first?.time == "Tue" }
        clock.today = .mock.addingTimeInterval(86400)
        notificationCenter.post(name: .NSCalendarDayChanged, object: nil)
        try await deferred.fulfill()
        #expect(context.viewState.rows.first?.accessibilityLabel.hasSuffix(", Yesterday") == true, "VoiceOver says the day in full")
    }
    
    // MARK: - The words
    
    @Test("Every outcome has the words, the colour and the sentence of the guide", arguments: Self.outcomes)
    func words(_ expected: Words) async throws {
        show()
        try await update(.mock(rows: [expected.row]))
        let row = try #require(context.viewState.rows.first)
        #expect(row.line.words == expected.words)
        #expect(row.line.tone == expected.tone)
        #expect(row.isMissed == (expected.tone == .critical))
        #expect(row.accessibilityLabel == expected.spoken + ", " + row.spokenTime)
    }
    
    // MARK: - The search
    
    @Test("One search over both halves: the same from either, over all calls whatever the filter")
    func search() async throws {
        show()
        context.send(viewAction: .setFilter(.missed))
        try await update(.mock(rows: [.mock("m", isMissed: true)]), to: 1)
        type("")
        #expect(contacts.asked == [""], "the field is open")
        #expect(context.viewState.search == nil, "the list stays until a letter is typed")
        
        type(" ma ")
        #expect(contacts.asked == ["", "ma"])
        #expect(rust.subscribed == [.all, .missed, .all])
        try await waitFor { rust.queryLog.queries == ["2 ma"] }
        contacts.found.send(.init(people: [Self.maria], isKnown: true))
        try await update(.mock(rows: [.mock("a"), .mock("b")], query: "ma"), to: 2) { $0.search?.rows.count == 2 }
        
        #expect(context.viewState.search?.contacts == [Self.maria])
        #expect(context.viewState.rows.map(\.id) == ["m"], "the half waits underneath")
        #expect(context.viewState.filter == .missed)
    }
    
    @Test("The rows of the letters before stay until the new ones come, and an answer to other letters is none")
    func staleAnswers() async throws {
        show()
        try await update(.mock(rows: [.mock("a"), .mock("b"), .mock("c")]))
        type("o")
        try await update(.mock(rows: [.mock("a"), .mock("b")], query: "o")) { $0.search?.rows.count == 2 }
        type("ol")
        #expect(context.viewState.search?.rows.map(\.id) == ["a", "b"], "no flicker")
        
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("c")], query: "o"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(context.viewState.search?.rows.map(\.id) == ["a", "b"])
        try await update(.mock(rows: [.mock("b")], query: "ol")) { $0.search?.rows.map(\.id) == ["b"] }
    }
    
    @Test("Whoever begins to search has done choosing")
    func searchWhileChoosing() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        context.send(viewAction: .edit)
        context.selectedRowIDs = ["a"]
        type("")
        #expect(!context.viewState.isEditing)
        #expect(context.selectedRowIDs.isEmpty)
    }
    
    @Test("While the search is open the bar does nothing of the half's: no choosing, no other half")
    func editWhileSearching() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        #expect(context.viewState.isBarActive)
        type("")
        #expect(!context.viewState.isBarActive)
        context.send(viewAction: .edit)
        #expect(!context.viewState.isEditing)
        type("ol")
        #expect(!context.viewState.isBarActive)
        context.send(viewAction: .edit)
        #expect(!context.viewState.isEditing)
        
        context.isSearchPresented = false
        context.send(viewAction: .searchChanged)
        #expect(context.viewState.isBarActive)
        context.send(viewAction: .edit)
        #expect(context.viewState.isEditing)
    }
    
    @Test("A search opened anew doesn't begin with what the last one found")
    func searchAgain() async throws {
        show()
        try await update(.mock(rows: [.mock("a"), .mock("b")])) { $0.rows.count == 2 }
        type("zoo")
        contacts.found.send(.init(people: [], isKnown: true))
        try await update(.mock(rows: [.mock("b")], query: "zoo")) { $0.search?.rows.count == 1 }
        context.isSearchPresented = false
        context.send(viewAction: .searchChanged)
        type("o")
        notificationCenter.post(name: .NSCalendarDayChanged, object: nil) // Everything is drawn again.
        try await Task.sleep(for: .milliseconds(50))
        #expect(context.viewState.search?.rows.isEmpty == true)
        #expect(context.viewState.search?.hasNoResults == false)
    }
    
    /// A ring whose key never comes stays unread for good: whoever has one would get a blank page after every search.
    @Test("«No results» when nobody answers and every call is read, whatever can't be read of them", arguments: [
        (SpiralCallCoverage.complete(sinceTsMillis: 0), UInt32(0), true, false, true),
        (.complete(sinceTsMillis: 0), 0, false, false, false),
        (.complete(sinceTsMillis: 0), 0, true, true, false),
        (.complete(sinceTsMillis: 0), 3, true, false, true),
        (.filling, 0, true, false, false),
        (.waitingForNetwork, 0, true, false, false),
        (.loading, 0, true, false, false)
    ])
    func noResults(coverage: SpiralCallCoverage, unreadCalls: UInt32, areContactsKnown: Bool, isSomebodyFound: Bool, isSaid: Bool) async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        type("zoo")
        #expect(context.viewState.search?.hasNoResults == false, "not before the answers")
        contacts.found.send(.init(people: isSomebodyFound ? [Self.maria] : [], isKnown: areContactsKnown))
        // A row first, so that every answer is a change.
        try await update(.mock(rows: [.mock("a")], query: "zoo")) { $0.search?.rows.count == 1 }
        try await update(.mock(coverage: coverage, unreadCalls: unreadCalls, query: "zoo")) { $0.search?.rows.isEmpty == true }
        #expect(context.viewState.search?.hasNoResults == isSaid)
    }
    
    @Test("With no call found and the contacts not read, the wait shows after a moment, not at every letter, and gives way to the answer")
    func waitingForContacts() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        type("zo")
        contacts.found.send(.init(people: [], isKnown: false))
        try await Task.sleep(for: .milliseconds(400))
        #expect(context.viewState.search?.showsWaiting == false, "the calls haven't answered")
        try await update(.mock(query: "zo")) { $0.search?.isWaitingForContacts == true }
        #expect(context.viewState.search?.showsWaiting == false, "it would flash")
        
        type("zoo")
        try await Task.sleep(for: .milliseconds(400))
        #expect(context.viewState.search?.showsWaiting == false, "the calls haven't answered these letters")
        rust.listListeners[0].onUpdate(state: .mock(query: "zoo"))
        try await waitFor { context.viewState.search?.showsWaiting == true }
        type("zoom")
        #expect(context.viewState.search?.showsWaiting == true, "it doesn't come and go with the letters")
        
        contacts.found.send(.init(people: [], isKnown: true))
        #expect(context.viewState.search?.showsWaiting == false)
        #expect(context.viewState.search?.hasNoResults == true)
    }
    
    @Test("What is said under the calls found is what is being waited for", arguments: [
        (SpiralCallCoverage.filling, CallsSearch.Rest.loadingOlder), (.waitingForNetwork, .waitingForNetwork), (.resting, .resting),
        (.complete(sinceTsMillis: 0), .nothing), (.loading, .reading)
    ])
    func searchRest(coverage: SpiralCallCoverage, rest: CallsSearch.Rest) async throws {
        show()
        type("ol")
        try await update(.mock(rows: [.mock("a")], hasMore: true, coverage: coverage, query: "ol")) { $0.search?.rows.count == 1 }
        #expect(context.viewState.search?.rest == rest)
        #expect(!context.viewState.isLoadingOlder)
        context.send(viewAction: .reachedEnd)
        #expect(rust.loadMoreCount == 1, "the same end of the list, for the same letters")
    }
    
    @Test("Closing brings back the half, its filter and its rows, and forgets the letters")
    func closeSearch() async throws {
        show()
        context.send(viewAction: .setFilter(.missed))
        try await update(.mock(rows: [.mock("m", isMissed: true)]), to: 1)
        type("ol")
        try await update(.mock(rows: [.mock("a"), .mock("b")], query: "ol"), to: 2) { $0.search?.rows.count == 2 }
        
        context.isSearchPresented = false // The system may leave the letters.
        context.send(viewAction: .searchChanged)
        #expect(context.viewState.search == nil)
        #expect(context.searchQuery.isEmpty)
        #expect(contacts.asked.last == .some(nil))
        #expect(context.part == .calls)
        #expect(context.viewState.filter == .missed)
        #expect(context.viewState.rows.map(\.id) == ["m"], "before the filter's own rows are asked for again")
        // The day changes, or a chat does, while they are on their way.
        rooms.send(CallHistoryFixture.rooms)
        try await Task.sleep(for: .milliseconds(50))
        #expect(context.viewState.rows.map(\.id) == ["m"])
        #expect(rust.subscribed.last == .missed)
        try await update(.mock(rows: [.mock("m", isMissed: true), .mock("n", isMissed: true)]), to: 3) { $0.rows.count == 2 }
    }
    
    /// Opening the field alone would mark the missed calls seen on every device, for nobody's eyes.
    @Test("Opened from Contacts, the calls are on the screen from the first letter to the last")
    func searchFromContacts() {
        context.part = .contacts
        show()
        type("")
        #expect(rust.subscribed.isEmpty)
        type("o")
        #expect(rust.onScreen == ["0 true"])
        type("ol")
        type("")
        #expect(rust.onScreen == ["0 true", "0 false"], "the letters are gone, and Contacts shows")
        type("o")
        viewModel.setTabShown(false)
        #expect(rust.onScreen == ["0 true", "0 false", "0 true", "0 false"])
        viewModel.setTabShown(true)
        context.isSearchPresented = false
        context.send(viewAction: .searchChanged)
        #expect(rust.onScreen.last == "0 false")
        #expect(context.part == .contacts)
    }
    
    /// The iPad's rail makes the screen anew each time its tab is chosen: the field took the keyboard again.
    @Test("A tab that is left keeps its search, and nobody types in it any more")
    func searchOfATabThatIsLeft() async throws {
        show()
        type("ol")
        context.isSearchFocused = true
        try await update(.mock(rows: [.mock("b", roomID: "!taras")], query: "ol")) { $0.search?.rows.count == 1 }
        viewModel.setTabShown(false)
        #expect(!context.isSearchFocused)
        viewModel.setTabShown(true)
        #expect(!context.isSearchFocused)
        #expect(context.isSearchPresented)
        #expect(context.searchQuery == "ol")
        #expect(context.viewState.search?.rows.count == 1)
    }
    
    @Test("From the calls' half they were on the screen all along")
    func searchFromCalls() {
        show()
        type("o")
        type("")
        context.isSearchPresented = false
        context.send(viewAction: .searchChanged)
        #expect(rust.onScreen == ["0 true"])
    }
    
    @Test("A call found does what it does in the list, but not under a finger the rows moved from")
    func tapInTheSearch() async throws {
        show()
        try await update(.mock(rows: [.mock("a"), .mock("b", roomID: "!taras")]))
        clock.now += .seconds(5)
        type("ol")
        try await update(.mock(rows: [.mock("b", roomID: "!taras")], query: "ol")) { $0.search?.rows.count == 1 }
        #expect(sent { $0.send(viewAction: .tap(rowID: "b")) }.isEmpty)
        clock.now += .seconds(5)
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")) }.isEmpty, "it isn't on the screen")
        // Somebody found above moves the calls down.
        contacts.found.send(.init(people: [Self.maria], isKnown: true))
        #expect(sent { $0.send(viewAction: .tap(rowID: "b")) }.isEmpty)
        clock.now += .seconds(5)
        #expect(sent { $0.send(viewAction: .tap(rowID: "b")) }.count == 1)
        
        clock.now += .seconds(5)
        context.isSearchPresented = false
        context.send(viewAction: .searchChanged)
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")) }.isEmpty, "the list is back under the finger")
    }
    
    @Test("A call found is deleted after the same question")
    func deleteInTheSearch() async throws {
        show()
        type("ol")
        try await update(.mock(rows: [.mock("a", count: 2)], query: "ol")) { $0.search?.rows.count == 1 }
        context.send(viewAction: .delete(rowID: "a"))
        context.alertInfo?.secondaryButton?.action?()
        try await waitFor { rust.deleted == [["a-newer-0", "a"]] }
    }
    
    @Test("A call found that isn't among the missed ones underneath is deleted, and it alone")
    func deleteInTheSearchOverMissed() async throws {
        show()
        context.send(viewAction: .setFilter(.missed))
        try await update(.mock(rows: [.mock("m", isMissed: true)]), to: 1)
        type("ol")
        try await update(.mock(rows: [.mock("m", isMissed: true), .mock("a")], query: "ol"), to: 2) { $0.search?.rows.count == 2 }
        #expect(context.viewState.rows.map(\.id) == ["m"])
        context.send(viewAction: .delete(rowID: "a"))
        context.alertInfo?.secondaryButton?.action?()
        try await waitFor { !rust.deleted.isEmpty }
        #expect(rust.deleted == [["a"]])
    }
    
    @Test("A sign-out leaves nothing of a search on the screen, and nothing prints one")
    func signOutInASearch() async throws {
        show()
        type("ol")
        contacts.found.send(.init(people: [Self.maria], isKnown: true))
        try await update(.mock(rows: [.mock("a")], query: "ol")) { $0.search?.rows.count == 1 }
        let search = try #require(context.viewState.search)
        #expect(!"\(search)".contains("Olena") && !String(reflecting: search).contains("Maria"))
        service.end()
        #expect(context.viewState.search?.rows.isEmpty == true)
        #expect(context.viewState.search?.hasNoResults == false)
    }
    
    @Test("The arrow stands beside every call the person started, and not where the words don't say who did", arguments: [
        (SpiralCallOutcome.answered(lengthSecs: 60), true), (.answered(lengthSecs: nil), true), (.cancelled, true), (.declined(byMe: false), true),
        (.ringing, true), (.running(startedTsMillis: 0, isGroup: false, callerAlone: true, ownInCall: true, canJoin: false), true),
        (.running(startedTsMillis: 0, isGroup: true, callerAlone: false, ownInCall: true, canJoin: false), false),
        (.group(lengthSecs: 60, ownJoined: true), false), (.groupDeclined(byMe: false), false), (.ended, false)
    ])
    func outgoingArrow(outcome: SpiralCallOutcome, isShown: Bool) async throws {
        show()
        try await update(.mock(rows: [.mock("a", outcome: outcome, isOutgoing: true), .mock("b", outcome: outcome)])) { $0.rows.count == 2 }
        #expect(context.viewState.rows.map(\.isOutgoing) == [isShown, false])
    }
    
    // MARK: - A tap
    
    @Test("A tap does what Rust says: calls back as the call was, or opens the chat at the row's newest call")
    func tap() async throws {
        show()
        try await update(.mock(rows: [.mock("a", kind: .video, count: 2), .mock("b", roomID: "!lviv", isDM: false)])) { $0.rows.count == 2 }
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")) }.isEmpty, "the finger was on its way to a placeholder")
        clock.now += .seconds(10)
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")) } == [.callBack(roomID: "!olena", isVoiceCall: false, name: "Olena Koval")])
        #expect(sent { $0.send(viewAction: .tap(rowID: "b")) } == [.openChat(roomID: "!lviv", callID: "b")])
        #expect(sent { $0.send(viewAction: .openChat(rowID: "a")) } == [.openChat(roomID: "!olena", callID: "a-newer-0")])
        
        // She left the chat while the list was open.
        try await update(.mock(rows: [.mock("a", kind: .video, count: 2, tap: .openChat)])) { $0.rows.first?.tap == .openChat }
        clock.now += .seconds(10)
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")) } == [.openChat(roomID: "!olena", callID: "a-newer-0")])
        #expect(sent { $0.send(viewAction: .tap(rowID: "gone")) }.isEmpty)
    }
    
    @Test("A row whose call still goes asks for that call, and ⓘ for its chat")
    func tapOnARunningCall() async throws {
        let running = SpiralCallOutcome.running(startedTsMillis: nil, isGroup: true, callerAlone: false, ownInCall: true, canJoin: true)
        show()
        try await update(.mock(rows: [.mock("a", roomID: "!lviv", outcome: running, kind: .video, isDM: false, canDelete: false)]))
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")) } == [.openRunningCall(roomID: "!lviv", callID: "a", isVoiceCall: false)])
        #expect(sent { $0.send(viewAction: .activate(rowID: "a")) } == [.openRunningCall(roomID: "!lviv", callID: "a", isVoiceCall: false)])
        #expect(sent { $0.send(viewAction: .openChat(rowID: "a")) } == [.openChat(roomID: "!lviv", callID: "a")])
    }
    
    @Test("A tap calls once, and only on a row that stood still under the finger")
    func tapGuard() async throws {
        show()
        try await update(.mock(rows: [.mock("a"), .mock("b", roomID: "!taras")])) { $0.rows.count == 2 }
        clock.now += .seconds(5)
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")); $0.send(viewAction: .tap(rowID: "a")) }.count == 1)
        
        // A call comes in on top as the finger lands.
        clock.now += .seconds(5)
        try await update(.mock(rows: [.mock("new", roomID: "!iryna"), .mock("a"), .mock("b", roomID: "!taras")])) { $0.rows.count == 3 }
        #expect(sent { $0.send(viewAction: .tap(rowID: "new")) }.isEmpty)
        #expect(sent { $0.send(viewAction: .activate(rowID: "new")) }.count == 1, "by its name it is no other row")
        
        // Older rows under the others, and a call that joins a row, move nothing.
        clock.now += .seconds(5)
        try await update(.mock(rows: [.mock("new", roomID: "!iryna", count: 2), .mock("a"), .mock("b", roomID: "!taras"), .mock("old")])) { $0.rows.count == 4 }
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")) }.count == 1)
    }
    
    @Test("A finger on a ring that became a missed call in the same place calls nobody")
    func tapOnARingThatEnded() async throws {
        show()
        try await update(.mock(rows: [.mock("a", outcome: .ringing, tap: .openChat, canDelete: false)]))
        clock.now += .seconds(5)
        try await update(.mock(rows: [.mock("a", outcome: .missed, isMissed: true)])) { $0.rows.first?.isMissed == true }
        
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")) }.isEmpty)
        clock.now += CallTapGuard.movedRows
        #expect(sent { $0.send(viewAction: .tap(rowID: "a")) } == [.callBack(roomID: "!olena", isVoiceCall: true, name: "Olena Koval")])
    }
    
    // MARK: - Deleting
    
    @Test("A row is deleted after a question, with the calls it was drawn with when it was asked")
    func delete() async throws {
        show()
        try await update(.mock(rows: [.mock("a", count: 2), .mock("b", canDelete: false)])) { $0.rows.count == 2 }
        context.send(viewAction: .delete(rowID: "b"))
        #expect(context.alertInfo == nil, "a call that still goes")
        
        context.send(viewAction: .delete(rowID: "a"))
        #expect(context.alertInfo?.title == "Delete these 2 calls?")
        #expect(context.alertInfo?.message == UntranslatedL10n.screenCallsDeleteSeveralMessage)
        #expect(rust.deleted.isEmpty)
        // Another call joins the row while the question is up.
        try await update(.mock(rows: [.mock("a", count: 3), .mock("b", canDelete: false)])) { $0.rows.first?.callIDs.count == 3 }
        context.alertInfo?.secondaryButton?.action?()
        
        try await waitFor { rust.deleted == [["a-newer-0", "a"]] }
        #expect(context.viewState.rows.count == 2, "until Rust's list has lost it")
    }
    
    @Test("A deletion this device couldn't keep says so")
    func deletionFails() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        rust.failsToDelete = true
        context.send(viewAction: .delete(rowID: "a"))
        #expect(context.alertInfo?.title == "Delete this call?")
        #expect(context.alertInfo?.message == UntranslatedL10n.screenCallsDeleteMessage)
        
        let deferred = deferFulfillment(context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .deletionFailed }
        context.alertInfo?.secondaryButton?.action?()
        try await deferred.fulfill()
        #expect(context.alertInfo?.title == "Couldn't delete it. Try again.")
    }
    
    @Test("Editing deletes the selected rows together, counted in calls; a row that goes leaves the selection")
    func edit() async throws {
        show()
        try await update(.mock(rows: [.mock("a", count: 2), .mock("b", roomID: "!taras"), .mock("c", roomID: "!iryna"), .mock("d", canDelete: false)])) { $0.rows.count == 4 }
        #expect(context.viewState.canEdit)
        context.send(viewAction: .edit)
        #expect(context.viewState.isEditing)
        context.selectedRowIDs = ["a", "b", "c"]
        #expect(context.viewState.title == "4 selected")
        
        try await update(.mock(rows: [.mock("a", count: 2), .mock("b", roomID: "!taras"), .mock("d", canDelete: false)])) { $0.rows.count == 3 }
        #expect(context.selectedRowIDs == ["a", "b"])
        context.send(viewAction: .deleteSelected)
        #expect(context.alertInfo?.title == "Delete these 3 calls?")
        context.alertInfo?.secondaryButton?.action?()
        
        try await waitFor { rust.deleted == [["a-newer-0", "a", "b"]] }
        #expect(!context.viewState.isEditing)
        
        // Nothing left to select ends the editing.
        context.send(viewAction: .edit)
        try await update(.mock(rows: [.mock("d", canDelete: false)])) { $0.rows.count == 1 }
        #expect(!context.viewState.isEditing)
        #expect(!context.viewState.canEdit)
    }
    
    // MARK: - The account goes
    
    @Test("After the sign-out the screen has no calls, and none come back")
    func signOut() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        
        service.end()
        
        #expect(context.viewState.content == .loading)
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        rooms.send(CallHistoryFixture.rooms)
        #expect(context.viewState.rows.isEmpty)
        #expect(rust.subscribed.count == 1)
    }
    
    @Test("A deletion agreed to after the account ended deletes nothing, and tells of no failure")
    func confirmDeletionAfterTheEnd() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        context.send(viewAction: .delete(rowID: "a"))
        let confirm = try #require(context.alertInfo?.secondaryButton?.action)
        
        service.end()
        context.alertInfo = nil // As the system does with a button's tap.
        confirm()
        
        try await Task.sleep(for: .milliseconds(200))
        #expect(rust.deleted.isEmpty)
        #expect(context.alertInfo == nil)
    }
    
    @Test("A screen that is gone for good leaves nothing on the screen, the account still signed in")
    func stop() async throws {
        show()
        try await update(.mock(rows: [.mock("a")]))
        viewModel.stop()
        #expect(rust.aliveSubscriptions == 0)
        #expect(rust.isHistoryAlive)
        #expect(context.viewState.rows.count == 1, "no placeholders flash on its way out")
        
        service.end()
        #expect(context.viewState.rows.isEmpty, "a sign-out takes them all the same")
    }
    
    // MARK: - Helpers
    
    private static let maria = ContactPerson(userID: "@maria:spiral.md", name: "Maria Bondar", ownName: "Maria Bondar", avatarURL: nil)
    
    private func show() {
        viewModel.setTabShown(true)
        viewModel.setAppInFront(true)
    }
    
    /// What the open field has in it from now on.
    private func type(_ query: String) {
        context.isSearchPresented = true
        context.searchQuery = query
        context.send(viewAction: .searchChanged)
    }
    
    /// Rust's next answer to the list asked for `index`th, and what it changes on the screen.
    private func update(_ state: SpiralCallHistoryState, to index: Int = 0,
                        until isDone: (CallsScreenViewState) -> Bool = { !$0.rows.isEmpty }) async throws {
        rust.listListeners[index].onUpdate(state: state)
        try await waitFor { isDone(context.viewState) }
    }
    
    private func sent(_ act: (CallsScreenViewModel.Context) -> Void) -> [CallsScreenViewModelAction] {
        var actions = [CallsScreenViewModelAction]()
        let cancellable = viewModel.actionsPublisher.sink { actions.append($0) }
        defer { cancellable.cancel() }
        act(context)
        return actions
    }
    
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}

extension CallsScreenViewModelTests {
    nonisolated struct Words: CustomTestStringConvertible {
        let row: SpiralCallRow
        let words: String
        var tone = RoomListCallLine.Tone.secondary
        let spoken: String
        
        var testDescription: String {
            spoken
        }
    }
    
    nonisolated static var outcomes: [Words] {
        let group = "!lviv"
        func running(isGroup: Bool, callerAlone: Bool) -> SpiralCallOutcome {
            .running(startedTsMillis: 0, isGroup: isGroup, callerAlone: callerAlone, ownInCall: false, canJoin: true)
        }
        return [
            .init(row: .mock("a", outcome: .ringing), words: "Incoming call", spoken: "Olena Koval, Incoming call, Voice call"),
            .init(row: .mock("a", outcome: running(isGroup: false, callerAlone: false)), words: "Call in progress", tone: .success,
                  spoken: "Olena Koval, Call in progress, Voice call"),
            .init(row: .mock("a", outcome: running(isGroup: false, callerAlone: true)), words: "Olena Koval started a call", tone: .success,
                  spoken: "Olena Koval, Olena Koval started a call, Voice call"),
            .init(row: .mock("a", outcome: running(isGroup: false, callerAlone: true), isOutgoing: true), words: "Outgoing call", tone: .success,
                  spoken: "Olena Koval, Outgoing call, Voice call"),
            // The caller, not the chat, though the room list doesn't name them.
            .init(row: .mock("a", name: "Summer in Lviv", roomID: group, outcome: running(isGroup: false, callerAlone: true), callerUserID: "@maks:spiral.md", isDM: false),
                  words: "Maks started a call", tone: .success, spoken: "Summer in Lviv, Maks started a call, Voice call"),
            .init(row: .mock("a", name: "Summer in Lviv", roomID: group, outcome: running(isGroup: true, callerAlone: false), kind: .video, isDM: false), words: "Group call in progress", tone: .success,
                  spoken: "Summer in Lviv, Group call in progress, Video call"),
            .init(row: .mock("a", outcome: .missed, isMissed: true, count: 2), words: "Missed call", tone: .critical, spoken: "Olena Koval (2), Missed call, Voice call"),
            .init(row: .mock("a", outcome: .cancelled, isOutgoing: true), words: "Cancelled call", spoken: "Olena Koval, Cancelled call, Outgoing call, Voice call"),
            .init(row: .mock("a", outcome: .declined(byMe: true)), words: "You declined a call", spoken: "Olena Koval, You declined a call, Voice call"),
            .init(row: .mock("a", outcome: .declined(byMe: false), isOutgoing: true), words: "Call declined", spoken: "Olena Koval, Call declined, Outgoing call, Voice call"),
            .init(row: .mock("a", outcome: .answered(lengthSecs: 3959), kind: .video, isOutgoing: true), words: "Outgoing call\u{A0}· 1h\u{A0}5m",
                  spoken: "Olena Koval, Outgoing call, Video call, 1 hour, 5 minutes"),
            .init(row: .mock("a", outcome: .answered(lengthSecs: nil)), words: "Incoming call", spoken: "Olena Koval, Incoming call, Voice call"),
            .init(row: .mock("a", name: "Summer in Lviv", roomID: group, outcome: .group(lengthSecs: 61, ownJoined: true), isDM: false), words: "Group call\u{A0}· 1m",
                  spoken: "Summer in Lviv, Group call, Voice call, 1 minute"),
            .init(row: .mock("a", name: "Summer in Lviv", roomID: group, outcome: .group(lengthSecs: 61, ownJoined: false), isMissed: true, isDM: false), words: "Missed group call\u{A0}· 1m", tone: .critical,
                  spoken: "Summer in Lviv, Missed group call, Voice call, 1 minute"),
            .init(row: .mock("a", name: "Summer in Lviv", roomID: group, outcome: .groupDeclined(byMe: true), isDM: false), words: "Call ended", spoken: "Summer in Lviv, Call ended, Voice call"),
            .init(row: .mock("a", name: "Summer in Lviv", roomID: group, outcome: .groupDeclined(byMe: false), isMissed: true, isDM: false), words: "Missed group call", tone: .critical,
                  spoken: "Summer in Lviv, Missed group call, Voice call"),
            .init(row: .mock("a", name: "Summer in Lviv", roomID: group, outcome: .ended, isMissed: true, isDM: false), words: "Missed group call", tone: .critical,
                  spoken: "Summer in Lviv, Missed group call, Voice call"),
            .init(row: .mock("a", outcome: .ended), words: "Call ended", spoken: "Olena Koval, Call ended, Voice call")
        ]
    }
}

/// The tab's other half, as the search asks it.
private final class SearchedContacts: ContactsSearching {
    private(set) var asked = [String?]()
    let found = CurrentValueSubject<ContactsFound?, Never>(nil)
    
    var foundPublisher: CurrentValuePublisher<ContactsFound?, Never> {
        found.asCurrentValuePublisher()
    }
    
    func search(_ query: String?) {
        asked.append(query)
    }
}

/// Whom the chats' memberships know.
private final class ChatMembers {
    var known: [String: CallPerson.Profile] = ["@maks:spiral.md": .init(name: "Maks")]
    var fails = false
    private(set) var asked = [String]()
    
    func read(_ person: CallPerson) async throws -> CallPerson.Profile {
        asked.append(person.userID)
        if fails { throw ClientError.Generic(msg: "no network", details: nil) }
        return known[person.userID] ?? .init()
    }
}

private final class TestTime {
    var now = ContinuousClock.now
    var today = Date.mock
}

struct CallsDayTests {
    @Test("A call's time is short: the clock today, the weekday this week, the date in figures before", arguments: [
        ("en_GB", 0, "09:41"), ("en_GB", 1, "Mon"), ("en_GB", 6, "Wed"), ("en_GB", 7, "02/01"), ("en_GB", 12, "28/12"), ("en_GB", 400, "05/12/05"),
        ("en_US", 12, "12/28"), ("uk_UA", 0, "09:41"), ("uk_UA", 1, "пн"), ("uk_UA", 12, "28.12"), ("uk_UA", 400, "05.12.05")
    ])
    func days(locale: String, daysAgo: Int, expected: String) throws {
        // Tuesday, 9 January 2007.
        let day = try #require(Calendar.current.date(byAdding: .day, value: -daysAgo, to: .mock))
        #expect(day.formattedForCalls(now: .mock, locale: Locale(identifier: locale)) == expected)
    }
}

struct CallsEndOfListTests {
    @Test("Only a scroll towards the end asks, once")
    func scroll() {
        var end = CallsEndOfList()
        func reaches(_ offset: CGFloat, isNearEnd: Bool = true) -> Bool {
            end.reached(offset: offset, isNearEnd: isNearEnd)
        }
        #expect(!reaches(0), "the list opened with its end in sight")
        #expect(!reaches(80), "rows came above")
        
        end.setScrolling(true)
        #expect(!reaches(100, isNearEnd: false))
        #expect(reaches(200))
        #expect(!reaches(300), "asked already")
        end.setScrolling(true)
        #expect(!reaches(400), "the finger let go, the list flies on: one scroll")
        end.setScrolling(false)
        
        end.setScrolling(true)
        #expect(!reaches(300), "back up")
        #expect(reaches(310), "and down again")
        end.setScrolling(false)
        #expect(!reaches(900))
    }
}

struct AppInFrontObserverTests {
    private let notificationCenter = NotificationCenter()
    private let windowManager = WindowManagerMock()
    
    @Test("In front is neither the background nor under the lock's window")
    func lockAndBackground() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let lock = UIWindow(windowScene: scene)
        windowManager.alternateWindow = lock
        defer { lock.isHidden = true }
        var changes = [Bool]()
        // The system's own notifications of the windows, the app's of its state.
        let observer = AppInFrontObserver(windowManager: windowManager, isInBackground: false) { changes.append($0) }
        #expect(observer.isInFront)
        
        lock.isHidden = false
        #expect(changes == [false], "at once, not a turn later")
        lock.isHidden = true
        #expect(changes == [false, true])
        
        let other = UIWindow(windowScene: scene)
        other.isHidden = false
        other.isHidden = true
        #expect(changes == [false, true])
    }
    
    @Test("Back from the background under the lock it is still not in front, until the lock is gone")
    func foregroundUnderTheLock() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let lock = UIWindow(windowScene: scene)
        windowManager.alternateWindow = lock
        defer { lock.isHidden = true }
        var changes = [Bool]()
        let observer = AppInFrontObserver(windowManager: windowManager, isInBackground: false, notificationCenter: notificationCenter) { changes.append($0) }
        
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        lock.isHidden = false
        notificationCenter.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        #expect(changes == [false])
        #expect(!observer.isInFront)
        
        lock.isHidden = true
        notificationCenter.post(name: UIWindow.didBecomeHiddenNotification, object: lock)
        #expect(changes == [false, true])
    }
    
    @Test("Started in the background, before the app has its windows, it isn't in front")
    func startedInTheBackground() {
        let observer = AppInFrontObserver(windowManager: windowManager, isInBackground: true, notificationCenter: notificationCenter) { _ in }
        #expect(!observer.isInFront)
        notificationCenter.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        #expect(observer.isInFront)
    }
}
