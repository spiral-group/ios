//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, operator Q15 2026-12-20): «People in Spiral» under the chats in Chats' search.
//

import Combine
@testable import Spiral
import Testing

@MainActor
struct SearchScreenPeopleTests {
    let clientProxy = ClientProxyMock(.init(userID: "@me:spiral.md"))
    let userDiscoveryService = UserDiscoveryServiceMock()
    let userIndicatorController = UserIndicatorControllerMock()
    /// The client's whole room list, where direct chats are found.
    let directChatList = CurrentValueSubject<[RoomSummary], Never>([])

    static let olenaKoval = UserProfile(userID: "@olena.k:spiral.md", displayName: "Olena Koval")
    static let olenaMelnyk = UserProfile(userID: "@olena.m:spiral.md", displayName: "Olena Melnyk")
    /// A chat «olena» finds by its name.
    static let trip = RoomSummary.mock(id: "!trip", name: "Olena, Ihor and 3 others")

    init() {
        userDiscoveryService.searchProfilesWithReturnValue = .success([Self.olenaKoval, Self.olenaMelnyk])
    }

    // MARK: - The section

    @Test
    func peopleAppearUnderTheChats() async throws {
        let viewModel = makeViewModel(rooms: [.mock(id: "!trip", name: "Olena, Ihor and 3 others")])

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 2 }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaKoval.id, Self.olenaMelnyk.id])
        #expect(viewModel.context.viewState.rooms.map(\.id) == ["!trip"])
        #expect(viewModel.context.viewState.showsChatsHeader)
        #expect(userDiscoveryService.searchProfilesWithReceivedSearchQuery == "olena")
    }

    @Test
    func aPersonWhoseChatIsShownIsLeftOut() async throws {
        let viewModel = makeViewModel(rooms: [.mock(id: "!koval", name: "Olena Koval", isDirect: true)],
                                      directRooms: [Self.olenaKoval.id: "!koval"])

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { !$0.results.isEmpty }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])
    }

    @Test
    func aPersonWhoseChatIsNotShownSaysThereIsOne() async throws {
        // A handle matches the person, but the room filter doesn't match handles, so their chat isn't among the results.
        let viewModel = makeViewModel(rooms: [.mock(id: "!koval", name: "Olena Koval", isDirect: true)],
                                      directRooms: [Self.olenaKoval.id: "!koval"])

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 2 }
        viewModel.context.searchQuery = "@olena"
        try await deferred.fulfill()

        let people = viewModel.context.viewState.peopleSection.people
        #expect(people.map(\.existingRoomID) == ["!koval", nil])
        #expect(viewModel.context.viewState.rooms.isEmpty)
        #expect(!viewModel.context.viewState.showsChatsHeader)
    }

    @Test
    func aPersonWhoseChatIsOnALaterPageNeverShows() async throws {
        let viewModel = makeViewModel(rooms: [Self.trip],
                                      laterRooms: [.mock(id: "!koval", name: "Olena Koval", isDirect: true)],
                                      directRooms: [Self.olenaKoval.id: "!koval"])

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.isSettled }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.rooms.map(\.id) == ["!trip"])
        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])
    }

    @Test
    func nobodyShowsUntilTheMatchingChatsAreRead() async throws {
        let (matchingRoomIDs, continuation) = AsyncStream<Set<String>>.makeStream()
        let roomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([Self.trip])))
        roomSummaryProvider.matchingRoomIDsForClosure = { _ in matchingRoomIDs }
        let viewModel = makeViewModel(directRooms: [Self.olenaKoval.id: "!koval"], roomSummaryProvider: roomSummaryProvider)

        // The directory has answered, and the chats are asked for: it still counts as loading, so the placeholder comes.
        let deferredLoading = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0 == .loading }
        viewModel.context.searchQuery = "olena"
        try await waitFor { roomSummaryProvider.matchingRoomIDsForCallsCount == 1 }
        try await deferredLoading.fulfill()
        #expect(viewModel.context.viewState.people.isLoading)

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.isSettled }
        continuation.yield(["!trip", "!koval"])
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])
    }

    @Test
    func onAColdStartNobodyShowsUntilTheRoomListIsRead() async throws {
        let matchingChats = MatchingChats()
        let staticRooms = makeUnreadStaticRooms()
        let viewModel = makeViewModel(roomSummaryProvider: makeRooms([Self.trip], matching: matchingChats), staticRooms: staticRooms)

        let deferredLoading = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0 == .loading }
        viewModel.context.searchQuery = "olena"
        try await hold(["!koval"], from: matchingChats, in: viewModel)
        try await deferredLoading.fulfill()

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.isSettled }
        read(staticRooms, [Self.directChat(userID: Self.olenaKoval.id, roomID: "!koval")])
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])
    }

    @Test
    func aRoomListReadWithNoRoomsHoldsNobodyBack() async throws {
        let matchingChats = MatchingChats()
        let staticRooms = makeUnreadStaticRooms()
        let viewModel = makeViewModel(roomSummaryProvider: makeRooms([Self.trip], matching: matchingChats), staticRooms: staticRooms)

        viewModel.context.searchQuery = "olena"
        try await hold(["!trip"], from: matchingChats, in: viewModel)

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 2 }
        read(staticRooms, [])
        try await deferred.fulfill()
    }

    @Test
    func aHeldAnswerGoesWithItsQuery() async throws {
        userDiscoveryService.searchProfilesWithClosure = { query in
            if query != "olena" {
                // The next query is never answered.
                try? await Task.sleep(for: .seconds(3600))
            }
            return .success([Self.olenaKoval, Self.olenaMelnyk])
        }
        let matchingChats = MatchingChats()
        let staticRooms = makeUnreadStaticRooms()
        let viewModel = makeViewModel(roomSummaryProvider: makeRooms([Self.trip], matching: matchingChats), staticRooms: staticRooms)

        viewModel.context.searchQuery = "olena"
        try await hold(["!koval"], from: matchingChats, in: viewModel)

        let deferredQuery = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "olena k" }
        viewModel.context.searchQuery = "olena k"
        try await deferredQuery.fulfill()

        let deferredChats = deferFulfillment(viewModel.context.observe(\.viewState.directChats)) { !$0.isEmpty }
        read(staticRooms, [Self.directChat(userID: Self.olenaKoval.id, roomID: "!koval")])
        try await deferredChats.fulfill()
        #expect(viewModel.context.viewState.people.query == "olena k")
        #expect(viewModel.context.viewState.people.isLoading)
        #expect(viewModel.context.viewState.people.results.isEmpty)
    }

    @Test
    func aHeldAnswerShowsOnceNoChatMatches() async throws {
        let matchingChats = MatchingChats()
        let viewModel = makeViewModel(roomSummaryProvider: makeRooms([Self.trip], matching: matchingChats), staticRooms: makeUnreadStaticRooms())

        viewModel.context.searchQuery = "olena"
        try await hold(["!trip"], from: matchingChats, in: viewModel)

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 2 }
        matchingChats.send([])
        try await deferred.fulfill()
    }

    @Test
    func aHeldAnswerTakesTheLatestMatchingChats() async throws {
        let matchingChats = MatchingChats()
        let staticRooms = makeUnreadStaticRooms()
        let viewModel = makeViewModel(roomSummaryProvider: makeRooms([Self.trip], matching: matchingChats), staticRooms: staticRooms)

        viewModel.context.searchQuery = "olena"
        try await hold(["!koval"], from: matchingChats, in: viewModel)
        try await hold(["!melnyk"], from: matchingChats, in: viewModel)

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.isSettled }
        read(staticRooms, [Self.directChat(userID: Self.olenaKoval.id, roomID: "!koval"),
                           Self.directChat(userID: Self.olenaMelnyk.id, roomID: "!melnyk")])
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaKoval.id])
    }

    @Test
    func aHeldAnswerDropsThePeopleKeptFromTheOlderQuery() async throws {
        let matchingChats = MatchingChats()
        let staticRooms = makeUnreadStaticRooms()
        let roomSummaryProvider = makeRooms([Self.trip], matching: matchingChats)
        let viewModel = makeViewModel(roomSummaryProvider: roomSummaryProvider, staticRooms: staticRooms)

        // A handle matches no chat, so the people show at once, as new.
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 2 }
        viewModel.context.searchQuery = "@olena"
        matchingChats.send([])
        try await deferred.fulfill()

        // Without the «@» her chat matches: she doesn't stay beside it as someone new.
        let nextMatchingChats = MatchingChats()
        roomSummaryProvider.matchingRoomIDsForClosure = { _ in nextMatchingChats.makeStream() }
        viewModel.context.searchQuery = "olena"
        try await hold(["!koval"], from: nextMatchingChats, in: viewModel)
        #expect(viewModel.context.viewState.peopleSection.people.isEmpty)

        let deferredSettled = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.isSettled }
        read(staticRooms, [Self.directChat(userID: Self.olenaKoval.id, roomID: "!koval")])
        try await deferredSettled.fulfill()
        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])
    }

    @Test
    func withNoMatchingChatsPeopleDontWaitForTheRoomList() async throws {
        let viewModel = makeViewModel(staticRooms: RoomSummaryProviderMock(.init(state: .loading)))

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 2 }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()
    }

    @Test
    func aPersonShowsOnceWhicheverOfTheirChatsMatches() async throws {
        let viewModel = makeViewModel(rooms: [.mock(id: "!koval", name: "Olena Koval", isDirect: true)],
                                      directRooms: [Self.olenaKoval.id: "!renamed"],
                                      invites: [Self.directChat(userID: Self.olenaKoval.id, roomID: "!koval")])

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { !$0.results.isEmpty }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])
    }

    @Test
    func typingBringsNobodyBeforeTheNextAnswer() async throws {
        let nextAnswer = AsyncStream<Void>.makeStream()
        userDiscoveryService.searchProfilesWithClosure = { query in
            guard query != "olena" else { return .success([Self.olenaKoval, Self.olenaMelnyk]) }
            for await _ in nextAnswer.stream {
                break
            }
            return .success([])
        }
        let viewModel = makeViewModel(rooms: [.mock(id: "!koval", name: "Olena Koval", isDirect: true)],
                                      directRooms: [Self.olenaKoval.id: "!koval"])

        var deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "olena" && $0.isSettled }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])

        // Her chat leaves the results with the next key, while the people shown still answer the last one.
        let deferredRooms = deferFulfillment(viewModel.context.observe(\.viewState.rooms)) { $0.isEmpty }
        viewModel.context.searchQuery = "olenax"
        try await deferredRooms.fulfill()
        try await waitFor { userDiscoveryService.searchProfilesWithCallsCount == 2 }
        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])

        deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "olenax" && $0.isSettled }
        nextAnswer.continuation.yield()
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.peopleSection == .hidden)
    }

    @Test
    func aSpaceThatDropsAChatShowsItsPerson() async throws {
        let viewModel = makeViewModel(rooms: [.mock(id: "!koval", name: "Olena", isDirect: true)],
                                      directRooms: [Self.olenaKoval.id: "!koval"])

        var deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 1 }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()

        // The chats are matched as typed, so «Olena» isn't among them any more; the people searched for are the same.
        deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 2 }
        viewModel.context.searchQuery = "olena "
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.peopleSection.people.map(\.existingRoomID) == ["!koval", nil])
        #expect(viewModel.context.viewState.rooms.isEmpty)
    }

    @Test
    func closingTheSearchStopsReadingTheMatchingChats() async throws {
        let (released, releasedContinuation) = AsyncStream<Void>.makeStream()
        let roomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([])))
        roomSummaryProvider.matchingRoomIDsForClosure = { _ in
            AsyncStream { continuation in
                continuation.onTermination = { _ in releasedContinuation.yield() }
                continuation.yield([])
            }
        }
        let viewModel = makeViewModel(roomSummaryProvider: roomSummaryProvider)
        viewModel.context.isSearchPresented = true

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 2 }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()

        let deferredRelease = deferFulfillment(released) { _ in true }
        viewModel.context.isSearchPresented = false
        try await deferredRelease.fulfill()

        #expect(roomSummaryProvider.matchingRoomIDsForReceivedInvocations == ["olena"])
    }

    @Test
    func yourselfIsLeftOut() async throws {
        userDiscoveryService.searchProfilesWithReturnValue = .success([UserProfile(userID: "@me:spiral.md", displayName: "Me"), Self.olenaMelnyk])
        let viewModel = makeViewModel()

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { !$0.results.isEmpty }
        viewModel.context.searchQuery = "me"
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])
    }

    @Test(arguments: ["", "o", "@o", " o ", "@"])
    func aQueryTooShortSearchesNobody(query: String) async throws {
        let viewModel = makeViewModel(debounce: .zero)

        viewModel.context.searchQuery = query
        try await Task.sleep(for: .milliseconds(200))

        #expect(!userDiscoveryService.searchProfilesWithCalled)
        #expect(viewModel.context.viewState.peopleSection == .hidden)
    }

    @Test
    func twoCharactersAfterTheSigilSearch() {
        #expect(SearchScreenPeopleFinder.directoryQuery(for: "ol") == "ol")
        #expect(SearchScreenPeopleFinder.directoryQuery(for: "@ol") == "@ol")
        #expect(SearchScreenPeopleFinder.directoryQuery(for: "  olena ") == "olena")
        #expect(SearchScreenPeopleFinder.directoryQuery(for: "@o") == nil)
    }

    @Test
    func typingIsDebounced() async throws {
        let viewModel = makeViewModel(debounce: .milliseconds(500))

        // The first query is still waiting out the debounce when the next one replaces it.
        let deferredLoading = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "ol" && $0.isLoading }
        viewModel.context.searchQuery = "ol"
        try await deferredLoading.fulfill()

        let deferredPeople = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "olena" && !$0.isLoading }
        viewModel.context.searchQuery = "olena"
        try await deferredPeople.fulfill()

        #expect(userDiscoveryService.searchProfilesWithCallsCount == 1)
        #expect(userDiscoveryService.searchProfilesWithReceivedInvocations == ["olena"])
    }

    @Test
    func theSectionHoldsOneLoadingRowUntilTheAnswer() async throws {
        let answer = AsyncStream<Void>.makeStream()
        userDiscoveryService.searchProfilesWithClosure = { _ in
            for await _ in answer.stream {
                break
            }
            return .success([Self.olenaMelnyk])
        }
        let viewModel = makeViewModel(rooms: [.mock(id: "!trip", name: "Olena, Ihor and 3 others")])

        let deferredLoading = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0 == .loading }
        viewModel.context.searchQuery = "olena"
        try await deferredLoading.fulfill()

        let deferredPeople = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 1 }
        answer.continuation.yield()
        try await deferredPeople.fulfill()
    }

    @Test
    func aFailedSearchLeavesTheSectionOutAndTheChatsIn() async throws {
        userDiscoveryService.searchProfilesWithReturnValue = .failure(.failedSearchingUsers)
        let viewModel = makeViewModel(rooms: [.mock(id: "!trip", name: "Olena, Ihor and 3 others")])

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "olena" && !$0.isLoading }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.peopleSection == .hidden)
        #expect(viewModel.context.viewState.rooms.map(\.id) == ["!trip"])
        #expect(!userIndicatorController.submitIndicatorDelayCalled)
    }

    @Test
    func clearingTheQueryClearsThePeople() async throws {
        let viewModel = makeViewModel()

        var deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { !$0.results.isEmpty }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()

        deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0 == SearchScreenPeople() }
        viewModel.context.searchQuery = "o"
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.peopleSection == .hidden)
    }

    @Test
    func typingAfterAnAnswerWithNobodyChangesNothing() async throws {
        userDiscoveryService.searchProfilesWithReturnValue = .success([])
        let viewModel = makeViewModel(rooms: [.mock(id: "!trip", name: "Olena, Ihor and 3 others")])

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "olenx" && !$0.isLoading }
        viewModel.context.searchQuery = "olenx"
        try await deferred.fulfill()

        // The next query is on its way: the section neither comes nor goes while it is.
        let deferredFlicker = deferFailure(viewModel.context.observe(\.viewState.peopleSection), timeout: .milliseconds(300)) { $0 != .hidden }
        viewModel.context.searchQuery = "olenxa"
        try await deferredFlicker.fulfill()

        #expect(viewModel.context.viewState.people.query == "olenxa")
        #expect(userDiscoveryService.searchProfilesWithCallsCount == 2)
    }

    @Test
    func withNoChatsNoResultsStaysUntilPeopleArrive() async throws {
        let answer = AsyncStream<Void>.makeStream()
        userDiscoveryService.searchProfilesWithClosure = { _ in
            for await _ in answer.stream {
                break
            }
            return .success([Self.olenaMelnyk])
        }
        let viewModel = makeViewModel()

        // Element's «No results» isn't swapped for a placeholder while the directory is asked.
        let deferredNothing = deferFailure(viewModel.context.observe(\.viewState.peopleSection), timeout: .milliseconds(300)) { $0 != .hidden }
        viewModel.context.searchQuery = "olena"
        try await deferredNothing.fulfill()
        #expect(viewModel.context.viewState.people.isLoading)

        let deferredPeople = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 1 }
        answer.continuation.yield()
        try await deferredPeople.fulfill()
    }

    @Test
    func thePlaceholderWaitsOutTheDebounceAndThePreloadersDelay() async throws {
        let answer = AsyncStream<Void>.makeStream()
        userDiscoveryService.searchProfilesWithClosure = { _ in
            for await _ in answer.stream {
                break
            }
            return .success([])
        }
        let viewModel = makeViewModel(rooms: [Self.trip], debounce: .milliseconds(300), placeholderDelay: .milliseconds(200))

        // The delay runs from the request, after the debounce: nothing shows at 200 ms, nor at 400.
        let deferredEarly = deferFailure(viewModel.context.observe(\.viewState.peopleSection), timeout: .milliseconds(400)) { $0 != .hidden }
        viewModel.context.searchQuery = "olena"
        try await deferredEarly.fulfill()

        let deferredLoading = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0 == .loading }
        try await deferredLoading.fulfill()

        let deferredNobody = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0 == .hidden }
        answer.continuation.yield()
        try await deferredNobody.fulfill()
    }

    @Test
    func aQuickAnswerAfterTheDebounceShowsNothing() async throws {
        userDiscoveryService.searchProfilesWithReturnValue = .success([])
        let viewModel = makeViewModel(rooms: [Self.trip], debounce: .milliseconds(300), placeholderDelay: .milliseconds(200))

        let deferredQuiet = deferFailure(viewModel.context.observe(\.viewState.peopleSection), timeout: .milliseconds(800)) { $0 != .hidden }
        viewModel.context.searchQuery = "olena"
        try await deferredQuiet.fulfill()

        #expect(viewModel.context.viewState.people.isSettled)
    }

    @Test
    func typingBeforeTheFirstAnswerDoesntTogglePlaceholder() async throws {
        let answer = AsyncStream<Void>.makeStream()
        userDiscoveryService.searchProfilesWithClosure = { _ in
            for await _ in answer.stream {
                break
            }
            return .success([])
        }
        let viewModel = makeViewModel(rooms: [Self.trip], debounce: .seconds(1), placeholderDelay: .milliseconds(100))

        // Typed faster than the debounce: nothing shows, though each key is past the preloader's delay.
        let deferredQuiet = deferFailure(viewModel.context.observe(\.viewState.peopleSection), timeout: .milliseconds(500)) { $0 != .hidden }
        viewModel.context.searchQuery = "ol"
        try await Task.sleep(for: .milliseconds(150))
        viewModel.context.searchQuery = "ole"
        try await Task.sleep(for: .milliseconds(150))
        viewModel.context.searchQuery = "olen"
        try await deferredQuiet.fulfill()

        let deferredLoading = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0 == .loading }
        try await deferredLoading.fulfill()

        // Once it shows, more typing keeps it until an answer.
        let deferredSteady = deferFailure(viewModel.context.observe(\.viewState.peopleSection), timeout: .milliseconds(500)) { $0 != .loading }
        viewModel.context.searchQuery = "olena"
        try await Task.sleep(for: .milliseconds(50))
        viewModel.context.searchQuery = "olena, i"
        try await deferredSteady.fulfill()

        let deferredNobody = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0 == .hidden }
        answer.continuation.yield()
        try await deferredNobody.fulfill()
    }

    @Test
    func aDirectInviteAmongTheChatsLeavesItsPersonOut() async throws {
        let inviter = RoomMemberProxyMock(with: .init(userID: Self.olenaKoval.id, displayName: "Olena Koval", membership: .join))
        let invite = RoomSummary.mock(id: "!invite", name: "Olena Koval", joinRequestType: .invite(inviter: inviter),
                                      isDirect: true, isJoined: false, membership: .invited)
        let viewModel = makeViewModel(rooms: [invite], invites: [invite])

        var deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { !$0.results.isEmpty }
        viewModel.context.searchQuery = "olena"
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.peopleSection.people.map(\.id) == [Self.olenaMelnyk.id])

        // Matched by handle, the invite isn't among the chats: the person says there is one.
        deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "@olena" && !$0.isLoading }
        viewModel.context.searchQuery = "@olena"
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.peopleSection.people.map(\.existingRoomID) == ["!invite", nil])
    }

    @Test
    func anAnswerToAnOlderQueryIsDropped() async throws {
        let olderAnswer = AsyncStream<Void>.makeStream()
        userDiscoveryService.searchProfilesWithClosure = { query in
            guard query == "olena" else { return .success([Self.olenaMelnyk]) }
            // Not cancelled with the search: the answer comes after the query moved on.
            await Task {
                for await _ in olderAnswer.stream {
                    break
                }
            }.value
            return .success([Self.olenaKoval])
        }
        let viewModel = makeViewModel(debounce: .zero)

        viewModel.context.searchQuery = "olena"
        try await waitFor { userDiscoveryService.searchProfilesWithCallsCount == 1 }

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "olena m" && !$0.isLoading }
        viewModel.context.searchQuery = "olena m"
        try await deferred.fulfill()

        let deferredLate = deferFailure(viewModel.context.observe(\.viewState.people), timeout: .milliseconds(300)) { $0.results.contains(Self.olenaKoval) }
        olderAnswer.continuation.yield()
        try await deferredLate.fulfill()

        #expect(viewModel.context.viewState.people.results == [Self.olenaMelnyk])
    }

    @Test
    func theMessagesTabSearchesNobody() async throws {
        let viewModel = makeViewModel(debounce: .zero, searchMode: .messages)

        viewModel.context.searchQuery = "olena"
        try await Task.sleep(for: .milliseconds(200))
        #expect(!userDiscoveryService.searchProfilesWithCalled)

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.people)) { $0.query == "olena" && !$0.isLoading }
        viewModel.context.searchMode = .rooms
        try await deferred.fulfill()

        #expect(userDiscoveryService.searchProfilesWithReceivedInvocations == ["olena"])
    }

    @Test
    func aChatMadeWhileTheResultsAreOpenShows() async throws {
        let viewModel = makeViewModel()

        var deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.count == 2 }
        viewModel.context.searchQuery = "@olena"
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.peopleSection.people.map(\.existingRoomID) == [nil, nil])

        deferred = deferFulfillment(viewModel.context.observe(\.viewState.peopleSection)) { $0.people.last?.existingRoomID == "!melnyk" }
        directChatList.send([Self.directChat(userID: Self.olenaMelnyk.id, roomID: "!melnyk")])
        try await deferred.fulfill()

        #expect(userDiscoveryService.searchProfilesWithCallsCount == 1)
    }

    // MARK: - Tapping a person

    @Test
    func tappingAPersonWithAChatOpensIt() async throws {
        let viewModel = makeViewModel(directRooms: [Self.olenaKoval.id: "!koval"])

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .presentRoom(roomID: "!koval", eventID: nil) = action { true } else { false }
        }
        viewModel.context.send(viewAction: .selectPerson(SearchScreenPerson(profile: Self.olenaKoval, existingRoomID: "!koval")))
        try await deferred.fulfill()

        #expect(clientProxy.createRoomCallsCount == 0)
    }

    @Test
    func tappingANewPersonAsksToInviteThem() async throws {
        let viewModel = makeViewModel()

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.personToInvite?.id)) { $0 == Self.olenaMelnyk.id }
        viewModel.context.send(viewAction: .selectPerson(SearchScreenPerson(profile: Self.olenaMelnyk, existingRoomID: nil)))
        try await deferred.fulfill()

        #expect(clientProxy.createRoomCallsCount == 0)
    }

    @Test
    func confirmingTheInviteStartsAndOpensTheChat() async throws {
        clientProxy.createRoomReturnValue = .success("!new")
        let viewModel = makeViewModel()

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .presentRoom(roomID: "!new", eventID: nil) = action { true } else { false }
        }
        viewModel.context.send(viewAction: .startDirectChat(Self.olenaMelnyk))
        try await deferred.fulfill()

        #expect(clientProxy.createRoomCallsCount == 1)
    }

    @Test
    func aChatThatCannotStartSaysSo() async throws {
        clientProxy.createRoomReturnValue = .failure(.sdkError(SearchScreenPeopleTestsError.failed))
        let submitted = PassthroughSubject<String, Never>()
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in submitted.send(indicator.title) }
        let viewModel = makeViewModel()

        let deferred = deferFulfillment(submitted) { $0 == L10n.screenStartChatErrorStartingChat }
        viewModel.context.send(viewAction: .startDirectChat(Self.olenaMelnyk))
        try await deferred.fulfill()
    }

    // MARK: - Helpers

    private func waitFor(attempts: Int = 200, _ condition: () -> Bool) async throws {
        for _ in 0..<attempts where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    /// The client's room list on a cold start, before it's read.
    private func makeUnreadStaticRooms() -> RoomSummaryProviderMock {
        let staticRooms = RoomSummaryProviderMock(.init(state: .loading))
        staticRooms.roomListPublisher = directChatList.asCurrentValuePublisher()
        return staticRooms
    }

    private func read(_ staticRooms: RoomSummaryProviderMock, _ rooms: [RoomSummary]) {
        staticRooms.hasReadRooms = true
        directChatList.send(rooms)
    }

    private func makeRooms(_ rooms: [RoomSummary], matching matchingChats: MatchingChats) -> RoomSummaryProviderMock {
        let roomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded(rooms)))
        roomSummaryProvider.matchingRoomIDsForClosure = { _ in matchingChats.makeStream() }
        return roomSummaryProvider
    }

    /// Sends the matching chats and checks that the answer is held for them: dealt with, and still loading with nobody.
    private func hold(_ roomIDs: Set<String>, from matchingChats: MatchingChats, in viewModel: SearchScreenViewModel) async throws {
        matchingChats.send(roomIDs)
        try await waitFor { matchingChats.dealtWithCount == matchingChats.sentCount }
        #expect(viewModel.context.viewState.people.isLoading)
        #expect(viewModel.context.viewState.people.results.isEmpty)
    }

    /// A search over `rooms`, with `laterRooms` on pages not loaded, where `directRooms` are the direct chats the client
    /// knows, by the other person's user ID.
    private func makeViewModel(rooms: [RoomSummary] = [],
                               laterRooms: [RoomSummary] = [],
                               directRooms: [String: String] = [:],
                               invites: [RoomSummary] = [],
                               roomSummaryProvider: RoomSummaryProviderMock? = nil,
                               staticRooms: RoomSummaryProviderMock? = nil,
                               debounce: Duration = .milliseconds(10),
                               placeholderDelay: Duration = .milliseconds(10),
                               searchMode: SearchScreenMode = .rooms) -> SearchScreenViewModel {
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { .success(directRooms[$0]) }
        directChatList.send(directRooms.map { Self.directChat(userID: $0.key, roomID: $0.value) } + invites)
        let readStaticRooms = RoomSummaryProviderMock(.init(state: .loaded([])))
        readStaticRooms.roomListPublisher = directChatList.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = staticRooms ?? readStaticRooms
        let loadedRooms = RoomSummaryProviderMock(.init(state: .loaded(rooms)))
        loadedRooms.matchingRoomIDsForClosure = RoomSummaryProviderMock(.init(state: .loaded(rooms + laterRooms))).matchingRoomIDsForClosure
        return SearchScreenViewModel(roomSummaryProvider: roomSummaryProvider ?? loadedRooms,
                                     userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                     userIndicatorController: userIndicatorController,
                                     initialSearchMode: searchMode,
                                     userDiscoveryService: userDiscoveryService,
                                     peopleSearchDebounce: debounce,
                                     peoplePlaceholderDelay: placeholderDelay)
    }
}

private extension SearchScreenPeopleTests {
    /// A direct chat with `userID` in the client's room list.
    static func directChat(userID: String, roomID: String) -> RoomSummary {
        .mock(id: roomID, name: userID, isDirect: true, heroes: [UserProfile(userID: userID)])
    }
}

/// The chats a query matches, sent by the test.
@MainActor
private final class MatchingChats {
    private let values: AsyncStream<Set<String>>
    private let continuation: AsyncStream<Set<String>>.Continuation
    private(set) var sentCount = 0
    /// How many of those sent the reader is done with: it asks for another only then.
    private(set) var dealtWithCount = -1

    init() {
        (values, continuation) = AsyncStream.makeStream()
    }

    func makeStream() -> AsyncStream<Set<String>> {
        AsyncStream { await self.next() }
    }

    func send(_ roomIDs: Set<String>) {
        sentCount += 1
        continuation.yield(roomIDs)
    }

    private func next() async -> Set<String>? {
        dealtWithCount += 1
        for await roomIDs in values {
            return roomIDs
        }
        return nil
    }
}

private enum SearchScreenPeopleTestsError: Error {
    case failed
}

private extension SearchScreenPeopleSection {
    var people: [SearchScreenPerson] {
        if case .people(let people) = self { people } else { [] }
    }
}
