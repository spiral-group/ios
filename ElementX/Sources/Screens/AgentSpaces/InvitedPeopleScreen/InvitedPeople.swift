//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): who came by a link without a limit. The invite screen's faces and the page of everyone show this
// one list, so that they can't differ: read a page at a time, in the server's order.
//

import Combine
import Foundation

nonisolated struct InvitedPerson: Identifiable, Hashable {
    /// Without a name or a picture until the homeserver has given them.
    var profile: UserProfile
    let joinedAt: Date
    
    var id: String {
        profile.id
    }
    
    var name: String? {
        profile.displayName?.isBlank == false ? profile.displayName : nil
    }
    
    /// `@olena` until the name is there, as in Contacts.
    var title: String {
        name ?? "@" + id.drop { $0 == "@" }.prefix { $0 != ":" }
    }
    
    /// The day they came: «Today», «Yesterday», then «24 December», with the year only if it's another one. By the calendar of
    /// where the phone is; a server's clock ahead of the phone's makes nobody come tomorrow.
    func day(now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        guard joinedAt < yesterday else {
            // The words come from a formatter that reads the clock, so it is given the clock's own day.
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = locale
            formatter.dateStyle = .long
            formatter.doesRelativeDateFormatting = true
            return formatter.string(from: calendar.date(byAdding: .day, value: joinedAt < today ? -1 : 0, to: .now) ?? .now)
        }
        let day = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
        return joinedAt.formatted(calendar.isDate(joinedAt, equalTo: now, toGranularity: .year) ? day : day.year())
    }
}

final class InvitedPeople {
    nonisolated struct State: Equatable {
        var people = [InvitedPerson]()
        /// How many came, by the server's count.
        var total = 0
        /// A page has come, so that nobody is nobody.
        var isRead = false
        var hasMore = true
        var isLoading = false
        /// The last page failed. It holds until one comes, so that Retry keeps its place while it works.
        var hasFailed = false
        
        /// Nothing is known yet.
        var isWaiting: Bool {
            !isRead && !hasFailed
        }
    }
    
    /// The profiles read at once while the list scrolls.
    static let profilesAtOnce = 4
    /// A page is asked for when somebody this close to the end shows.
    static let nextPageDistance = 10
    
    private let service: AgentPlatformServiceProtocol
    private let clientProxy: ClientProxyProtocol
    
    private let stateSubject = CurrentValueSubject<State, Never>(.init())
    var statePublisher: CurrentValuePublisher<State, Never> {
        stateSubject.asCurrentValuePublisher()
    }
    
    /// Where each person stands: they never move, as pages only add to the end.
    private var positions = [String: Int]()
    private var cursor: String?
    private var pageReading: Task<Void, Never>?
    
    /// The faces of the invite screen, and the rows of the page of everyone that are on the screen now.
    private var faces = [String]()
    private var rows = Set<String>()
    
    private var askedProfiles = Set<String>()
    private var failedProfiles = Set<String>()
    /// How many times a page came after one that failed: whoever's name failed before that gets one more try.
    private var recoveries = 0
    private var profilesToRead = [String]()
    private var profileReadings = [String: Task<Void, Never>]()
    
    init(service: AgentPlatformServiceProtocol, clientProxy: ClientProxyProtocol) {
        self.service = service
        self.clientProxy = clientProxy
    }
    
    isolated deinit {
        pageReading?.cancel()
        profileReadings.values.forEach { $0.cancel() }
    }
    
    /// Reads the next page, the first one too, and the one that failed again. One at a time: while one is out this does nothing.
    func loadMore() {
        guard pageReading == nil, stateSubject.value.hasMore else { return }
        stateSubject.value.isLoading = true
        readPage(askedCursors: [])
    }
    
    /// These are the faces of the invite screen. To be called when they change, not on every state.
    func showFaces(_ userIDs: [String]) {
        faces = userIDs
        seen(userIDs)
    }
    
    /// A row of the list shows. Near the end the next page is read; after a failure only `loadMore()` asks for it.
    func appeared(_ userID: String) {
        rows.insert(userID)
        seen([userID])
        let state = stateSubject.value
        guard let position = positions[userID], position >= state.people.count - Self.nextPageDistance, !state.hasFailed else { return }
        loadMore()
    }
    
    func disappeared(_ userID: String) {
        rows.remove(userID)
    }
    
    // MARK: - Private
    
    /// These people are on the screen: their names and pictures are read, each once.
    private func seen(_ userIDs: [String]) {
        // Read from the end: whoever showed last is still in sight, the first of them first.
        profilesToRead += userIDs.reversed().filter { positions[$0] != nil && askedProfiles.insert($0).inserted }
        readProfiles()
    }
    
    /// The network is back: the names that failed are read once more for whoever is on the screen, who won't show again to
    /// ask for them.
    private func recover() {
        recoveries += 1
        let shown = faces + stateSubject.value.people.map(\.id).filter { rows.contains($0) && !faces.contains($0) }
        seen(shown.filter(failedProfiles.contains))
    }
    
    private func readPage(askedCursors: Set<String>) {
        let asked = cursor
        let askedCursors = asked.map { askedCursors.union([$0]) } ?? askedCursors
        pageReading = Task { [weak self, service] in
            let answer = await service.fetchInviteJoinedPage(after: asked)
            guard !Task.isCancelled, let self else { return }
            pageReading = nil
            switch answer {
            case .success(let page) where page.nextCursor.map(askedCursors.contains) != true:
                let hadPeople = stateSubject.value.people.count
                let hadFailed = stateSubject.value.hasFailed
                add(page)
                if hadFailed { recover() }
                // A page of people who are here already shows nothing: the one after it is read at once.
                if stateSubject.value.hasMore, stateSubject.value.people.count == hadPeople {
                    readPage(askedCursors: askedCursors)
                } else {
                    stateSubject.value.isLoading = false
                }
            case .success:
                MXLog.error("The page of who joined leads back to itself")
                fail()
            case .failure(let error):
                MXLog.error("Failed loading who joined through the invite link: \(error)")
                fail()
            }
        }
    }
    
    private func add(_ page: InviteJoinedPage) {
        var state = stateSubject.value
        for entry in page.joined where positions[entry.userID] == nil {
            positions[entry.userID] = state.people.count
            state.people.append(InvitedPerson(profile: UserProfile(userID: entry.userID), joinedAt: entry.joinedAt))
        }
        cursor = page.nextCursor
        // At the end the list itself is the count: somebody may have joined or left since its first page.
        state.total = page.nextCursor == nil ? state.people.count : page.total
        state.isRead = true
        state.hasMore = page.nextCursor != nil
        state.hasFailed = false
        stateSubject.send(state)
    }
    
    private func fail() {
        var state = stateSubject.value
        state.isLoading = false
        state.hasFailed = true
        stateSubject.send(state)
    }
    
    private func readProfiles() {
        while profileReadings.count < Self.profilesAtOnce, let userID = profilesToRead.popLast() {
            failedProfiles.remove(userID)
            profileReadings[userID] = Task { [weak self, clientProxy, recoveries] in
                let answer = await clientProxy.profile(for: userID)
                guard !Task.isCancelled, let self else { return }
                profileReadings[userID] = nil
                switch answer {
                case .success(let profile):
                    if let position = positions[userID] {
                        stateSubject.value.people[position].profile = profile
                    }
                case .failure:
                    // Asked again the next time they show, or at once if a page has come back meanwhile.
                    askedProfiles.remove(userID)
                    failedProfiles.insert(userID)
                    if recoveries != self.recoveries, rows.contains(userID) || faces.contains(userID) { seen([userID]) }
                }
                readProfiles()
            }
        }
    }
}

extension InvitedPeople: Equatable {
    /// It is the one list it is.
    nonisolated static func == (lhs: InvitedPeople, rhs: InvitedPeople) -> Bool {
        lhs === rhs
    }
}
