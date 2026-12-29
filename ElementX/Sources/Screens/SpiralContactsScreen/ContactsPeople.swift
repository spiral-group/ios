//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): who Contacts shows: the matches under the phone book's names, the people of the direct chats this
// device holds, and the person's own agents. All of it is followed only while Contacts is on the screen.
//

import Combine
import Foundation

final class ContactsPeople {
    /// Somebody found by their number, with the name of the book's entry that has it.
    private struct Found: Equatable {
        let userID: String
        let bookName: String?
    }
    
    /// The profiles read at once while the list scrolls.
    private static let profilesAtOnce = 4
    
    private let clientProxy: ClientProxyProtocol
    private let lookup: ContactsLookupServiceProtocol
    private let agentsStore: AgentsStore?
    private let ownServerName: String
    
    private let listsSubject = CurrentValueSubject<ContactLists, Never>(.init())
    private var cancellables = Set<AnyCancellable>()
    private var isShown = false
    
    private var chats = [String: UserProfile]()
    private var areChatsKnown = false
    private var assistants = [ContactPerson]()
    private var found: [Found]?
    private var matches = [ContactMatch]()
    private var nameReading: Task<Void, Never>?
    /// Of the people the chats don't name.
    private var profiles = [String: UserProfile]()
    private var askedProfiles = Set<String>()
    private var profilesToRead = [String]()
    private var profileReadings = [String: Task<Void, Never>]()
    /// Who isn't a person, by their ID: it never changes.
    private var services = [String: Bool]()
    
    var listsPublisher: CurrentValuePublisher<ContactLists, Never> {
        listsSubject.asCurrentValuePublisher()
    }
    
    init(clientProxy: ClientProxyProtocol, lookup: ContactsLookupServiceProtocol, agentsStore: AgentsStore?) {
        self.clientProxy = clientProxy
        self.lookup = lookup
        self.agentsStore = agentsStore
        ownServerName = SpiralServiceAccount.serverName(of: clientProxy.userID) ?? ""
        
        let rooms = clientProxy.staticRoomSummaryProvider
        rooms.roomListPublisher.combineLatest(rooms.statePublisher)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.readChats() }
            .store(in: &cancellables)
        
        lookup.statePublisher
            .map(\.matches)
            .removeDuplicates()
            .sink { [weak self] in
                guard let self else { return }
                matches = $0
                readNames()
                update()
            }
            .store(in: &cancellables)
        lookup.phoneBookChangesPublisher
            .sink { [weak self] in self?.readNames() }
            .store(in: &cancellables)
        
        agentsStore?.observe { [weak self] in
            self?.readAssistants()
            return self != nil
        }
    }
    
    isolated deinit {
        stop()
    }
    
    func setShown(_ isShown: Bool) {
        guard isShown != self.isShown else { return }
        self.isShown = isShown
        guard isShown else {
            agentsStore?.stopShowing(.spaces, by: self)
            return
        }
        agentsStore?.show(.spaces, by: self)
        readAgain()
        readChats()
        readAssistants()
    }
    
    /// An entry may have been renamed in the Contacts app, and an agent made elsewhere.
    func readAgain() {
        readNames()
        agentsStore?.refresh(.spaces)
    }
    
    /// The person's row is in sight: the picture of somebody without a chat is read, once.
    func seen(_ userID: String) {
        guard chats[userID] == nil, found?.contains(where: { $0.userID == userID }) == true, askedProfiles.insert(userID).inserted else { return }
        profilesToRead.append(userID)
        readProfiles()
    }
    
    /// The account goes from the screen: nothing of it stays here.
    func stop() {
        setShown(false)
        cancellables.removeAll()
        nameReading?.cancel()
        profilesToRead = []
        profileReadings.values.forEach { $0.cancel() }
        profileReadings = [:]
        (chats, profiles, assistants, matches, found, areChatsKnown) = ([:], [:], [], [], nil, false)
        listsSubject.send(.init())
    }
    
    // MARK: - Private
    
    private func readChats() {
        guard isShown else { return }
        let rooms = clientProxy.staticRoomSummaryProvider
        let summaries = rooms.roomListPublisher.value
        let chats = summaries.reduce(into: [String: UserProfile]()) { chats, room in
            guard let person = directPerson(of: room), chats[person.id] == nil else { return }
            chats[person.id] = person
        }
        let areChatsKnown = !summaries.isEmpty || rooms.hasReadRooms
        // The room list changes with every message, its people seldom.
        guard chats != self.chats || areChatsKnown != self.areChatsKnown else { return }
        (self.chats, self.areChatsKnown) = (chats, areChatsKnown)
        update()
    }
    
    /// The other side of a direct chat the person is in. An assistant, also somebody else's, or a service isn't somebody one
    /// chats with. What is direct is the SDK's `is_dm`, which the room list doesn't carry.
    private func directPerson(of room: RoomSummary) -> UserProfile? {
        let people = Int(room.activeMembersCount) - Int(room.activeServiceMembersCount)
        // One is the person alone: the other has left, or deleted their account, and can't be called. 0 is a count not known.
        guard room.isDirect, room.isJoined, !room.isTombstoned, people <= 2, people != 1 else { return nil }
        return room.heroes.first { $0.id != clientProxy.userID && !isService($0.id) }
    }
    
    private func isService(_ userID: String) -> Bool {
        if let isService = services[userID] { return isService }
        let isService = SpiralServiceAccount.isService(userID, ownServerName: ownServerName)
        services[userID] = isService
        return isService
    }
    
    private func readAssistants() {
        guard isShown else { return }
        let cards = agentsStore?.spaces?.cards.values.filter { $0.lifecycleState != "archived" } ?? []
        assistants = cards.map {
            ContactPerson(userID: $0.matrixUserID,
                          name: $0.displayName.isBlank ? nil : $0.displayName,
                          ownName: $0.displayName,
                          avatarURL: $0.avatarMXC.flatMap(URL.init(string:)),
                          kind: $0.isPersonalAssistant ? .assistant : .agent)
        }
        .sortedByName()
        update()
    }
    
    /// Somebody found is shown once the book has given their name, so that no row changes its name before the person's eyes. Until
    /// then `update()` says that they aren't known, never that there is nobody.
    private func readNames() {
        nameReading?.cancel()
        nameReading = nil
        let matches = matches
        guard !matches.isEmpty else {
            found = []
            update()
            return
        }
        guard isShown else { return }
        nameReading = Task { [weak self, lookup] in
            let names = await lookup.names(ofContacts: Set(matches.map(\.contactID)))
            guard !Task.isCancelled, let self else { return }
            found = Dictionary(grouping: matches, by: \.userID).map { userID, matches in
                Found(userID: userID, bookName: matches.compactMap { names[$0.contactID] }.filter { !$0.isBlank }.min())
            }
            nameReading = nil
            update()
        }
    }
    
    private func readProfiles() {
        while profileReadings.count < Self.profilesAtOnce, !profilesToRead.isEmpty {
            let userID = profilesToRead.removeFirst()
            profileReadings[userID] = Task { [weak self, clientProxy] in
                let answer = await clientProxy.profile(for: userID)
                guard !Task.isCancelled, let self else { return }
                profileReadings[userID] = nil
                switch answer {
                case .success(let profile):
                    profiles[userID] = profile
                    update()
                case .failure:
                    // Asked again the next time the row shows.
                    askedProfiles.remove(userID)
                }
                readProfiles()
            }
        }
    }
    
    private func update() {
        // Whoever is no longer matched goes at once, while the names of the rest are read.
        let matchedIDs = Set(matches.map(\.userID))
        var found = found?.filter { matchedIDs.contains($0.userID) }
        // Somebody is matched, and nobody of them has a name yet. Those who have theirs don't go for one who comes.
        if found?.isEmpty == true, !matchedIDs.isEmpty { found = nil }
        let foundIDs = Set(found?.map(\.userID) ?? [])
        let lists = ContactLists(found: found?.map { person(chats[$0.userID] ?? profiles[$0.userID] ?? UserProfile(userID: $0.userID), bookName: $0.bookName) }.sortedByName(),
                                 chats: chats.values.filter { !foundIDs.contains($0.id) }.map { person($0) }.sortedByName(),
                                 assistants: assistants,
                                 areChatsKnown: areChatsKnown)
        guard lists != listsSubject.value else { return }
        listsSubject.send(lists)
    }
    
    private func person(_ profile: UserProfile, bookName: String? = nil) -> ContactPerson {
        let ownName = profile.displayName?.isBlank == false ? profile.displayName : nil
        return ContactPerson(userID: profile.id, name: bookName ?? ownName, ownName: ownName, avatarURL: profile.avatarURL)
    }
}
