//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): Contacts, the second half of the Calls tab. It draws what the session's `SpiralContacts`
// says and decides nothing of the lookup.
//

import Combine
import SwiftUI

typealias ContactsScreenViewModelType = StateStoreViewModelV2<ContactsScreenViewState, ContactsScreenViewAction>

class ContactsScreenViewModel: ContactsScreenViewModelType, ContactsScreenViewModelProtocol {
    /// How long things are waited for.
    struct Waits {
        /// What is read from the network is waited for this long, so that a card has its place from the start; then the rest
        /// shows without it.
        var firstAnswer = Duration.seconds(2)
        var progress = ContactCalls.progressDelay
    }
    
    private let contacts: SpiralContacts
    private let people: ContactsPeople
    private let waits: Waits
    private let clock: () -> ContinuousClock.Instant
    private let now: () -> Date
    private var calls: ContactCalls!
    
    private var tapGuard = ContactTapGuard()
    private var isTabShown = false
    private var isAppInFront = false
    private var isHalfShown = false
    /// What the tab's search looks for, empty until a letter is typed; nil while it is closed.
    private var query: String?
    private var isShown = false
    private var isStopped = false
    /// The first answers were waited for long enough.
    private var isWaitOver = false
    private var firstWait: Task<Void, Never>?
    /// Runs while «the rest tomorrow» is shown.
    private var limitEnd: Task<Void, Never>?
    private var refreshCount = 0
    private var isAskingForContacts = false
    /// What the app could read when the person went to Settings to choose more contacts; nil once they are back.
    private var contactsBeforeChoosing: Task<Set<String>?, Never>?
    
    private let foundSubject = CurrentValueSubject<ContactsFound?, Never>(nil)
    var foundPublisher: CurrentValuePublisher<ContactsFound?, Never> {
        foundSubject.asCurrentValuePublisher()
    }
    
    private let actionsSubject: PassthroughSubject<ContactsScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<ContactsScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    /// - Parameters:
    ///   - contacts: The account's number and who of the phone book is on Spiral.
    ///   - userSession: Whose chats and agents.
    ///   - userIndicatorController: Tells why an agent's chat doesn't open.
    ///   - analytics: Counts a chat made.
    ///   - waits: Tests shorten them.
    ///   - clock: The time a tap is judged by.
    ///   - now: The day it is.
    init(contacts: SpiralContacts,
         userSession: UserSessionProtocol,
         userIndicatorController: UserIndicatorControllerProtocol,
         analytics: AnalyticsServiceProtocol,
         waits: Waits = .init(),
         clock: @escaping () -> ContinuousClock.Instant = { .now },
         now: @escaping () -> Date = { .now }) {
        self.contacts = contacts
        self.waits = waits
        self.clock = clock
        self.now = now
        people = ContactsPeople(clientProxy: userSession.clientProxy, lookup: contacts.lookup, agentsStore: userSession.agentsStore)
        super.init(initialViewState: ContactsScreenViewState(), mediaProvider: userSession.mediaProvider)
        
        calls = ContactCalls(userSession: userSession,
                             userIndicatorController: userIndicatorController,
                             analytics: analytics,
                             progressDelay: waits.progress) { [weak self] in
            self?.callChanged($0)
        } onEnd: { [weak self] in
            self?.follow($0)
        }
        
        Publishers.CombineLatest3(people.listsPublisher, contacts.number.statePublisher, contacts.lookup.statePublisher)
            .sink { [weak self] lists, number, lookup in
                self?.show(lists: lists, number: number, lookup: lookup)
            }
            .store(in: &cancellables)
        contacts.lookup.phoneBookChangesPublisher
            .sink { [weak self] in self?.phoneBookMayHaveChanged() }
            .store(in: &cancellables)
    }
    
    isolated deinit {
        firstWait?.cancel()
        limitEnd?.cancel()
    }
    
    // MARK: - Public
    
    func setTabShown(_ isShown: Bool) {
        isTabShown = isShown
        if !isShown { calls.leave() }
        updateShown()
    }
    
    func setOpenProfile(userID: String?) {
        state.openProfileUserID = userID
    }
    
    func setAppInFront(_ isInFront: Bool) {
        isAppInFront = isInFront
        if !isInFront { calls.stop() }
        updateShown()
    }
    
    /// The search shows people from either half, so while it is open they are read as with Contacts open.
    func search(_ query: String?) {
        guard !isStopped, query != self.query else { return }
        self.query = query
        if query == nil, !isHalfShown { calls.leave() }
        updateShown()
        find()
        rowsChanged()
    }
    
    func stop() {
        isStopped = true
        query = nil
        contactsBeforeChoosing = nil
        cancellables.removeAll()
        calls.leave()
        updateShown()
        people.stop()
        firstWait?.cancel()
        limitEnd?.cancel()
        state.content = .loading
        state.bindings = .init()
        find()
    }
    
    override func process(viewAction: ContactsScreenViewAction) {
        guard !isStopped else { return }
        switch viewAction {
        case .appeared:
            isHalfShown = true
            updateShown()
        case .disappeared:
            isHalfShown = false
            calls.leave()
            updateShown()
        case .useCard(.addNumber):
            actionsSubject.send(.addNumber)
        case .useCard(.findPeople):
            allowContacts()
        case .useCard(.noAccess):
            actionsSubject.send(.openSystemSettings)
        case .refresh:
            guard !state.isRefreshing else { return }
            refresh()
        case .chooseContacts:
            contactsBeforeChoosing = Task { [contacts] in await contacts.lookup.readableContacts() }
            actionsSubject.send(.openSystemSettings)
        case .invite:
            actionsSubject.send(.invite)
        case .seen(let userID):
            people.seen(userID)
        case .openProfile(let userID):
            actionsSubject.send(.openProfile(userID: userID))
        case .call(let userID, let isVoiceCall, let byFinger):
            guard let person = shownPeople.first(where: { $0.userID == userID }),
                  tapGuard.allowsCall(byFinger: byFinger, at: clock()) else { return }
            calls.start(person, isVoiceCall: isVoiceCall)
        case .createChat:
            calls.createChat()
        case .cancelCall:
            calls.leave()
        }
    }
    
    // MARK: - Private
    
    /// The one place that says whether the person has Contacts open: then it is read, and Rust asked whether to look anybody up.
    private func updateShown() {
        let isShown = isTabShown && isAppInFront && (isHalfShown || query != nil) && !isStopped
        guard isShown != self.isShown else { return }
        self.isShown = isShown
        people.setShown(isShown)
        guard isShown else { return }
        // It may be another day.
        showAgain()
        if contactsBeforeChoosing != nil {
            // As if pulled down: an opening asks for nothing in the pause after a failure, nor once more when a round still runs,
            // which may have read the book without the contacts just chosen.
            contactsBeforeChoosing = nil
            refresh()
        } else {
            contacts.lookup.contactsShown()
        }
        waitForFirstAnswers()
    }
    
    /// Beside Settings on an iPad Spiral stays in front, so nobody comes back. The system says as much when nothing was chosen
    /// too: only a contact more is taken for the return, or the real one would find nothing left to ask for.
    private func phoneBookMayHaveChanged() {
        guard isShown, let choosing = contactsBeforeChoosing else { return }
        Task { [weak self, contacts] in
            guard let before = await choosing.value,
                  let readable = await contacts.lookup.readableContacts(),
                  !readable.isSubset(of: before),
                  let self, isShown, contactsBeforeChoosing == choosing else { return }
            contactsBeforeChoosing = nil
            refresh()
        }
    }
    
    /// The person read what is sent and went on. Where the system has its answer already, there is no question: with a yes the
    /// lookup begins, with a no the card that leads to Settings takes this one's place.
    private func allowContacts() {
        guard !isAskingForContacts else { return }
        isAskingForContacts = true
        Task { [weak self, contacts] in
            await contacts.lookup.allowContacts()
            self?.isAskingForContacts = false
        }
    }
    
    private func refresh() {
        refreshCount += 1
        state.isRefreshing = true
        people.readAgain()
        Task { [weak self, contacts] in
            await contacts.lookup.refresh()
            guard let self else { return }
            refreshCount -= 1
            state.isRefreshing = refreshCount > 0
        }
    }
    
    // MARK: What is shown
    
    private func waitForFirstAnswers() {
        guard !isWaitOver, firstWait == nil else { return }
        firstWait = Task { [weak self, waits] in
            try? await Task.sleep(for: waits.firstAnswer)
            guard !Task.isCancelled, let self else { return }
            isWaitOver = true
            showAgain()
        }
    }
    
    private func showAgain() {
        show(lists: people.listsPublisher.value, number: contacts.number.statePublisher.value, lookup: contacts.lookup.statePublisher.value)
    }
    
    private func show(lists: ContactLists, number: OwnPhoneNumberState, lookup: ContactsLookupState) {
        defer { find() }
        // What was shown once is waited for no more.
        guard state.content != .loading || isKnown(lists: lists, number: number, lookup: lookup) else { return }
        let sections = ContactsSections(lists: lists, number: number, lookup: lookup, now: now())
        waitForLimitEnd(sections, lookup: lookup)
        let content = ContactsScreenContent.people(sections)
        guard state.content != content else { return }
        state.content = content
        rowsChanged()
    }
    
    private func isKnown(lists: ContactLists, number: OwnPhoneNumberState, lookup: ContactsLookupState) -> Bool {
        guard isShown else { return false }
        return isWaitOver || (number != .unknown || lookup.hasLooked) && (lists.areChatsKnown || !lists.chats.isEmpty) && lists.found != nil
    }
    
    /// «Tomorrow» goes by itself when the day comes. A day is waited for at most, then looked at again.
    private func waitForLimitEnd(_ sections: ContactsSections, lookup: ContactsLookupState) {
        limitEnd?.cancel()
        limitEnd = nil
        guard sections.isLimitReached, case .askedAboutPart(let restAt) = lookup.lastRoundEnd else { return }
        let wait = min(restAt.timeIntervalSince(now()), 24 * 60 * 60)
        limitEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.showAgain()
        }
    }
    
    private var shownPeople: [ContactPerson] {
        foundSubject.value?.people ?? state.sections?.people ?? []
    }
    
    private func rowsChanged() {
        tapGuard.setRows(foundSubject.value.map { ["search"] + $0.people.map(\.userID) } ?? state.sections?.order ?? [], at: clock())
    }
    
    // MARK: The search
    
    /// Whoever of everybody answers the letters. Those already read are found at once, while the rest is on its way.
    private func find() {
        var found: ContactsFound?
        if let query, !query.isEmpty {
            let sections = state.sections ?? ContactsSections(lists: people.listsPublisher.value,
                                                              number: contacts.number.statePublisher.value,
                                                              lookup: contacts.lookup.statePublisher.value,
                                                              now: now())
            found = .init(people: sections.people.filter { $0.answers(to: query) }, isKnown: state.sections != nil)
        }
        guard found != foundSubject.value else { return }
        foundSubject.send(found)
        rowsChanged()
    }
    
    // MARK: What a call button does
    
    private func callChanged(_ call: ContactCalls.State) {
        state.isStartingChat = if case .starting = call { true } else { false }
        state.bindings.personToInvite = if case .asking(let user, _) = call { user } else { nil }
        if case .failed = call {
            state.bindings.alertInfo = .init(id: .chatNotStarted, title: L10n.commonError, message: L10n.screenStartChatErrorStartingChat)
        }
    }
    
    private func follow(_ end: ContactCallEnd) {
        switch end {
        case .call(let roomID, let isVoiceCall, let person):
            actionsSubject.send(.call(roomID: roomID, isVoiceCall: isVoiceCall, name: person.title))
        case .openChat(let roomID):
            actionsSubject.send(.openChat(roomID: roomID))
        }
    }
}
