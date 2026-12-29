//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): «Already on Spiral» end to end but for the network and Contacts: Rust's rounds, the
// numbers' normalising, the store and when a round runs.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Synchronization
import Testing

@MainActor
struct ContactsLookupServiceTests {
    private let storage = TemporaryContactMatchFiles()
    private let platform = FakePhonePlatform()
    private let clock = TestClock()
    
    // MARK: - A round
    
    @Test
    func peopleOfThePhoneBookAreFoundByTheirNumbers() async {
        platform.people = ["+380501234567": "@olena:spiral.md", "+16502530000": "@john:spiral.md"]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "050 123 45 67"), .init(contactID: "nobody", number: "050 999 99 99"),
                                           .init(contactID: "john", number: "+1 650-253-0000"), .init(contactID: "olena", number: "no number"),
                                           .init(contactID: "olena at work", number: "+38 (050) 123-45-67")])
        let session = makeSession(book)
        session.accept()
        
        await session.lookup.refresh()
        
        let state = session.lookup.statePublisher.value
        #expect(Set(state.matches.map { [$0.contactID, $0.number, $0.userID] }) == [["olena", "+380501234567", "@olena:spiral.md"],
                                                                                    ["olena at work", "+380501234567", "@olena:spiral.md"],
                                                                                    ["john", "+16502530000", "@john:spiral.md"]])
        #expect(state.lastRoundEnd == .askedAboutAll)
        #expect(!state.isRunning)
        #expect(platform.lookups.map(\.count) == [3], "each number once, however many have it")
        #expect(platform.lookups.first?.contains(FakePhonePlatform.hash("+380501234567")) == true, "read with the region of one's own number")
        
        let relaunched = makeSession(book).lookup.statePublisher.value
        #expect(Set(relaunched.matches.map(\.id)) == Set(state.matches.map(\.id)))
        #expect(relaunched.lastRoundEnd == .askedAboutAll, "no round is due now, and it still says what the last one came to")
    }
    
    @Test
    func aLaterRoundKeepsWhoIsStillFoundAndTakesAwayTheRest() async {
        platform.people = ["+380501234567": "@olena:spiral.md", "+380507654321": "@taras:spiral.md"]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567"), .init(contactID: "taras", number: "+380507654321")])
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        let olena = session.lookup.statePublisher.value.matches.first { $0.contactID == "olena" }
        
        platform.people["+380507654321"] = nil
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.matches == [olena].compactMap(\.self), "under the same id")
        
        // A number that left the book: nothing is asked of the server, and its match goes.
        let lookups = platform.lookups.count
        book.change(numbers: [])
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.matches.isEmpty)
        #expect(platform.lookups.count == lookups)
    }
    
    @Test
    func aBookLargerThanADayIsAskedAboutOverTwo() async throws {
        let numbers = (0..<3500).map { PhoneBookNumber(contactID: "\($0)", number: "+38050" + String(format: "%07d", 1_000_000 + $0)) }
        platform.people = Dictionary(uniqueKeysWithValues: numbers.map { ($0.number, "@\($0.contactID):spiral.md") })
        let session = makeSession(FakePhoneBook(numbers: numbers))
        session.accept()
        
        await session.lookup.refresh()
        
        #expect(platform.lookups.map(\.count) == [1000, 1000, 1000])
        #expect(session.lookup.statePublisher.value.matches.count == 3000)
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutPart(restAt: Date(timeIntervalSince1970: 1_797_984_000)), "never «nobody»")
        
        // The rest waits for the server's next day, twelve hours on, and not for a day after the round. It is told by marks of three
        // bytes made with a random secret: among thousands a number now and then shares one, and waits for the next whole round.
        platform.remainingToday = 3000
        clock.advance(by: 12 * 60 * 60 - 1)
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.lookups.count == 3)
        clock.advance(by: 1)
        session.lookup.contactsShown()
        await session.lookup.finished()
        
        try #require(platform.lookups.count == 4)
        #expect((490...500).contains(platform.lookups[3].count))
        #expect(Set(platform.lookups[3]).isDisjoint(with: platform.lookups[..<3].joined()), "nobody twice")
        #expect(session.lookup.statePublisher.value.matches.count == 3000 + platform.lookups[3].count)
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
    }
    
    @Test
    func aRoundThatFailsKeepsThePeopleFoundBeforeAndSaysSo() async {
        platform.people = ["+380501234567": "@olena:spiral.md"]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")])
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        let matches = session.lookup.statePublisher.value.matches
        #expect(matches.count == 1)
        
        platform.lookupAnswers = [.noAnswer(mayHaveBeenSent: true)]
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .failed)
        #expect(session.lookup.statePublisher.value.matches == matches)
        
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
        
        book.change(isUnreadable: true)
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .failed, "a book that can't be read isn't an empty one")
        #expect(session.lookup.statePublisher.value.matches == matches)
    }
    
    @Test
    func whatTheLastRoundSaidStaysWhileALaterOneRuns() async throws {
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
        
        let gate = Gate()
        platform.willAnswer = { if case .lookup = $0 { await gate.wait() } }
        let round = Task { await session.lookup.refresh() }
        try await eventually { session.lookup.statePublisher.value.isRunning && platform.lookups.count == 2 }
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
        gate.open()
        await round.value
    }
    
    // MARK: - When a round runs
    
    @Test
    func openingContactsRunsARoundOnceADayAndAPullAlways() async {
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.lookups.count == 1)
        #expect(session.lookup.statePublisher.value.hasLooked)
        
        clock.advance(by: 24 * 60 * 60 - 1)
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.lookups.count == 1)
        #expect(platform.statusReads == 1, "nothing at all is asked")
        // Nor in the next launch.
        let relaunched = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        relaunched.lookup.contactsShown()
        await relaunched.lookup.finished()
        #expect(platform.lookups.count == 1)
        
        await session.lookup.refresh()
        #expect(platform.lookups.count == 2, "a pull")
        
        clock.advance(by: 24 * 60 * 60)
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.lookups.count == 3)
    }
    
    /// After a failure an opening asks for nothing for a minute, or for as long as the server said; what the round said stays.
    @Test(arguments: [(nil, 60), (UInt32(300), 300)])
    func aRoundThatFailedIsMadeAgainAfterAPause(retryAfter: UInt32?, pause: TimeInterval) async {
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        platform.lookupAnswers = [.http(status: 503, body: "busy", retryAfterS: retryAfter)]
        
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .failed)
        clock.advance(by: pause - 1)
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.lookups.count == 1)
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .failed)
        #expect(!session.lookup.statePublisher.value.isRunning)
        
        clock.advance(by: 1)
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.lookups.count == 2)
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
    }
    
    /// A failure is said until the next round. One with nothing to ask brings back the last good end, which is still true; with none
    /// the failure stays, or grey rows would. The next launch asks nothing within Rust's pause and has to say the same.
    @Test(arguments: [GoodEnd.askedAboutAll, .askedAboutPart, nil])
    func aFailureIsSaidUntilARoundHasNothingToAsk(before good: GoodEnd?) async {
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567"), .init(contactID: "taras", number: "+380507654321")])
        let session = makeSession(book)
        session.accept()
        if let good {
            platform.remainingToday = good == .askedAboutAll ? 3000 : 1
            await session.lookup.refresh()
            #expect(session.lookup.statePublisher.value.lastRoundEnd == good.end)
            platform.remainingToday = 3000
        }
        platform.lookupAnswers = [.http(status: 503, body: "busy")]
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .failed, "whatever was said before")
        let requests = platform.requests.count
        var said: [ContactsRoundEnd?] = []
        let states = session.lookup.statePublisher.sink { said.append($0.lastRoundEnd) }
        
        session.lookup.contactsShown()
        await session.lookup.finished()
        
        states.cancel()
        #expect(platform.requests.count == requests, "within the pause")
        #expect(session.lookup.statePublisher.value.lastRoundEnd == good?.end ?? .failed)
        #expect(!said.contains(nil), "nor for a moment")
        
        let relaunched = makeSession(book)
        #expect(relaunched.lookup.statePublisher.value.lastRoundEnd == good?.end ?? .failed)
        relaunched.lookup.contactsShown()
        await relaunched.lookup.finished()
        #expect(platform.requests.count == requests)
        #expect(relaunched.lookup.statePublisher.value.lastRoundEnd == good?.end ?? .failed)
        
        clock.advance(by: 60)
        await relaunched.lookup.refresh()
        #expect(relaunched.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
        #expect(makeSession(book).lookup.statePublisher.value.lastRoundEnd == .askedAboutAll, "a good end takes its place")
    }
    
    /// One that couldn't be kept is said for this launch.
    @Test
    func aFailureTheStoreCouldNotTakeStaysWhenNothingIsAsked() async {
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")])
        let session = makeSession(book)
        session.accept()
        platform.lookupAnswers = [.http(status: 503, body: "busy")]
        await session.lookup.refresh()
        session.store.update { $0.lastRoundEnd = nil }
        
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .failed)
    }
    
    /// Online again after a pull without a connection: the day's round was good, so nothing is due, and «couldn't check» goes.
    @Test
    func couldntCheckGoesOnceTheAppIsOnlineAgain() async {
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        await session.lookup.refresh()
        platform.lookupAnswers = [.noAnswer(mayHaveBeenSent: false)]
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .failed)
        
        clock.advance(by: 60 * 60)
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
    }
    
    /// Otherwise a pull late in the day would put the next real round off for another one.
    @Test
    func aPullWithoutAnyQuotaDoesNotCount() async {
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        await session.lookup.refresh()
        #expect(platform.lookups.count == 1)
        
        platform.remainingToday = 0
        clock.advance(by: 11 * 60 * 60)
        await session.lookup.refresh()
        #expect(platform.lookups.count == 1)
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll, "still true, and nothing newer is known")
        #expect(!session.lookup.statePublisher.value.isRunning)
        
        platform.remainingToday = 3000
        clock.advance(by: 13 * 60 * 60)
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.lookups.count == 2, "24 hours after the good one")
    }
    
    /// The quota went on another phone, or between the status and the lookup.
    @Test
    func aFirstRoundWithoutQuotaWaitsForTheServersDay() async {
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        platform.lookupAnswers = [.http(status: 429, body: #"{"type":"/errors/lookup-quota-reached","remaining":0,"resets_at":"2026-12-23T00:00:00Z"}"#)]
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutPart(restAt: Date(timeIntervalSince1970: 1_797_984_000)))
        
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.statusReads == 1)
        clock.advance(by: 12 * 60 * 60)
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
    }
    
    /// As one more contact is chosen in Settings: it isn't «nobody», the rest comes tomorrow.
    @Test
    func aNumberNewInTheBookOnceTheDayIsSpentWaitsForTheServersDay() async {
        platform.people = ["+380507654321": "@taras:spiral.md"]
        platform.remainingToday = 1
        let olena = PhoneBookNumber(contactID: "olena", number: "050 123 45 67")
        let book = FakePhoneBook(access: .limited, numbers: [olena])
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
        
        book.change(numbers: [olena, .init(contactID: "taras", number: "050 765 43 21")])
        await session.lookup.refresh()
        #expect(platform.lookups.count == 1)
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutPart(restAt: Date(timeIntervalSince1970: 1_797_984_000)))
        
        platform.remainingToday = 3000
        clock.advance(by: 12 * 60 * 60)
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(session.lookup.statePublisher.value.matches.map(\.userID) == ["@taras:spiral.md"])
    }
    
    /// Within the day only what is new in the book is asked about, and the other matches stay.
    @Test
    func aNumberNewInTheBookIsAskedAboutAloneWithinTheDay() async {
        platform.people = ["+380501234567": "@olena:spiral.md", "+380507654321": "@taras:spiral.md"]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "050 123 45 67")])
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        #expect(platform.lookups.count == 1)
        
        clock.advance(by: 60 * 60)
        book.change(numbers: [.init(contactID: "olena", number: "050 123 45 67"), .init(contactID: "taras", number: "050 765 43 21")])
        session.lookup.contactsShown()
        await session.lookup.finished()
        
        #expect(platform.lookups.last == [FakePhonePlatform.hash("+380507654321")])
        #expect(platform.lookups.count == 2)
        #expect(Set(session.lookup.statePublisher.value.matches.map(\.userID)) == ["@olena:spiral.md", "@taras:spiral.md"])
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
    }
    
    /// The round under way may have read the book before the contacts just chosen were in it.
    @Test
    func aPullDuringARoundRunsOneAfterIt() async throws {
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        let gate = Gate()
        platform.willAnswer = { if case .lookup = $0 { await gate.wait() } }
        
        session.lookup.contactsShown()
        try await eventually { platform.lookups.count == 1 }
        let pulls = [Task { await session.lookup.refresh() }, Task { await session.lookup.refresh() }]
        session.lookup.contactsShown()
        try await Task.sleep(for: .milliseconds(50))
        #expect(platform.lookups.count == 1, "never two at once")
        gate.open()
        for pull in pulls {
            await pull.value
        }
        
        #expect(platform.lookups.count == 2)
    }
    
    /// A round cut between two batches has spent the day's numbers with nothing stored.
    @Test
    func aRoundOutlivesTheScreenThatAskedForIt() async throws {
        let numbers = (0..<1500).map { PhoneBookNumber(contactID: "\($0)", number: "+38050" + String(format: "%07d", 1_000_000 + $0)) }
        platform.people = Dictionary(uniqueKeysWithValues: numbers.map { ($0.number, "@\($0.contactID):spiral.md") })
        let session = makeSession(FakePhoneBook(numbers: numbers))
        session.accept()
        let gate = Gate()
        platform.willAnswer = { if case .lookup = $0 { await gate.wait() } }
        
        let screen = Task { await session.lookup.refresh() }
        try await eventually { platform.lookups.count == 1 }
        screen.cancel()
        gate.open()
        
        try await eventually { session.lookup.statePublisher.value.lastRoundEnd != nil }
        #expect(platform.lookups.map(\.count) == [1000, 500])
        #expect(session.lookup.statePublisher.value.matches.count == 1500)
    }
    
    // MARK: - Who may look up
    
    @Test
    func anAccountThatWasNotToldSendsNothingThoughThePhoneAllowsIt() async {
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")])
        let alice = makeSession(book)
        alice.accept()
        await alice.lookup.refresh()
        #expect(platform.lookups.count == 1)
        
        let bob = makeSession(book, userID: "@bob:spiral.md")
        #expect(bob.lookup.statePublisher.value.access == .full)
        #expect(!bob.lookup.statePublisher.value.isAllowed)
        await bob.lookup.refresh()
        #expect(platform.lookups.count == 1)
        #expect(book.reads == 1)
        
        #expect(await bob.lookup.allowContacts() == .full)
        await bob.lookup.finished()
        #expect(platform.lookups.count == 2)
        #expect(book.accessRequests == 0, "the phone has it already")
        #expect(makeSession(book, userID: "@bob:spiral.md").lookup.statePublisher.value.isAllowed)
    }
    
    @Test
    func goingOnAsksTheSystemOnceAndLooks() async {
        let book = FakePhoneBook(access: .notAsked, accessGivenWhenAsked: .limited, numbers: [.init(contactID: "olena", number: "+380501234567")])
        let session = makeSession(book)
        
        #expect(await session.lookup.allowContacts() == .limited)
        await session.lookup.finished()
        
        #expect(book.accessRequests == 1)
        #expect(session.lookup.statePublisher.value.access == .limited)
        #expect(platform.lookups.count == 1)
    }
    
    @Test
    func aNoSendsNothing() async {
        let book = FakePhoneBook(access: .notAsked, accessGivenWhenAsked: .denied, numbers: [.init(contactID: "olena", number: "+380501234567")])
        let session = makeSession(book)
        #expect(await session.lookup.allowContacts() == .denied)
        await session.lookup.refresh()
        #expect(book.reads == 0)
        #expect(platform.lookups.isEmpty)
        #expect(session.lookup.statePublisher.value.lastRoundEnd == nil)
    }
    
    /// The number is the account's: whoever added it on another phone has the round here at once.
    @Test
    func theAccountsNumberDecidesWhereverItWasAdded() async {
        platform.hasNumber = false
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.lookups.isEmpty)
        
        platform.hasNumber = true
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(platform.lookups.count == 1)
    }
    
    /// The card it is shown hangs on the number, and no round reads that for it.
    @Test
    func anAccountThatWasNotToldStillLearnsOfANumberAddedOnAnotherPhone() async {
        platform.hasNumber = false
        let session = makeSession(FakePhoneBook(access: .notAsked))
        await session.number.refresh()
        #expect(session.number.statePublisher.value == .missing(isReconfirmNeeded: false))
        
        platform.hasNumber = true
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(session.number.statePublisher.value.canLookUp)
    }
    
    /// A refusal of the lookup itself: the number went after the round had read it.
    @Test
    func aNumberThatWentDuringARoundIsReadAgain() async {
        platform.people = ["+380501234567": "@olena:spiral.md"]
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.matches.count == 1)
        
        platform.lookupAnswers = [FakePhonePlatform.problem(403, "phone-number-required")]
        platform.willAnswer = { [platform] in if case .lookup = $0 { platform.hasNumber = false } }
        await session.lookup.refresh()
        #expect(session.number.statePublisher.value == .missing(isReconfirmNeeded: false))
        #expect(session.lookup.statePublisher.value.matches.isEmpty)
        #expect(session.lookup.statePublisher.value.lastRoundEnd == nil)
    }
    
    // MARK: - What goes
    
    @Test
    func aPermissionTakenAwayEmptiesTheMatchesWithoutAScreen() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md"]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")])
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.matches.count == 1)
        
        // In Settings, the app still running.
        book.change(access: .denied)
        try await eventually { session.lookup.statePublisher.value.matches.isEmpty }
        #expect(session.lookup.statePublisher.value.lastRoundEnd == nil)
        #expect(session.lookup.statePublisher.value.isPrivacyNoteAccepted)
        #expect(try ContactMatchStore(userID: Self.alice, files: storage.files).contacts().matches.isEmpty)
        
        // iOS ends the app then: the next launch finds it out by itself.
        book.change(access: .full)
        await session.lookup.refresh()
        #expect(try ContactMatchStore(userID: Self.alice, files: storage.files).contacts().matches.count == 1)
        _ = makeSession(FakePhoneBook(access: .denied))
        #expect(try ContactMatchStore(userID: Self.alice, files: storage.files).contacts().matches.isEmpty)
    }
    
    /// In Settings, no list open: the contact isn't shared any more.
    @Test
    func aContactNoLongerSharedLosesItsMatchWithoutARequest() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md", "+380507654321": "@taras:spiral.md"]
        // Written without a country code: read again with the region the round had, not the phone's.
        let olena = PhoneBookNumber(contactID: "olena", number: "050 123 45 67"), taras = PhoneBookNumber(contactID: "taras", number: "050 765 43 21")
        let book = FakePhoneBook(access: .limited, numbers: [olena, taras])
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        #expect(session.lookup.statePublisher.value.matches.count == 2)
        let requests = platform.requests.count
        
        book.change(numbers: [olena])
        try await eventually { session.lookup.statePublisher.value.matches.count == 1 }
        #expect(session.lookup.statePublisher.value.matches.first?.contactID == "olena")
        #expect(session.lookup.statePublisher.value.lastRoundEnd == .askedAboutAll)
        
        // While the app didn't run: the next session finds it out.
        let relaunched = makeSession(FakePhoneBook(numbers: []))
        try await eventually { relaunched.lookup.statePublisher.value.matches.isEmpty }
        #expect(try ContactMatchStore(userID: Self.alice, files: storage.files).contacts().matches.isEmpty)
        #expect(platform.requests.count == requests)
    }
    
    /// How iOS finds each contact is read with the book, and follows it without a request: a ring has no time to look for it.
    @Test
    func theFormIOSFindsAContactByIsKeptAndFollowsTheBook() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md", "+380507654321": "@taras:spiral.md", "+16502530000": "@john:spiral.md"]
        var numbers: [PhoneBookNumber] = [.init(contactID: "olena", number: "050 123 45 67"), .init(contactID: "taras", number: "+38 (050) 765-43-21"),
                                          .init(contactID: "john", number: "+1 650 253 0000 ext. 5")]
        let book = FakePhoneBook(numbers: numbers)
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        #expect(forms() == ["olena": "050 123 45 67", "taras": "+380507654321", "john": "+1 650 253 0000 ext. 5"])
        let requests = platform.requests.count
        let ids = Set(session.lookup.statePublisher.value.matches.map(\.id))
        
        numbers[0] = .init(contactID: "olena", number: "(050) 1234567")
        book.change(numbers: numbers)
        try await eventually { forms()["olena"] == "(050) 1234567" }
        
        // Kept by a build that didn't know of it: the next launch reads it.
        session.lookup.end()
        ContactMatchStore(userID: Self.alice, files: storage.files).update { contacts in
            contacts.matches = contacts.matches.map { ContactMatch(id: $0.id, contactID: $0.contactID, number: $0.number, userID: $0.userID) }
        }
        #expect(forms().isEmpty)
        let relaunched = makeSession(book)
        try await eventually { forms().count == 3 }
        #expect(forms()["olena"] == "(050) 1234567")
        try await eventually { Set(relaunched.lookup.statePublisher.value.matches.compactMap(\.foundAs)).count == 3 }
        #expect(Set(relaunched.lookup.statePublisher.value.matches.map(\.id)) == ids, "the same matches")
        #expect(platform.requests.count == requests)
    }
    
    /// With the contact, with the permission, and with the account.
    @Test
    func theFormGoesWithItsMatch() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md", "+380507654321": "@taras:spiral.md"]
        let olena = PhoneBookNumber(contactID: "olena", number: "050 123 45 67"), taras = PhoneBookNumber(contactID: "taras", number: "050 765 43 21")
        let book = FakePhoneBook(numbers: [olena, taras])
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        #expect(forms().count == 2)
        
        book.change(numbers: [olena])
        try await eventually { forms() == ["olena": "050 123 45 67"] }
        book.change(access: .denied)
        try await eventually { forms().isEmpty }
        let kept = try String(decoding: JSONEncoder().encode(storage.files.read(userID: Self.alice)), as: UTF8.self)
        #expect(!kept.contains("050") && !kept.contains("765"), "nowhere in the file")
        
        book.change(access: .full)
        await session.lookup.refresh()
        #expect(forms().count == 1)
        session.lookup.end()
        session.store.end(removing: true)
        #expect(storage.names.isEmpty)
        #expect(forms().isEmpty)
    }
    
    @Test
    func aNumberUnderAnotherContactKeepsItsMatch() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md"]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "050 123 45 67")])
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        
        book.change(numbers: [.init(contactID: "olena new", number: "+380 50 123 45 67"), .init(contactID: "nobody", number: "050 999 99 99")])
        try await eventually { session.lookup.statePublisher.value.matches.map(\.contactID) == ["olena new"] }
        #expect(session.lookup.statePublisher.value.matches.map(\.userID) == ["@olena:spiral.md"])
        #expect(platform.lookups.count == 1)
    }
    
    @Test
    func aBookThatCannotBeReadTakesNobodyAway() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md"]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "050 123 45 67")])
        let session = makeSession(book)
        session.accept()
        await session.lookup.refresh()
        
        let reads = book.reads
        book.change(numbers: [], isUnreadable: true)
        try await eventually { book.reads > reads }
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.lookup.statePublisher.value.matches.count == 1)
    }
    
    /// A session made before the phone's first unlock couldn't read what is kept.
    @Test
    func openingContactsReadsWhatCouldNotBeReadBefore() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md"]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "050 123 45 67")])
        let first = makeSession(book)
        first.accept()
        await first.lookup.refresh()
        let path = try storage.directory.appending(path: #require(storage.names.first)).path()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        let session = makeSession(book)
        #expect(!session.lookup.statePublisher.value.isPrivacyNoteAccepted)
        
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let requests = platform.requests.count
        session.lookup.contactsShown()
        await session.lookup.finished()
        #expect(session.lookup.statePublisher.value.isPrivacyNoteAccepted)
        #expect(session.lookup.statePublisher.value.matches.count == 1)
        #expect(platform.requests.count == requests, "a round was made today, as the store says")
    }
    
    @Test
    func nobodyIsAskedAboutOnceThePhoneBookIsForgotten() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md", "+380507654321": "@taras:spiral.md", "+380507654322": "@zoya:spiral.md"]
        let profiles = Profiles([:])
        let session = makeSession(FakePhoneBook(numbers: platform.people.map { .init(contactID: $0.value, number: $0.key) }), profiles: profiles) { $0.forgetThePhoneBook() }
        session.accept()
        await session.lookup.refresh()
        
        try await eventually { !profiles.reads.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        #expect(profiles.reads.count == 1)
    }
    
    @Test
    func whoHasNoProfileAnyMoreGoes() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md", "+380507654321": "@taras:spiral.md", "+380507654322": "@zoya:spiral.md"]
        let profiles = Profiles(["@taras:spiral.md": .refused(errcode: "M_NOT_FOUND"), "@zoya:spiral.md": .noAnswer])
        let session = makeSession(FakePhoneBook(numbers: platform.people.map { .init(contactID: $0.value, number: $0.key) }), profiles: profiles)
        session.accept()
        await session.lookup.refresh()
        
        try await eventually { session.lookup.statePublisher.value.matches.count == 2 }
        #expect(Set(session.lookup.statePublisher.value.matches.map(\.userID)) == ["@olena:spiral.md", "@zoya:spiral.md"])
        #expect(profiles.reads.count == 3)
        
        // Coming back while nothing is due reads none.
        session.lookup.contactsShown()
        await session.lookup.finished()
        try await Task.sleep(for: .milliseconds(50))
        #expect(profiles.reads.count == 3)
    }
    
    @Test
    func aSignOutStopsTheRoundAndNothingIsKept() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md"]
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        let gate = Gate()
        platform.willAnswer = { if case .lookup = $0 { await gate.wait() } }
        let round = Task { await session.lookup.refresh() }
        try await eventually { platform.lookups.count == 1 }
        
        session.number.end()
        session.lookup.end()
        session.store.end(removing: true)
        gate.open()
        await round.value
        await session.lookup.refresh()
        
        #expect(storage.names.isEmpty)
        #expect(session.lookup.statePublisher.value.matches.isEmpty)
        #expect(platform.lookups.count == 1)
        #expect(makeSession(FakePhoneBook()).lookup.statePublisher.value.isPrivacyNoteAccepted == false, "the next to sign in is told again")
    }
    
    /// The list was opened while the round of the session's start had yet to run, and the session ended before the list's turn.
    @Test
    func aLookThatStillWaitsWhenTheSessionEndsAsksNothing() async {
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.lookup.contactsShown()
        let look = session.lookup.look
        #expect(look != nil)

        session.lookup.end()
        await look?.value

        #expect(platform.requests.isEmpty)
        #expect(session.lookup.look == nil)
    }
    
    @Test
    func aNumberRemovedDuringARoundKeepsNobody() async throws {
        platform.people = ["+380501234567": "@olena:spiral.md"]
        let session = makeSession(FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        session.accept()
        let gate = Gate()
        platform.willAnswer = { if case .lookup = $0 { await gate.wait() } }
        let round = Task { await session.lookup.refresh() }
        try await eventually { platform.lookups.count == 1 }
        
        #expect(await session.number.remove())
        gate.open()
        await round.value
        
        #expect(session.lookup.statePublisher.value.matches.isEmpty)
        #expect(session.lookup.statePublisher.value.lastRoundEnd == nil)
        #expect(try ContactMatchStore(userID: Self.alice, files: storage.files).contacts().matches.isEmpty)
    }
    
    // MARK: - Helpers
    
    private static let alice = "@alice:spiral.md"
    
    /// How iOS finds each contact with a match, as it is kept.
    private func forms() -> [String: String] {
        let matches = (try? storage.files.read(userID: Self.alice).matches) ?? []
        return Dictionary(uniqueKeysWithValues: matches.compactMap { match in match.foundAs.map { (match.contactID, $0) } })
    }
    
    private func makeSession(_ book: FakePhoneBook, userID: String = Self.alice, profiles: Profiles = Profiles([:]),
                             afterProfileRead: @escaping @MainActor (ContactMatchStore) -> Void = { _ in }) -> Session {
        let store = ContactMatchStore(userID: userID, files: storage.files)
        let number = OwnPhoneNumberService(store: store) { [platform] in await platform.answer(to: $0) }
        let lookup = ContactsLookupService(number: number,
                                           phoneBook: book,
                                           normalizer: PhoneNumberNormalizer(),
                                           store: store,
                                           lookUp: { [platform] in await platform.answer(to: .lookup(hashes: $0)) },
                                           readProfile: {
                                               defer { afterProfileRead(store) }
                                               return profiles.read($0)
                                           },
                                           now: { [clock] in clock.now })
        return Session(store: store, number: number, lookup: lookup)
    }
    
    enum GoodEnd {
        case askedAboutAll, askedAboutPart
        
        var end: ContactsRoundEnd {
            switch self {
            case .askedAboutAll: .askedAboutAll
            case .askedAboutPart: .askedAboutPart(restAt: Date(timeIntervalSince1970: 1_797_984_000))
            }
        }
    }
    
    private struct Session {
        let store: ContactMatchStore
        let number: OwnPhoneNumberService
        let lookup: ContactsLookupService
        
        /// The account read what is sent, in an earlier launch.
        func accept() {
            store.update { $0.isPrivacyNoteAccepted = true }
        }
    }
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
    
    private final nonisolated class TestClock: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 1_797_940_800))
        var now: Date {
            time.withLock(\.self)
        }
        
        func advance(by interval: TimeInterval) {
            time.withLock { $0 += interval }
        }
    }
    
    private final nonisolated class Profiles: Sendable {
        private let answers: [String: SpiralContactProfileAnswer]
        private let readUserIDs = Mutex<[String]>([])
        var reads: [String] {
            readUserIDs.withLock(\.self)
        }
        
        init(_ answers: [String: SpiralContactProfileAnswer]) {
            self.answers = answers
        }
        
        func read(_ userID: String) -> SpiralContactProfileAnswer {
            readUserIDs.withLock { $0.append(userID) }
            return answers[userID] ?? .found
        }
    }
    
    private final class Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        
        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0) }
        }
        
        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }
}

private extension ContactsLookupService {
    /// Until the look under way, if any, has ended.
    func finished() async {
        await look?.value
    }
}
