//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the Calls tab's calls, and the one search over both its halves. Every answer is Rust's; the pictures
// are the app's.
//

import Combine
import Foundation
import SwiftUI

private enum CallPersonError: Error {
    case noRoom
}

typealias CallsScreenViewModelType = StateStoreViewModelV2<CallsScreenViewState, CallsScreenViewAction>

class CallsScreenViewModel: CallsScreenViewModelType, CallsScreenViewModelProtocol {
    private let callHistory: CallHistoryService
    private let list: CallHistoryList
    /// The tab's other half, which finds its people for the same letters.
    private let contacts: ContactsSearching?
    private let roomSummaryProvider: StaticRoomSummaryProviderProtocol
    private let readPerson: (CallPerson) async throws -> CallPerson.Profile
    private let clock: () -> ContinuousClock.Instant
    
    private var rowFactory: CallsScreenRowFactory
    private var tapGuard = CallTapGuard()
    private var peopleBeingRead = Set<CallPerson>()
    /// Those, and whoever couldn't be read: that waits for the room list to change, or for the tab to come back.
    private var peopleNotToRead = Set<CallPerson>()
    private var isTabShown = false
    private var isAppInFront = false
    /// Until a search with nothing to show yet says so.
    private var waitForContacts: Task<Void, Never>?
    
    private let actionsSubject: PassthroughSubject<CallsScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<CallsScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    /// - Parameters:
    ///   - callHistory: The account's calls.
    ///   - clientProxy: Whose room list has the chats' names and pictures.
    ///   - mediaProvider: Loads the pictures.
    ///   - contacts: The tab's other half, searched with the calls; nil without one.
    ///   - readPerson: Reads somebody the room list doesn't name; nil reads them from the chat.
    ///   - notificationCenter: Tells that the day, the time zone or the language changed.
    ///   - today: What «Yesterday» counts from; previews fix it.
    ///   - clock: The time a tap is judged by.
    init(callHistory: CallHistoryService,
         clientProxy: ClientProxyProtocol,
         mediaProvider: MediaProviderProtocol,
         contacts: ContactsSearching? = nil,
         readPerson: ((CallPerson) async throws -> CallPerson.Profile)? = nil,
         notificationCenter: NotificationCenter = .default,
         today: @escaping () -> Date = { .now },
         clock: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.callHistory = callHistory
        list = callHistory.makeList()
        self.contacts = contacts
        roomSummaryProvider = clientProxy.staticRoomSummaryProvider
        self.readPerson = readPerson ?? { [weak clientProxy] person in
            guard let room = clientProxy?.roomSummaryForIdentifier(person.roomID)?.room else { throw CallPersonError.noRoom }
            let name = try await room.memberDisplayName(userId: person.userID)
            return try await .init(name: name, avatarURL: room.memberAvatarUrl(userId: person.userID).flatMap(URL.init(string:)))
        }
        self.clock = clock
        rowFactory = CallsScreenRowFactory(today: today)
        super.init(initialViewState: CallsScreenViewState(), mediaProvider: mediaProvider)
        
        list.statePublisher
            .sink { [weak self] in self?.show($0) }
            .store(in: &cancellables)
        
        contacts?.foundPublisher
            .sink { [weak self] in self?.showFound($0) }
            .store(in: &cancellables)
        
        // The chats change with every message, their names seldom: looked at only while the list is seen.
        roomSummaryProvider.roomListPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, list.isOnScreen else { return }
                redraw(readsAgain: true)
            }
            .store(in: &cancellables)
        
        clientProxy.isConnectingPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isConnecting in
                guard let self, state.isConnecting != isConnecting else { return }
                state.isConnecting = isConnecting
            }
            .store(in: &cancellables)
        
        Publishers.MergeMany([.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification].map { notificationCenter.publisher(for: $0) })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                rowFactory.forgetDrawnRows()
                redraw()
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Public
    
    func setTabShown(_ isShown: Bool) {
        isTabShown = isShown
        // Its search is there when the tab is back; the keyboard comes when the person asks for it.
        if !isShown { state.bindings.isSearchFocused = false }
        updateOnScreen()
    }
    
    func setAppInFront(_ isInFront: Bool) {
        isAppInFront = isInFront
        updateOnScreen()
    }
    
    func stop() {
        list.close()
    }
    
    override func process(viewAction: CallsScreenViewAction) {
        switch viewAction {
        case .setFilter(let filter):
            guard filter != state.filter else { return }
            endEditing()
            state.filter = filter
            list.setFilter(filter)
        case .reachedEnd:
            guard list.statePublisher.value?.hasMore == true else { return }
            list.loadMore()
        case .tap(let rowID):
            act(on: rowID, byFinger: true)
        case .activate(let rowID):
            act(on: rowID, byFinger: false)
        case .openChat(let rowID):
            guard let row = row(rowID) else { return }
            openChat(of: row)
        case .delete(let rowID):
            askToDelete([row(rowID)].compactMap(\.self))
        case .deleteSelected:
            askToDelete(state.rows.filter { state.bindings.selectedRowIDs.contains($0.id) })
        case .edit:
            // What a search finds has no ticks.
            guard state.isBarActive else { return }
            state.bindings.selectedRowIDs = []
            state.bindings.editMode = .active
        case .endEditing:
            endEditing()
        case .partChanged:
            endEditing()
            updateOnScreen()
        case .searchChanged:
            search()
        }
    }
    
    // MARK: - Private
    
    /// The one place that says whether the person sees the list, which marks its missed calls seen on all their devices. The
    /// search opened from Contacts has calls once there is a letter to look for, not before.
    private func updateOnScreen() {
        let isOnScreen = isTabShown && isAppInFront && (state.bindings.part == .calls || state.search != nil)
        guard isOnScreen != list.isOnScreen else { return }
        list.setOnScreen(isOnScreen)
        if isOnScreen { redraw(readsAgain: true) }
    }
    
    // MARK: The search
    
    private func search() {
        // The field stands over the list on iOS 18 while calls are chosen too.
        if state.bindings.isSearchPresented, state.isEditing { endEditing() }
        // Closed, whatever its field still has.
        if !state.bindings.isSearchPresented { state.bindings.searchQuery = "" }
        let query = state.bindings.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let wasSearching = state.search != nil
        if query.isEmpty {
            state.search = nil
        } else if !wasSearching {
            state.search = CallsSearch()
        }
        contacts?.search(state.bindings.isSearchPresented ? query : nil)
        if contacts == nil { state.search?.areContactsKnown = true }
        list.setQuery(query)
        endWait()
        updateOnScreen()
        // Another list is under the finger.
        if wasSearching != (state.search != nil) { rowsChanged(haveMoved: true) }
    }
    
    private func showFound(_ found: ContactsFound?) {
        guard let found, var search = state.search else { return }
        let haveMoved = search.contacts.map(\.id) != found.people.map(\.id)
        search.contacts = found.people
        search.areContactsKnown = found.isKnown
        guard search != state.search else { return }
        state.search = search
        updateWaiting()
        if haveMoved { rowsChanged(haveMoved: true) }
    }
    
    private func showAnswer(rows: [CallsScreenRow], rest: CallsSearch.Rest) {
        guard var search = state.search else { return }
        search.rows = rows
        search.rest = rest
        defer { updateWaiting() }
        guard search != state.search else { return }
        state.search = search
        rowsChanged()
    }
    
    /// A spinner that came with every letter would only flicker: it comes 0.3 s after the calls answered these letters, and
    /// then stays, whatever is typed, until there is something to show.
    private func updateWaiting() {
        guard let search = state.search, search.isWaitingForContacts else {
            endWait()
            if state.search?.showsWaiting == true { state.search?.showsWaiting = false }
            return
        }
        guard !search.showsWaiting, waitForContacts == nil, list.statePublisher.value?.query == list.query else { return }
        waitForContacts = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.state.search?.showsWaiting = true
        }
    }
    
    private func endWait() {
        waitForContacts?.cancel()
        waitForContacts = nil
    }
    
    private static func rest(of history: CallHistoryState) -> CallsSearch.Rest {
        switch history.coverage {
        case .loading: .reading
        case .filling: .loadingOlder
        case .waitingForNetwork: .waitingForNetwork
        case .resting: .resting
        case .complete: .nothing
        }
    }
    
    // MARK: The rows
    
    /// - Parameter readsAgain: Whether to try again whoever couldn't be read.
    private func redraw(readsAgain: Bool = false) {
        if readsAgain { peopleNotToRead = peopleBeingRead }
        show(list.statePublisher.value)
    }
    
    private func show(_ history: CallHistoryState?) {
        guard let history else {
            // Nothing yet, or the account is gone and its calls with it.
            rowFactory.forgetEverything()
            setContent(.loading, isLoadingOlder: false)
            showAnswer(rows: [], rest: .reading)
            return
        }
        // Of a search that was closed, or of the letters before: what answers now is on its way, and what shows stays until then.
        guard history.query.isEmpty || history.query == list.query else { return }
        let (rows, unknown) = rowFactory.rows(for: history.rows, looks: looks(of: Set(history.rows.map(\.roomID))))
        read(unknown)
        guard history.query.isEmpty else {
            showAnswer(rows: rows, rest: Self.rest(of: history))
            return
        }
        setContent(Self.content(of: history, rows: rows), isLoadingOlder: !rows.isEmpty && history.coverage == .filling)
    }
    
    /// What an empty list may say is for Rust's coverage to know: only everything read, with nothing unreadable, is «No calls
    /// yet». Rings whose keys never came may leave it at that for good, so then it neither loads nor says there are none.
    private static func content(of history: CallHistoryState, rows: [CallsScreenRow]) -> CallsScreenContent {
        guard rows.isEmpty else { return .rows(rows) }
        return switch history.coverage {
        // Rust rests with no list that short; should one come, nothing says yet that there are no calls.
        case .loading, .filling, .resting: .loading
        case .waitingForNetwork: .empty(.notKnown) // The heading says «Connecting…».
        case .complete where history.unreadCalls > 0: .empty(.notKnown)
        case .complete: .empty(history.filter == .missed ? .noMissedCalls : .noCalls)
        }
    }
    
    private func setContent(_ content: CallsScreenContent, isLoadingOlder: Bool) {
        if state.isLoadingOlder != isLoadingOlder { state.isLoadingOlder = isLoadingOlder }
        guard state.content != content else { return }
        state.content = content
        rowsChanged()
        
        // A row that is gone, or that rings again, is out of the selection.
        let selectable = Set(state.rows.filter(\.canDelete).map(\.id))
        if !state.bindings.selectedRowIDs.isSubset(of: selectable) { state.bindings.selectedRowIDs.formIntersection(selectable) }
        if state.isEditing, selectable.isEmpty { endEditing() }
    }
    
    private func rowsChanged(haveMoved: Bool = false) {
        tapGuard.setRows(state.shownRows, at: clock())
        if haveMoved { tapGuard.rowsMoved(at: clock()) }
    }
    
    private func looks(of roomIDs: Set<String>) -> [String: CallChatLook] {
        guard !roomIDs.isEmpty else { return [:] }
        return roomSummaryProvider.roomListPublisher.value.reduce(into: [:]) { looks, summary in
            guard roomIDs.contains(summary.id) else { return }
            looks[summary.id] = CallChatLook(summary)
        }
    }
    
    private func read(_ people: Set<CallPerson>) {
        let people = people.subtracting(peopleNotToRead)
        guard !people.isEmpty else { return }
        peopleBeingRead.formUnion(people)
        peopleNotToRead.formUnion(people)
        Task { [weak self, readPerson] in
            var profiles = [CallPerson: CallPerson.Profile]()
            for person in people {
                guard var profile = try? await readPerson(person) else { continue }
                if profile.name?.isBlank == true { profile.name = nil }
                profiles[person] = profile
            }
            guard let self else { return }
            peopleBeingRead.subtract(people)
            guard !profiles.isEmpty, list.statePublisher.value != nil else { return }
            rowFactory.profiles.merge(profiles) { $1 }
            redraw()
        }
    }
    
    // MARK: What a row does
    
    private func row(_ id: String) -> CallsScreenRow? {
        state.shownRows.first { $0.id == id }
    }
    
    private func act(on rowID: String, byFinger: Bool) {
        guard let row = row(rowID) else { return }
        switch row.tap {
        case .callBack(let isVoiceCall):
            guard tapGuard.allowsCall(byFinger: byFinger, at: clock()) else { return }
            actionsSubject.send(.callBack(roomID: row.roomID, isVoiceCall: isVoiceCall, name: row.displayName))
        case .openChat:
            if row.line.isRunning, let callID = row.callIDs.first {
                actionsSubject.send(.openRunningCall(roomID: row.roomID, callID: callID, isVoiceCall: row.isVoiceCall))
            } else {
                openChat(of: row)
            }
        }
    }
    
    private func openChat(of row: CallsScreenRow) {
        guard let callID = row.callIDs.first else { return }
        actionsSubject.send(.openChat(roomID: row.roomID, callID: callID))
    }
    
    private func endEditing() {
        state.bindings.editMode = .inactive
        state.bindings.selectedRowIDs = []
    }
    
    /// Asks about the rows as they are drawn now: a call that joins one while the question is up isn't deleted unseen.
    private func askToDelete(_ rows: [CallsScreenRow]) {
        let callIDs = rows.filter(\.canDelete).flatMap(\.callIDs)
        guard !callIDs.isEmpty else { return }
        let isOne = callIDs.count == 1
        state.bindings.alertInfo = .init(id: .delete,
                                         title: isOne ? UntranslatedL10n.screenCallsDeleteTitle : UntranslatedL10n.screenCallsDeleteSeveralTitle(callIDs.count),
                                         message: isOne ? UntranslatedL10n.screenCallsDeleteMessage : UntranslatedL10n.screenCallsDeleteSeveralMessage,
                                         primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                         secondaryButton: .init(title: L10n.actionDelete, role: .destructive) { [weak self] in self?.delete(callIDs) })
    }
    
    private func delete(_ callIDs: [String]) {
        endEditing()
        Task { [weak self, callHistory] in
            guard await !callHistory.delete(callIDs: callIDs), let self else { return }
            state.bindings.alertInfo = .init(id: .deletionFailed, title: UntranslatedL10n.screenCallsDeleteFailed)
        }
    }
}
