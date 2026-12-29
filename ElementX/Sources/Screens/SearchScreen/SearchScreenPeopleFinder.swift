//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

// AGENT-PLATFORM (1.0.5, operator Q15 2026-12-20, concept A): Chats' search lists «People in Spiral» under the chats —
// people from the user directory, by `UserDiscoveryService`'s rules (a bare `@nick` or plain words, people only,
// never yourself), as «+ → Start a conversation» finds them. Design: docs/DESIGNS/chats-people-search-1.0.5.md.

/// A person found in the user directory for the search query.
nonisolated struct SearchScreenPerson: Identifiable, Equatable {
    let profile: UserProfile
    /// The person's direct chat when the room list has one, read live from it (`SearchScreenViewState.directChats`).
    let existingRoomID: String?

    var id: String {
        profile.id
    }

    var title: String {
        profile.displayName ?? handle
    }

    /// The handle as people know it: `@alice` for `@alice:spiral.md`, as there is one server.
    var handle: String {
        let withoutSigil = id.hasPrefix("@") ? String(id.dropFirst()) : id
        return "@" + (withoutSigil.split(separator: ":", maxSplits: 1).first.map(String.init) ?? withoutSigil)
    }
}

/// The people part of the search: the query they are searched for, the latest answer and whether a newer one is coming.
nonisolated struct SearchScreenPeople: Equatable {
    /// The query sent to the user directory; `nil` while the typed query is too short to search for people.
    var query: String?
    /// The directory's latest answer, without yourself.
    var results: [UserProfile] = []
    /// Every chat that matches the query `results` answer, on a loaded page of the chats or not. It comes with them and
    /// not with the typing, so a newer query neither hides nor returns anyone before its own answer.
    var matchingRoomIDs: Set<String> = []
    var isLoading = false
    /// Whether the directory has answered since the query became long enough. Only the first answer gets a placeholder
    /// row: after an answer with nobody in it, nothing comes and goes while typing.
    var hasAnswered = false
    /// Whether a request for the first answer has kept the search waiting past the preloader's delay, so its placeholder
    /// shows. Kept through newer queries until an answer, so typing neither shows nor hides it.
    var isPlaceholderDue = false
    
    /// Whether the directory has answered the current query.
    var isSettled: Bool {
        query != nil && !isLoading
    }
}

/// What the «People in Spiral» section shows under the chats.
nonisolated enum SearchScreenPeopleSection: Equatable {
    /// No section: nothing to search for yet, nobody new found, or the directory couldn't be read.
    case hidden
    /// The header and one quiet placeholder row, under chats, while the search's first answer is late.
    case loading
    case people([SearchScreenPerson])
}

/// What tapping a person leads to.
nonisolated enum SearchScreenPersonSelection: Equatable {
    /// The chat that already exists with them.
    case room(roomID: String)
    /// Nothing yet: confirm the invite to a new direct chat first, as Start chat does.
    case confirmInvite(UserProfile, isUnknown: Bool)
    case failure
}

extension SearchScreenViewState {
    /// The people whose direct chat doesn't match the query: one that does is among the chats, or will be once they page in.
    var peopleSection: SearchScreenPeopleSection {
        guard isSearching, people.query != nil else { return .hidden }

        let people = people.results.compactMap { [matchingRoomIDs = people.matchingRoomIDs] profile -> SearchScreenPerson? in
            let chatIDs = directChats[profile.id] ?? []
            guard matchingRoomIDs.isDisjoint(with: chatIDs) else { return nil }
            return SearchScreenPerson(profile: profile, existingRoomID: chatIDs.first)
        }

        if !people.isEmpty {
            return .people(people)
        }
        // With no chats Element's «No results» stays until people arrive; under chats a placeholder shows only once the
        // first answer is late, so a quick answer with nobody in it shows nothing at all.
        return !rooms.isEmpty && self.people.isLoading && self.people.isPlaceholderDue ? .loading : .hidden
    }

    /// Whether the chats get a «Chats» header: as soon as people may follow them, so it doesn't appear when they do.
    var showsChatsHeader: Bool {
        !rooms.isEmpty && SearchScreenPeopleFinder.directoryQuery(for: bindings.searchQuery) != nil
    }
}

/// Searches the user directory for Chats' search query once typing settles.
@MainActor
final class SearchScreenPeopleFinder {
    /// The fewest characters searched for, not counting a leading `@`.
    static let minimumQueryLength = 2

    private let clientProxy: ClientProxyProtocol
    private let userDiscoveryService: UserDiscoveryServiceProtocol
    private let roomSummaryProvider: RoomSummaryProviderProtocol
    private let startChatScreenHook: StartChatScreenHookProtocol
    private let debounce: Duration
    private let placeholderDelay: Duration
    private let onChange: (SearchScreenPeople) -> Void

    private var people = SearchScreenPeople()
    /// The latest text searched for, as typed.
    private var searchQuery = ""
    private var searchTask: Task<Void, Never>?
    private var matchingChatsTask: Task<Void, Never>?
    private var placeholderTask: Task<Void, Never>?
    /// Whether it's known whose chat each room is. Not yet on a cold start, when an answer may have to wait for it.
    private var areDirectChatsKnown = false
    private var answerWaitingForDirectChats: SearchScreenPeople?

    init(clientProxy: ClientProxyProtocol,
         userDiscoveryService: UserDiscoveryServiceProtocol,
         roomSummaryProvider: RoomSummaryProviderProtocol,
         startChatScreenHook: StartChatScreenHookProtocol,
         debounce: Duration,
         placeholderDelay: Duration,
         onChange: @escaping (SearchScreenPeople) -> Void) {
        self.clientProxy = clientProxy
        self.userDiscoveryService = userDiscoveryService
        self.roomSummaryProvider = roomSummaryProvider
        self.startChatScreenHook = startChatScreenHook
        self.debounce = debounce
        self.placeholderDelay = placeholderDelay
        self.onChange = onChange
    }

    isolated deinit {
        searchTask?.cancel()
        matchingChatsTask?.cancel()
        placeholderTask?.cancel()
    }

    /// The query to send to the directory for what was typed, or `nil` when it is too short.
    static func directoryQuery(for searchQuery: String) -> String? {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchedPart = query.hasPrefix("@") ? query.dropFirst() : Substring(query)
        return searchedPart.count >= minimumQueryLength ? query : nil
    }

    /// Searches for `searchQuery` after the debounce, keeping the people already shown until the answer replaces them.
    func search(_ searchQuery: String) {
        // Compared as typed: a space at the end asks for the same people, but can change which chats match.
        guard searchQuery != self.searchQuery else { return }
        self.searchQuery = searchQuery

        searchTask?.cancel()
        matchingChatsTask?.cancel()
        placeholderTask?.cancel()
        answerWaitingForDirectChats = nil

        guard let query = Self.directoryQuery(for: searchQuery) else {
            update(SearchScreenPeople())
            return
        }

        update(SearchScreenPeople(query: query,
                                  results: people.results,
                                  matchingRoomIDs: people.matchingRoomIDs,
                                  isLoading: true,
                                  hasAnswered: people.hasAnswered,
                                  isPlaceholderDue: people.isPlaceholderDue))

        searchTask = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard let self, !Task.isCancelled else { return }

            // The preloader's delay runs with the request, not the typing: a quick answer shows nothing.
            if !people.hasAnswered, !people.isPlaceholderDue {
                placeholderTask = Task { [weak self, placeholderDelay] in
                    try? await Task.sleep(for: placeholderDelay)
                    guard let self, !Task.isCancelled, people.isLoading else { return }
                    var waiting = people
                    waiting.isPlaceholderDue = true
                    update(waiting)
                }
            }

            let result = await userDiscoveryService.searchProfiles(with: query)
            // A newer query cancelled this one: its answer is dropped.
            guard !Task.isCancelled else { return }

            switch result {
            case .success(let profiles):
                show(profiles.filter { $0.id != clientProxy.userID }, for: query)
            case .failure:
                // Silent: the section goes, the chats stay.
                MXLog.info("People search failed; the section is left out.")
                update(SearchScreenPeople(query: query, hasAnswered: true))
            }
        }
    }

    /// The room list has been read, so a matching chat's person can be told: shows the answer that waited for it.
    func directChatsAreKnown() {
        areDirectChatsKnown = true
        if let answer = answerWaitingForDirectChats {
            answerWaitingForDirectChats = nil
            update(answer)
        }
    }

    /// Whether tapping `person` opens their chat or asks to invite them to a new one.
    func selection(for person: SearchScreenPerson) async -> SearchScreenPersonSelection {
        switch clientProxy.directRoomOrPendingInviteForUserID(person.id) {
        case .success(.some(let roomID)):
            return .room(roomID: roomID)
        case .success(.none):
            // As Start chat: if the identity can't be read, the person counts as unknown.
            let isUnknown = if case .success(let identity) = await clientProxy.userIdentity(for: person.id, fallBackToServer: false) {
                identity == nil
            } else {
                true
            }
            return .confirmInvite(person.profile, isUnknown: isUnknown)
        case .failure:
            return .failure
        }
    }

    /// Starts a direct chat with `user` as Start chat does, returning its room.
    func startDirectChat(with user: UserProfile) async -> Result<String, ClientProxyError> {
        await clientProxy.createRoom(startChatScreenHook.update(.directRoom(userID: user.id)))
    }

    // MARK: - Private

    /// Shows the directory's answer together with the chats that match the same text, so nobody with a chat among them
    /// shows first and goes after. Those chats are read only while there are people to tell apart from them.
    private func show(_ results: [UserProfile], for query: String) {
        guard !results.isEmpty else {
            update(SearchScreenPeople(query: query, hasAnswered: true))
            return
        }

        matchingChatsTask = Task { [weak self, matchingRoomIDs = roomSummaryProvider.matchingRoomIDs(for: searchQuery)] in
            for await roomIDs in matchingRoomIDs {
                guard let self, !Task.isCancelled else { return }
                let answer = SearchScreenPeople(query: query, results: results, matchingRoomIDs: roomIDs, hasAnswered: true)
                // With chats that match but nobody known for them yet, the search goes on as if still unanswered.
                if areDirectChatsKnown || roomIDs.isEmpty {
                    answerWaitingForDirectChats = nil
                    update(answer)
                } else {
                    answerWaitingForDirectChats = answer
                    dropKeptPeople()
                }
            }
        }
    }

    /// Drops the people kept from an older query while the answer to this one waits: one of them may have a chat that
    /// this query matches, and would stay beside it as if they had none.
    private func dropKeptPeople() {
        guard !people.results.isEmpty else { return }
        var waiting = people
        waiting.results = []
        waiting.matchingRoomIDs = []
        update(waiting)
    }

    private func update(_ people: SearchScreenPeople) {
        if !people.isLoading {
            placeholderTask?.cancel()
        }
        self.people = people
        onChange(people)
    }
}
