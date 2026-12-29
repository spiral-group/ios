//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): «Already on Spiral» for the session: who was found. A round is made each time the person
// opens Contacts, pulls it down or lets the app read more, and when the phone book changes or the session begins; whether it asks
// the platform anything is Rust's to say (`SpiralPhoneLookupRound`). Nothing here runs on a timer or in the background.
//

import Combine
import Foundation
import MatrixRustSDK

nonisolated struct ContactsLookupState: Equatable {
    /// What the phone lets the app read; the same for every account on it.
    var access: PhoneBookAccess
    /// Whether this account was told what is sent of its contacts and went on (`allowContacts()`). Until then nothing is read
    /// or sent for it, whatever `access` says, and the card that asks is shown.
    var isPrivacyNoteAccepted = false
    /// Who was found. Several contacts can be one person, and one contact several. They stay while a round runs, and after one that failed.
    var matches: [ContactMatch] = []
    /// The platform is being asked. An opening for which nothing is due never sets it.
    var isRunning = false
    /// How the last round ended, also while a later one runs and after a relaunch; `nil` before the first, and since the
    /// number or the permission is gone. «Nobody from your contacts yet» needs `.askedAboutAll`.
    var lastRoundEnd: ContactsRoundEnd?
    /// Contacts was opened in this launch and the first round is over: whatever is still unknown stays so for now.
    var hasLooked = false
    
    /// The contacts are read and looked up for this account.
    var isAllowed: Bool {
        access.canRead && isPrivacyNoteAccepted
    }
    
    fileprivate mutating func take(_ contacts: StoredContacts, roundEnd: ContactsRoundEnd?) {
        matches = contacts.matches
        isPrivacyNoteAccepted = contacts.isPrivacyNoteAccepted
        lastRoundEnd = roundEnd
    }
}

// sourcery: AutoMockable
protocol ContactsLookupServiceProtocol: AnyObject {
    var statePublisher: CurrentValuePublisher<ContactsLookupState, Never> { get }
    
    /// The person opened Contacts, or came back to it: call it every time, the round says whether anything is asked. It goes
    /// on when they leave.
    func contactsShown()
    
    /// The person pulled the list down, tapped Retry, or is back from choosing more contacts. Returns when the round has ended.
    func refresh() async
    
    /// The person went on after reading what is sent of their contacts: that is kept for the account, the system asks if it
    /// hasn't yet, and a round starts if the contacts can be read.
    @discardableResult
    func allowContacts() async -> PhoneBookAccess
    
    /// The names the phone book has for these contacts now, by their identifier; none for those it can't give.
    func names(ofContacts contactIDs: Set<String>) async -> [String: String]
    
    /// The contacts with a number that the app may read now, by their identifier; nil if it can't read them.
    func readableContacts() async -> Set<String>?
    
    /// The phone book, or what the app may read of it, may be another than before: read the names again. On the main thread.
    var phoneBookChangesPublisher: AnyPublisher<Void, Never> { get }
}

final class ContactsLookupService: ContactsLookupServiceProtocol {
    typealias LookUp = @MainActor (_ hashes: [String]) async -> SpiralPhoneLookupAnswer
    typealias ReadProfile = @MainActor (_ userID: String) async -> SpiralContactProfileAnswer
    
    private let number: OwnPhoneNumberService
    private let phoneBook: PhoneBookProtocol
    private let normalizer: PhoneNumberNormalizerProtocol
    private let store: ContactMatchStore
    private let lookUp: LookUp
    private let readProfile: ReadProfile
    private let now: @Sendable () -> Date
    
    private let stateSubject: CurrentValueSubject<ContactsLookupState, Never>
    private var cancellables = Set<AnyCancellable>()
    /// In the session's own time: a round cut between two batches has spent its numbers and stored nothing.
    private(set) var look: Task<Void, Never>?
    /// Asked for and not yet begun.
    private var isPullWaiting = false
    private var profileCheck: Task<Void, Never>?
    private var bookCheck: Task<Void, Never>?
    private var isBookCheckWaiting = false
    /// The round asked for last, whatever for: each begins once the one before it has ended.
    private var lastRound: Task<Void, Never>?
    private var isEnded = false
    
    var statePublisher: CurrentValuePublisher<ContactsLookupState, Never> {
        stateSubject.asCurrentValuePublisher()
    }
    
    var phoneBookChangesPublisher: AnyPublisher<Void, Never> {
        phoneBook.changesPublisher.receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }
    
    init(number: OwnPhoneNumberService,
         phoneBook: PhoneBookProtocol,
         normalizer: PhoneNumberNormalizerProtocol,
         store: ContactMatchStore,
         lookUp: @escaping LookUp,
         readProfile: @escaping ReadProfile,
         now: @escaping @Sendable () -> Date = { .now }) {
        self.number = number
        self.phoneBook = phoneBook
        self.normalizer = normalizer
        self.store = store
        self.lookUp = lookUp
        self.readProfile = readProfile
        self.now = now
        stateSubject = .init(ContactsLookupState(access: phoneBook.access))
        
        readStore()
        store.changesPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.readStore() }
            .store(in: &cancellables)
        
        // Whether or not a screen is there: iOS ends the app when the permission is taken away, so the next launch is the
        // first to know, and the person may not open Contacts in it.
        phoneBookMayHaveChanged()
        phoneBookChangesPublisher
            .sink { [weak self] in self?.phoneBookMayHaveChanged() }
            .store(in: &cancellables)
    }
    
    func contactsShown() {
        startLook(isPull: false)
    }
    
    func refresh() async {
        startLook(isPull: true)
        await look?.value
    }
    
    func allowContacts() async -> PhoneBookAccess {
        store.update { $0.isPrivacyNoteAccepted = true }
        readStore()
        var access = phoneBook.access
        if access == .notAsked {
            access = await phoneBook.requestAccess()
        }
        readAccess()
        if access.canRead {
            startLook(isPull: true)
        }
        return access
    }
    
    func names(ofContacts contactIDs: Set<String>) async -> [String: String] {
        guard phoneBook.access.canRead else { return [:] }
        do {
            return try await phoneBook.names(ofContacts: contactIDs)
        } catch {
            MXLog.warning("The phone book's names couldn't be read: \(PhoneLookupLog.kind(of: error))")
            return [:]
        }
    }
    
    func readableContacts() async -> Set<String>? {
        guard phoneBook.access.canRead, let numbers = try? await phoneBook.numbers() else { return nil }
        return Set(numbers.map(\.contactID))
    }
    
    /// The session is over: whatever runs stops, and nothing starts again.
    func end() {
        isEnded = true
        isPullWaiting = false
        look?.cancel()
        profileCheck?.cancel()
        bookCheck?.cancel()
        cancellables.removeAll()
        stateSubject.send(ContactsLookupState(access: phoneBook.access))
    }
    
    // MARK: - Private
    
    /// One round at a time for the account: two would spend the day's limit twice, and each writes the store as it read it.
    private func inTurn(_ rounds: @escaping () async -> Void) -> Task<Void, Never> {
        let round = Task { [lastRound] in
            await lastRound?.value
            await rounds()
        }
        lastRound = round
        return round
    }
    
    /// A pull while a round runs makes one after it: that round may have read the book before the contacts just chosen were in it.
    private func startLook(isPull: Bool) {
        guard !isEnded else { return }
        isPullWaiting = isPullWaiting || isPull
        guard look == nil else { return }
        look = inTurn { [self] in
            // The session may have ended while this waited for the round before it.
            guard !isEnded else {
                look = nil
                return
            }
            repeat {
                await lookOnce()
            } while isPullWaiting
            change {
                $0.hasLooked = true
            }
            look = nil
        }
    }
    
    private func lookOnce() async {
        // It may not have been readable when the session was made, before the phone's first unlock.
        readStore()
        readAccess()
        let reason: SpiralPhoneLookupReason = isPullWaiting ? .refreshed : .opened
        isPullWaiting = false
        guard stateSubject.value.isAllowed else {
            // No round, but which card is shown hangs on the number, which may have been added on another phone meanwhile.
            await number.refresh()
            change { $0.lastRoundEnd = nil }
            return
        }
        await runRound(reason)
    }
    
    private func runRound(_ reason: SpiralPhoneLookupReason) async {
        let end = await makeMatcher().run(reason, now: now(), lastStatus: number.lastStatus)
        var roundEnd: ContactsRoundEnd? = .failed
        var userIDs: [String] = []
        switch end {
        case .nothingToAsk:
            // Whoever left the book has gone from the store. A failure was said until this round, and the last good end is true still;
            // without one it stays, or the list would seem to be on its way for ever.
            let contacts = try? store.contacts()
            change {
                $0.isRunning = false
                guard let contacts else { return }
                $0.take(contacts, roundEnd: contacts.lastRoundEnd ?? $0.lastRoundEnd)
            }
            return
        case .notStored: break
        case .ended(let end, let checkProfiles): (roundEnd, userIDs) = (end, checkProfiles)
        }
        if roundEnd == nil, number.statePublisher.value.canLookUp {
            // It went, or was switched off, while the contacts were looked up: what is shown follows it.
            await number.refresh()
        }
        guard !isEnded else { return }
        readStore()
        readAccess()
        let ownNumber = number.statePublisher.value
        change {
            $0.isRunning = false
            // Failed also when it says nothing of the contacts though the account may look them up: never a round that seems to be
            // on its way for ever.
            $0.lastRoundEnd = $0.isAllowed && (ownNumber.canLookUp || ownNumber == .unknown) ? roundEnd ?? .failed : nil
        }
        if let end = stateSubject.value.lastRoundEnd {
            // A failure never takes the place of a good end, which the next round with nothing to ask goes back to.
            store.update { $0.lastRoundEnd = end == .failed ? $0.lastRoundEnd ?? end : end }
        }
        checkProfiles(userIDs)
    }
    
    private func makeMatcher() -> ContactMatcher {
        ContactMatcher(requests: .init(readStatus: { [weak self] in
                                           guard let self else { return .notSent }
                                           await change { $0.isRunning = true }
                                           return await number.answerForRound()
                                       },
                                       lookUp: { [weak self, lookUp] in
                                           await self?.change { $0.isRunning = true }
                                           return await lookUp($0)
                                       }),
                       phoneBook: phoneBook,
                       normalizer: normalizer,
                       store: store)
    }
    
    /// Reads the profiles the round named, and no others, and takes whoever has none any more out of the matches. Beside the
    /// round, whose end a slow network doesn't hold back; a newer check takes the place of an older one.
    private func checkProfiles(_ userIDs: [String]) {
        guard !userIDs.isEmpty else { return }
        profileCheck?.cancel()
        profileCheck = Task { [store, readProfile] in
            let generation = store.generation
            for userID in userIDs {
                // Nobody is asked about once the phone book is forgotten.
                guard !Task.isCancelled, store.generation == generation else { return }
                let answer = await readProfile(userID)
                if !Task.isCancelled, !spiralContactMatchStays(profile: answer) {
                    store.update(generation: generation) { contacts in contacts.matches.removeAll { $0.userID == userID } }
                }
            }
        }
    }
    
    /// It changed, or the session began. Whoever is no longer in it, or no longer shared, isn't shown as found: with no list open
    /// too, and without a request.
    private func phoneBookMayHaveChanged() {
        readAccess()
        guard !isEnded, phoneBook.access.canRead else { return }
        isBookCheckWaiting = true
        guard bookCheck == nil else { return }
        bookCheck = inTurn { [self] in
            while isBookCheckWaiting, !isEnded {
                isBookCheckWaiting = false
                _ = await makeMatcher().run(.bookChanged, now: now(), lastStatus: number.lastStatus)
            }
            bookCheck = nil
        }
    }
    
    /// Follows the permission, and forgets what it gave once it is gone.
    private func readAccess() {
        let access = phoneBook.access
        change { $0.access = access }
        guard !access.canRead else { return }
        // Rust's rule, from a round that reads and sends nothing.
        let round = SpiralPhoneLookupRound(start: .init(canReadContacts: false, reason: .bookChanged, nowMs: 0, memory: nil, lastStatus: nil))
        guard case .done(let outcome) = round.start(), outcome.store == .empty else { return }
        store.forgetThePhoneBook()
        change { $0.lastRoundEnd = nil }
    }
    
    private func readStore() {
        guard !isEnded, let contacts = try? store.contacts() else { return }
        change {
            // A failure is said until the next round, whatever is kept.
            $0.take(contacts, roundEnd: $0.lastRoundEnd == .failed ? .failed : contacts.lastRoundEnd)
        }
    }
    
    private func change(_ change: (inout ContactsLookupState) -> Void) {
        guard !isEnded else { return }
        var state = stateSubject.value
        change(&state)
        if state != stateSubject.value {
            stateSubject.send(state)
        }
    }
}
