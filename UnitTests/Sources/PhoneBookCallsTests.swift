//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): Spiral's calls in the iPhone's Recents as the phone book has the person. A number is given to the
// system only for somebody the phone book found and still holds; a number it hands back is that person, in the account that
// called them, or nobody; and what was donated goes with the match.
//

import CallKit
import Clocks
import Combine
import Foundation
import Intents
import MatrixRustSDK
import MatrixRustSDKMocks
import PushKit
@testable import Spiral
import Synchronization
import Testing

private nonisolated let alice = "@alice:spiral.md"
private nonisolated let bob = "@bob:spiral.md"
private nonisolated let olena = "@olena:spiral.md"
private nonisolated let olenasNumber = "+380501234567"
private nonisolated let danylo = "@danylo:spiral.md"
private nonisolated let danylosNumber = "+380671234567"
private nonisolated let omar = "@omar:spiral.md"
/// «050 123 4567» in Saudi Arabia, as Olena's in Ukraine.
private nonisolated let omarsNumber = "+966501234567"

@MainActor
struct PhoneBookCallersTests {
    private let storage = TemporaryContactMatchFiles()
    private let recentsSuite = IsolatedRecents()
    private let phoneBook = FakePhoneBook(numbers: [.init(contactID: "olena", number: olenasNumber), .init(contactID: "danylo", number: danylosNumber)])
    private let olenasMatch = ContactMatch(id: "match-olena", contactID: "olena", number: olenasNumber, userID: olena)
    private let danylosMatch = ContactMatch(id: "match-danylo", contactID: "danylo", number: danylosNumber, userID: danylo)
    
    private var recents: CallKitRoomRouting {
        recentsSuite.routing
    }
    
    private var calls: MatchedCalls {
        recents.matchedCalls
    }

    private var callers: PhoneBookCallers {
        PhoneBookCallers(files: storage.files, phoneBook: phoneBook, limit: .seconds(30))
    }
    
    // MARK: - Whose number is given
    
    @Test
    func somebodyFoundHasTheBooksNumberAndName() {
        keep([olenasMatch, danylosMatch], of: alice)
        #expect(caller(olena, of: alice) == PhoneBookCaller(matchID: "match-olena", number: olenasNumber, contactID: "olena", name: "Name of olena"))
    }
    
    @Test
    func nobodyElseHasOne() {
        keep([olenasMatch], of: alice)
        #expect(caller("@stranger:spiral.md", of: alice) == nil)
        #expect(caller(olena, of: bob) == nil, "found for another account only")
    }
    
    /// iOS ends the app when the permission is taken away, and the next ring may come before anything forgot the matches.
    @Test
    func withoutThePermissionNobodyHasOne() {
        keep([olenasMatch], of: alice)
        phoneBook.change(access: .denied)
        #expect(caller(olena, of: alice) == nil)
        #expect(callBack(olenasNumber) == .noAccess(isRefused: true))
    }
    
    /// A tapped contact card: they may well be here, so «can't find this person» would be untrue.
    @Test(arguments: [(PhoneBookAccess.denied, true), (.notAsked, false)])
    func withoutThePermissionATapOnACardSaysThereIsNone(access: PhoneBookAccess, isRefused: Bool) {
        phoneBook.change(access: access)
        guard case .noContactsAccess(isRefused)? = appCallBack(number: "+380441112233") else {
            Issue.record("the person hears something else")
            return
        }
    }
    
    /// The match stays until the next round.
    @Test
    func aContactDeletedOrChangedSinceCountsNoMore() {
        keep([olenasMatch], of: alice)
        phoneBook.change(numbers: [.init(contactID: "olena", number: "+380509999999")])
        #expect(caller(olena, of: alice) == nil)
        #expect(callBack(olenasNumber) == .nobody)
        phoneBook.change(numbers: [.init(contactID: "somebody-else", number: olenasNumber)])
        #expect(caller(olena, of: alice) == nil, "the number is another contact's now")
    }
    
    @Test
    func aPhoneBookThatCannotBeReadGivesNothing() {
        keep([olenasMatch], of: alice)
        phoneBook.change(isUnreadable: true)
        #expect(caller(olena, of: alice) == nil)
    }
    
    /// Seen on iOS 27.2 with the region US: «+380501234567» doesn't find a contact written «050 123 45 67», «050 123 45 67» does.
    @Test
    func aNumberOfAnotherCountryWithoutItsCodeIsGivenAsItIsWritten() {
        keep([olenasMatch], of: alice)
        phoneBook.change(numbers: [.init(contactID: "olena", number: "044 111 22 33"), .init(contactID: "olena", number: "050 123 45 67")])
        #expect(caller(olena, of: alice) == PhoneBookCaller(matchID: "match-olena", number: "050 123 45 67", contactID: "olena", name: "Name of olena"))
        #expect(callBack("050 123 45 67") == .person(personID: olena, accountID: alice), "and is them when it comes back")
        #expect(callBack(olenasNumber) == .person(personID: olena, accountID: alice))
        #expect(callBack("044 111 22 33") == .nobody, "their other number found nobody")
    }
    
    /// Each question to a big book takes some two tenths of a second, and a ring has half of one.
    @Test(arguments: [(olenasNumber, olenasNumber), ("+38 (050) 123-45-67", olenasNumber), ("050 123 45 67", "050 123 45 67"), ("380501234567", "380501234567"),
                      ("+380501234567,123", "+380501234567,123")])
    func aRingAsksThePhoneBookOnce(written: String, foundAs: String) {
        phoneBook.change(numbers: [.init(contactID: "olena", number: "044 111 22 33"), .init(contactID: "olena", number: written)])
        // As iOS finds one with its country's code, however it is written.
        phoneBook.change(region: written.hasPrefix("+38 ") ? "UA" : nil)
        keep([olenasMatch(foundAs: foundAs)], of: alice)
        #expect(caller(olena, of: alice) == PhoneBookCaller(matchID: "match-olena", number: foundAs, contactID: "olena", name: "Name of olena"))
        #expect(phoneBook.questions == 1)
        #expect(callBack(foundAs) == .person(personID: olena, accountID: alice))
        #expect(phoneBook.questions == 2, "nor does a tap on the row ask twice")
    }
    
    /// Kept before a round had read the form.
    @Test
    func withoutTheFormARingFindsItStill() {
        keep([olenasMatch], of: alice)
        phoneBook.change(numbers: [.init(contactID: "olena", number: "050 123 45 67")])
        #expect(caller(olena, of: alice)?.number == "050 123 45 67")
        #expect(phoneBook.questions == 3)
    }
    
    /// The book changed since the round, and the app hasn't run.
    @Test(arguments: [("+380509999999", nil), ("+966 50 123 4567", nil), ("0501234567", "0501234567"), (olenasNumber, olenasNumber)] as [(String, String?)])
    func aContactChangedSinceTheRoundIsLookedForAgain(now written: String, expected: String?) {
        keep([olenasMatch(foundAs: "050 123 45 67")], of: alice)
        // Read by this country the old form is the second number.
        phoneBook.change(numbers: [.init(contactID: "olena", number: written)], region: "SA")
        #expect(caller(olena, of: alice)?.number == expected)
        #expect(callBack("050 123 45 67") == .nobody || expected != nil)
    }
    
    @Test
    func aContactGoneSinceTheRoundNamesNobodyElse() {
        keep([olenasMatch(foundAs: "050 123 45 67")], of: alice)
        phoneBook.change(numbers: [.init(contactID: "omar", number: "050 123 45 67")])
        #expect(caller(olena, of: alice) == nil)
        #expect(callBack("050 123 45 67", contactID: "omar") == .nobody)
        phoneBook.change(numbers: [])
        #expect(caller(olena, of: alice) == nil)
    }
    
    /// Her number as it is written is his in this country, and iOS would show the call as his. Her own card is hers all the same.
    @Test(arguments: [nil, "050 123 45 67"])
    func aNumberIOSReadsAsSomebodyElsesIsNotGiven(foundAs: String?) {
        keep([olenasMatch(foundAs: foundAs)], of: alice)
        phoneBook.change(numbers: [.init(contactID: "olena", number: "050 123 45 67"), .init(contactID: "omar", number: omarsNumber)], region: "SA")
        #expect(caller(olena, of: alice) == nil)
        #expect(callBack("050 123 45 67", contactID: "olena") == .person(personID: olena, accountID: alice))
    }
    
    /// Which of the two iOS shows is its own to say.
    @Test
    func twoContactsWithOneNumberNameNeither() {
        keep([olenasMatch, ContactMatch(id: "match-work", contactID: "olena-work", number: olenasNumber, userID: olena)], of: alice)
        phoneBook.change(numbers: [.init(contactID: "olena", number: olenasNumber), .init(contactID: "olena-work", number: olenasNumber)])
        #expect(caller(olena, of: alice) == PhoneBookCaller(matchID: "match-olena", number: olenasNumber, contactID: nil, name: nil))
        #expect(callBack(olenasNumber) == .person(personID: olena, accountID: alice), "one person all the same")
    }
    
    /// Their rows stay one.
    @Test
    func somebodyWithTwoNumbersKeepsTheOneTheyWereCalledUnder() {
        let second = ContactMatch(id: "match-second", contactID: "olena", number: "+380631112233", userID: olena)
        keep([olenasMatch, second], of: alice)
        phoneBook.change(numbers: [.init(contactID: "olena", number: olenasNumber), .init(contactID: "olena", number: second.number)])
        calls.note(second.id, userID: alice)
        #expect(caller(olena, of: alice)?.number == second.number)
    }
    
    /// A number can't say which account its row is of.
    @Test
    func ofTwoAccountsThatFoundThemTheFirstToCallHasTheNumber() {
        keep([olenasMatch], of: alice)
        keep([ContactMatch(id: "match-of-bob", contactID: "olena", number: olenasNumber, userID: olena)], of: bob)
        #expect(caller(olena, of: bob) != nil, "nobody called yet")
        calls.note("match-of-bob", userID: bob)
        #expect(caller(olena, of: alice) == nil)
        #expect(caller(olena, of: bob) != nil)
        #expect(callBack(olenasNumber) == .person(personID: olena, accountID: bob), "its rows are Bob's, though Alice is on screen")
    }
    
    // MARK: - Whom a number is
    
    @Test(arguments: [olenasNumber, "+380 50 123 45 67", "050 123 45 67", "(050) 123-45-67"])
    func aNumberAsItIsWrittenInTheBookIsItsPerson(written: String) {
        keep([danylosMatch, olenasMatch], of: alice)
        phoneBook.change(region: "UA")
        #expect(callBack(written) == .person(personID: olena, accountID: alice))
    }
    
    @Test(arguments: ["+380441112233", "044 111 22 33", "+48501234567", "112", ""])
    func anybodyElsesNumberIsNobody(written: String) {
        keep([olenasMatch], of: alice)
        #expect(callBack(written) == .nobody)
    }
    
    /// Two contacts, each written as their own country writes it; the phone's is another, or one of the two.
    @Test(arguments: [nil, "SA", "UA"])
    func theSameDigitsInAnotherCountryRingNoStranger(region: String?) {
        keep([olenasMatch], of: alice)
        phoneBook.change(numbers: [.init(contactID: "olena", number: olenasNumber), .init(contactID: "omar", number: omarsNumber)], region: region)
        #expect(callBack("050 123 4567", contactID: "omar") == (region == "UA" ? .person(personID: olena, accountID: alice) : .nobody))
        phoneBook.change(numbers: [.init(contactID: "olena", number: olenasNumber), .init(contactID: "omar", number: "050 123 4567")])
        if region != "UA" {
            #expect(callBack("050 123 4567", contactID: "omar") == .nobody, "Omar isn't on Spiral, and Olena isn't who was tapped")
            #expect(callBack("050 123 4567") == .nobody)
        }
        #expect(callBack(olenasNumber) == .person(personID: olena, accountID: alice))
    }
    
    /// Both are here: each card is its own person's.
    @Test
    func theSameDigitsInTwoCountriesAreEachTheirOwn() {
        keep([olenasMatch, ContactMatch(id: "match-omar", contactID: "omar", number: omarsNumber, userID: omar)], of: alice)
        phoneBook.change(numbers: [.init(contactID: "olena", number: "+380 50 123 45 67"), .init(contactID: "omar", number: "050 123 4567")], region: "SA")
        #expect(callBack("050 123 4567") == .person(personID: omar, accountID: alice))
        #expect(callBack("+380 50 123 45 67") == .person(personID: olena, accountID: alice))
        #expect(caller(omar, of: alice)?.contactID == "omar")
        #expect(caller(olena, of: alice)?.contactID == "olena")
    }
    
    /// As people write them: a country's code without its plus, an extension after the number.
    @Test(arguments: [("380501234567", olenasNumber), ("380 50 123-45-67", olenasNumber), ("+380501234567,123", olenasNumber), ("050 123 45 67 ext. 89", olenasNumber),
                      ("(650) 253-0000 ext. 5", "+16502530000"), ("(650) 253-0000 x512", "+16502530000"), ("+1 650 253 0000;ext=5", "+16502530000"), ("1 (650) 253-0000", "+16502530000")])
    func aNumberWithAnExtensionOrACodeWithoutAPlusIsItsPersonBothWays(written: String, number: String) {
        keep([ContactMatch(id: "match-olena", contactID: "olena", number: number, userID: olena)], of: alice)
        phoneBook.change(numbers: [.init(contactID: "olena", number: written)])
        #expect(caller(olena, of: alice)?.number == written, "iOS finds the contact by it")
        #expect(callBack(written) == .person(personID: olena, accountID: alice))
        #expect(callBack(number) == .person(personID: olena, accountID: alice))
    }
    
    /// A failure isn't «User not found».
    @Test
    func aPhoneBookThatCannotBeReadIsUnclear() {
        keep([olenasMatch], of: alice)
        phoneBook.change(isUnreadable: true)
        #expect(callBack(olenasNumber) == .unclear)
    }
    
    @Test
    func theCardOfSomebodySeveralAccountsFoundCallsFromTheOneOnScreen() {
        keep([olenasMatch], of: alice)
        keep([ContactMatch(id: "match-of-bob", contactID: "olena", number: olenasNumber, userID: olena)], of: bob)
        #expect(callBack(olenasNumber, accountIDs: [bob, alice]) == .person(personID: olena, accountID: bob))
        #expect(callBack(olenasNumber, matchID: "match-olena", accountIDs: [bob, alice]) == .person(personID: olena, accountID: alice), "a donated call names its match")
    }
    
    /// The number moved, and one account hasn't looked since.
    @Test
    func aNumberThatIsTwoPeopleIsNeither() {
        keep([olenasMatch], of: alice)
        keep([ContactMatch(id: "match-of-bob", contactID: "olena", number: olenasNumber, userID: danylo)], of: bob)
        calls.note("match-olena", userID: alice)
        calls.note("match-of-bob", userID: bob)
        #expect(callBack(olenasNumber) == .unclear)
    }
    
    @Test
    func aMatchThatEndedIsNobody() {
        keep([olenasMatch], of: alice)
        ContactMatchStore(userID: alice, files: storage.files).forgetThePhoneBook()
        #expect(callBack(olenasNumber, matchID: "match-olena") == .nobody)
    }
    
    /// Before the phone's first unlock, say: nobody can be told from it.
    @Test
    func aStoreThatCannotBeReadIsUnclear() throws {
        keep([olenasMatch], of: alice)
        let path = try storage.directory.appending(path: #require(storage.names.first)).path()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        #expect(callBack(olenasNumber) == .unclear)
        #expect(caller(olena, of: alice) == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
    
    @Test
    func aPhoneBookThatHangsHoldsNoRing() {
        keep([olenasMatch], of: alice)
        let slow = PhoneBookCallers(files: storage.files, phoneBook: SlowPhoneBook(), limit: .milliseconds(20))
        #expect(slow.caller(olena, of: alice, amongAccounts: [alice], calls: calls) == nil)
        #expect(slow.callBack(number: olenasNumber, matchID: nil, contactID: nil, accountIDs: [alice], calls: calls) == .unclear)
    }
    
    // MARK: - From the system's intent
    
    @Test(arguments: [true, false])
    func aTapOnTheContactCardCallsThePerson(isVoice: Bool) {
        keep([olenasMatch], of: alice)
        phoneBook.change(region: "UA")
        guard case .person(olena, alice, let isVoiceCall)? = appCallBack(number: "050 123 45 67", capability: isVoice ? .audioCall : .videoCall) else {
            Issue.record("the number isn't a person to call")
            return
        }
        #expect(isVoiceCall == isVoice)
    }
    
    /// iOS offers Spiral on the card of every contact with a number.
    @Test
    func aTapOnTheCardOfSomebodyNotFoundCallsNobody() {
        keep([olenasMatch], of: alice)
        guard case .nobodyFound? = appCallBack(number: "+380441112233") else {
            Issue.record("somebody was called")
            return
        }
    }
    
    @Test
    func onlyANumberIsReadAsOne() {
        #expect(PhoneBookCallers.isNumber(INPersonHandle(value: olenasNumber, type: .phoneNumber)))
        #expect(PhoneBookCallers.isNumber(INPersonHandle(value: "(050) 123", type: .unknown)))
        #expect(!PhoneBookCallers.isNumber(INPersonHandle(value: "@380:spiral.md", type: .unknown)))
        #expect(!PhoneBookCallers.isNumber(INPersonHandle(value: "!380:spiral.md|\(alice)", type: .unknown)))
        #expect(!PhoneBookCallers.isNumber(INPersonHandle(value: nil, type: .phoneNumber)))
        #expect(!PhoneBookCallers.isNumber(nil))
    }
    
    // MARK: - Whom a call from here is with
    
    @Test
    func aDirectChatIsWithItsOnePerson() {
        #expect(personCalled(isDM: true, others: [(olena, .join)]) == olena)
        #expect(personCalled(isDM: true, others: [(olena, .join), ("@assistant-alice:spiral.md", .join)]) == olena, "an assistant beside them")
        #expect(personCalled(isDM: true, others: [("@assistant-alice:spiral.md", .join)]) == nil)
        #expect(personCalled(isDM: true, others: [(olena, .leave)]) == nil)
        #expect(personCalled(isDM: false, others: [(olena, .join)]) == nil, "a group")
        #expect(personCalled(isDM: true, others: [(olena, .join), (danylo, .join)]) == nil)
    }
    
    // MARK: - What was donated
    
    @Test
    func aDonatedCallHasTheBooksNumberAndGoesByItsMatch() throws {
        let caller = PhoneBookCaller(matchID: "match-olena", number: olenasNumber, contactID: "olena", name: "Olena")
        let interaction = CallDonations.interaction(with: caller, displayName: "olena.k", isVoiceCall: true, direction: .outgoing)
        #expect(interaction.groupIdentifier == "match-olena")
        #expect(interaction.direction == .outgoing)
        let person = try #require((interaction.intent as? INStartCallIntent)?.contacts?.first)
        #expect(person.personHandle?.value == olenasNumber)
        #expect(person.personHandle?.type == .phoneNumber)
        #expect(person.contactIdentifier == "olena")
        #expect(person.displayName == "Olena")
        #expect(person.customIdentifier == "match-olena", "neither the chat nor the person's ID goes with a number")
        #expect(person.image == nil)
    }
    
    @Test
    func theDonatedCallsOfAMatchThatEndedAreDeletedUntilTheSystemHasThem() async {
        calls.note("one", userID: alice)
        calls.note("two", userID: alice)
        calls.note("three", userID: bob)
        calls.end(of: alice, except: ["two"])
        #expect(calls.matchIDs(of: alice) == ["two"])
        #expect(calls.donationsToDelete == ["one"])
        
        await CallDonations.deleteOwed(in: calls) { _ in throw CocoaError(.featureUnsupported) }
        #expect(calls.donationsToDelete == ["one"], "asked again at the next launch")
        
        recents.clear(userID: alice)
        #expect(calls.matchIDs(of: alice).isEmpty)
        #expect(calls.matchIDs(of: bob) == ["three"], "another account's stay")
        var deleted: [String] = []
        await CallDonations.deleteOwed(in: calls) { deleted.append($0) }
        #expect(deleted == ["one", "two"])
        #expect(calls.donationsToDelete.isEmpty)
        
        recents.clearAll()
        #expect(calls.donationsToDelete == ["three"], "a forgotten PIN")
    }
    
    @Test
    func nothingKeptForRecentsHoldsANumberOrAPerson() throws {
        calls.note("match-olena", userID: alice)
        calls.note("match-danylo", userID: alice)
        calls.end(of: alice, except: ["match-danylo"])
        let kept = try "\(#require(recentsSuite.defaults?.persistentDomain(forName: recentsSuite.suiteName)))"
        #expect(kept.contains("match-olena") && kept.contains("match-danylo"))
        #expect(!kept.contains("1234567") && !kept.contains(olena) && !kept.contains(danylo))
    }
    
    @Test
    func noDescriptionTellsWhoItIs() {
        let caller = PhoneBookCaller(matchID: "match-olena", number: olenasNumber, contactID: "olena", name: "Olena")
        let contact = PhoneBookContact(id: "olena", name: "Olena")
        let match = olenasMatch(foundAs: "050 123 45 67")
        for text in ["\(match)", String(reflecting: match), "\(caller)", String(reflecting: caller), "\(contact)", String(reflecting: contact), "\(PhoneBookCallBack.person(personID: olena, accountID: alice))"] {
            #expect(!text.lowercased().contains("olena") && !text.contains("380") && !text.contains("050"))
        }
    }
    
    // MARK: - Helpers
    
    private func keep(_ matches: [ContactMatch], of userID: String) {
        ContactMatchStore(userID: userID, files: storage.files).update { $0.matches = matches }
    }
    
    private func olenasMatch(foundAs: String?) -> ContactMatch {
        ContactMatch(id: "match-olena", contactID: "olena", number: olenasNumber, userID: olena, foundAs: foundAs)
    }
    
    private func caller(_ personID: String, of accountID: String) -> PhoneBookCaller? {
        callers.caller(personID, of: accountID, amongAccounts: [alice, bob], calls: calls)
    }
    
    private func callBack(_ number: String, matchID: String? = nil, contactID: String? = nil, accountIDs: [String] = [alice, bob]) -> PhoneBookCallBack {
        callers.callBack(number: number, matchID: matchID, contactID: contactID, accountIDs: accountIDs, calls: calls)
    }
    
    private func appCallBack(number: String, capability: INCallCapability = .audioCall) -> AppCoordinator.CallBack? {
        let person = INPerson(personHandle: INPersonHandle(value: number, type: .phoneNumber),
                              nameComponents: nil, displayName: nil, image: nil, contactIdentifier: "olena", customIdentifier: nil)
        let intent = INStartCallIntent(callRecordFilter: nil, callRecordToCallBack: nil, audioRoute: .unknown,
                                       destinationType: .normal, contacts: [person], callCapability: capability)
        return AppCoordinator.callBack(for: intent, roomRouting: recents, phoneBookCallers: callers, signedInUserIDs: [alice, bob])
    }
    
    private func personCalled(isDM: Bool, others: [(userID: String, membership: MembershipState)]) -> String? {
        let members = [RoomMemberProxyMock(with: .init(userID: alice, membership: .join))]
            + others.map { RoomMemberProxyMock(with: .init(userID: $0.userID, membership: $0.membership)) }
        let info = RoomInfoProxyMock()
        info.isDM = isDM
        info.heroes = []
        info.joinedMembersCount = members.count { $0.membership == .join }
        return PhoneBookCallers.personCalled(roomInfo: info, members: members, ownUserID: alice)
    }
}

/// Contacts' own service that doesn't answer.
private final nonisolated class SlowPhoneBook: PhoneBookProtocol {
    let access = PhoneBookAccess.full
    
    var changesPublisher: AnyPublisher<Void, Never> {
        Empty().eraseToAnyPublisher()
    }
    
    func requestAccess() async -> PhoneBookAccess {
        access
    }
    
    func numbers() async throws -> [PhoneBookNumber] {
        []
    }
    
    func names(ofContacts contactIDs: Set<String>) async throws -> [String: String] {
        [:]
    }
    
    func numbers(ofContact contactID: String) throws -> [String] {
        []
    }
    
    func contacts(withNumber number: String) throws -> [PhoneBookContact] {
        Thread.sleep(forTimeInterval: 0.5)
        return []
    }
}

// MARK: - What CallKit is told

@Suite(.timeLimit(.minutes(2)))
@MainActor
final class PhoneBookCallKitTests {
    private let storage = TemporaryContactMatchFiles()
    private let recentsSuite = IsolatedRecents()
    private let phoneBook = FakePhoneBook(numbers: [.init(contactID: "olena", number: olenasNumber)])
    private let olenasMatch = ContactMatch(id: "match-olena", contactID: "olena", number: olenasNumber, userID: olena)
    private let callProvider = CXProviderMock(.init())
    private let callController = RecordingCalls()
    private let sessions = CurrentValueSubject<[UserSessionProtocol], Never>([])
    private let lookup = CurrentValueSubject<ContactsLookupState, Never>(.init(access: .full))
    private let clock = TestClock()
    private let notificationCenter = UserNotificationCenterMock()
    private let room = JoinedRoomProxyMock(.init(id: "!room:example.com", hasOngoingCall: true))
    private var userIDs = [alice]
    private var actions: [String] = []
    private var actionsCancellable: AnyCancellable?
    private lazy var service = makeService()
    
    private var recents: CallKitRoomRouting {
        recentsSuite.routing
    }
    
    private var calls: MatchedCalls {
        recents.matchedCalls
    }
    
    // MARK: - The ring
    
    @Test
    func aRingOfSomebodyFoundIsTheContacts() async throws {
        olenaIsFound()
        let ring = try await ring(from: olena)
        expectOlena(ring.update)
        #expect(ring.update.localizedCallerName == "Name of olena")
        #expect(callProvider.configuration.supportedHandleTypes == Self.numbersToo)
    }
    
    @Test
    func aRingOfAnybodyElseIsAsItWas() async throws {
        olenaIsFound()
        let ring = try await ring(from: "@tester:spiral.md")
        #expect(ring.update.remoteHandle?.type == .generic)
        #expect(ring.update.remoteHandle?.value == "@tester:spiral.md")
        #expect(ring.update.localizedCallerName == "Tester")
    }
    
    /// Its row is the group's, not a person's of it.
    @Test
    func aGroupsRingByAContactIsTheGroups() async throws {
        olenaIsFound()
        let ring = try await ring(from: olena, isDM: false)
        #expect(ring.update.remoteHandle?.type == .generic)
        #expect(ring.update.remoteHandle?.value == olena)
        #expect(ring.update.localizedCallerName == "welcome — Tester")
        #expect(calls.matchIDs(of: alice).isEmpty)
    }
    
    @Test
    func aMissedCallIsInTheContactsRow() async throws {
        olenaIsFound()
        let missed = try await ring(from: olena, lifetime: 0)
        expectOlena(missed.update)
        #expect(missed.update.localizedCallerName == "Name of olena")
    }
    
    /// The push delivered twice writes a row too.
    @Test
    func aRedeliveredRingIsInTheContactsRow() async throws {
        olenaIsFound()
        _ = try await ring(from: olena)
        let second = try await ring(from: olena)
        #expect(callProvider.reportNewIncomingCallWithUpdateCompletionCallsCount == 2)
        expectOlena(second.update)
    }
    
    /// Before any session is live: a ring on a locked phone starts the app.
    @Test
    func aRingAtAColdLaunchIsTheContactsToo() async throws {
        ContactMatchStore(userID: alice, files: storage.files).update { [olenasMatch] in $0.matches = [olenasMatch] }
        try await expectOlena(ring(from: olena).update)
    }
    
    // MARK: - A ring the system refused
    
    /// Somebody blocked in the iPhone: nothing here says that they called, and they hear an unanswered call. The next ring rings.
    @Test
    func aRingOfSomebodyBlockedInTheIPhoneIsSilent() async throws {
        olenaIsFound()
        refuse(.filteredByBlockList)
        try await expectOlena(ring(from: olena).update)
        try await settle()
        #expect(actions.isEmpty, "no ring in the app, and nobody is told of one")
        #expect(!service.hasCallInProgress)
        #expect(service.ringsCallKitRefused.isEmpty)
        
        await clock.advance(by: .seconds(100))
        try await settle()
        #expect(!notificationCenter.addCalled, "no «Missed call»")
        #expect(!room.declineCallNotificationIDCalled, "a decline would tell them")
        
        _ = try await ring(from: olena)
        #expect(actions.isEmpty && !notificationCenter.addCalled, "a push of it again is nothing either")
        
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in completion(nil) }
        _ = try await ring(from: "@tester:spiral.md", notification: "$next", roomID: "!other:spiral.md")
        #expect(service.hasCallInProgress, "the blocked one holds up nobody's ring")
        #expect(!notificationCenter.addCalled)
    }
    
    /// It came too late, or while another chat rings.
    @Test(arguments: [(CXErrorCodeIncomingCallError.Code.filteredByBlockList, 0), (.filteredByDoNotDisturb, 1)], [true, false])
    func aCallMissedAtOnceSaysSoUnlessItsCallerIsBlocked(refusal: (reason: CXErrorCodeIncomingCallError.Code, notices: Int), isLate: Bool) async throws {
        olenaIsFound()
        if !isLate { _ = try await ring(from: "@tester:spiral.md", notification: "$first", roomID: "!other:spiral.md") }
        refuse(refusal.reason)
        _ = try await ring(from: olena, lifetime: isLate ? 0 : 30)
        try await settle()
        #expect(notificationCenter.addCallsCount == refusal.notices)
        #expect(service.hasCallInProgress == !isLate, "the other ring rings on")
    }
    
    /// Under a Focus it rings in the app, and the call answered there is the contact's.
    @Test
    func aRingAFocusSilencedRingsInTheAppAndItsAnswerKeepsTheNumber() async throws {
        olenaIsFound()
        refuse(.filteredByDoNotDisturb)
        let ring = try await ring(from: olena)
        try await settle()
        #expect(actions == ["ring !room:example.com", "received"])
        service.handleInAppRingDecision(roomID: "!room:example.com", accepted: true)
        await service.setupCallSession(roomID: "!room:example.com", roomDisplayName: "olena.k", isVoiceCall: true, userID: alice, personID: olena)
        let start = try #require(callController.starts.last)
        #expect(start.callUUID == ring.uuid)
        #expect(start.handle.type == .phoneNumber && start.handle.value == olenasNumber)
        #expect(start.contactIdentifier == "olena")
    }
    
    // MARK: - Once for each call
    
    /// The phone book was slow at the first report, which went out as anybody's; it is quick after. All of the call stays in that row.
    @Test
    func aPushRepeatedAfterASlowLookupStaysInTheRingsRow() async throws {
        olenaIsFound()
        service = makeService(phoneBook: SlowOnce(phoneBook), limit: .milliseconds(200))
        let first = try await ring(from: olena)
        #expect(first.update.remoteHandle?.type == .generic, "precondition: the ring didn't wait")
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await ring(from: olena).update.remoteHandle?.type == .generic, "the ring's own push again")
        
        answer(first.uuid)
        #expect(try await ring(from: olena).update.remoteHandle?.type == .generic, "the call's")
        #expect(try await ring(from: olena, notification: "$again").update.remoteHandle?.type == .generic, "a ring kept for the call without its screen")
        await service.setupCallSession(roomID: "!room:example.com", roomDisplayName: "olena.k", isVoiceCall: true, userID: alice, personID: olena)
        #expect(try await ring(from: olena, notification: "$third").update.remoteHandle?.type == .generic, "a ring into the call")
        #expect(calls.matchIDs(of: alice).isEmpty)
    }
    
    /// Their number is found at the first report and stays, whatever the phone book does after.
    @Test
    func aPushRepeatedWhileThePhoneBookDoesNotAnswerStaysTheContacts() async throws {
        olenaIsFound()
        _ = try await ring(from: olena)
        phoneBook.change(isUnreadable: true)
        try await expectOlena(ring(from: olena).update)
    }
    
    // MARK: - The call
    
    @Test
    func anAnsweredCallStaysTheContactsThroughItsCamera() async throws {
        olenaIsFound()
        let ring = try await ring(from: olena)
        await service.setupCallSession(roomID: "!room:example.com", roomDisplayName: "olena.k", isVoiceCall: true, userID: alice, personID: olena)
        let answered = try #require(lastUpdate(of: ring.uuid))
        expectOlena(answered)
        service.updateCallVideoState(hasVideo: true, callKitID: ring.uuid)
        let update = try #require(lastUpdate(of: ring.uuid))
        #expect(update.hasVideo)
        expectOlena(update)
        #expect(update.localizedCallerName == "Name of olena")
    }
    
    @Test
    func aCallToSomebodyFoundIsPlacedToTheContact() async throws {
        olenaIsFound()
        let callKitID = try await callOlena()
        let start = try #require(callController.starts.last)
        #expect(start.handle.type == .phoneNumber)
        #expect(start.handle.value == olenasNumber)
        #expect(start.contactIdentifier == "olena")
        try expectOlena(#require(lastUpdate(of: callKitID)))
        #expect(calls.matchIDs(of: alice) == ["match-olena"])
    }
    
    @Test(arguments: [nil, "@stranger:spiral.md"] as [String?])
    func aCallToAGroupOrSomebodyNotFoundIsAsItWas(personID: String?) async throws {
        olenaIsFound()
        await service.setupCallSession(roomID: "!room:example.com", roomDisplayName: "Team", isVoiceCall: true, userID: alice, personID: personID)
        let start = try #require(callController.starts.last)
        #expect(start.handle.type == .generic)
        #expect(start.handle.value == "!room:example.com")
        #expect(start.contactIdentifier == nil)
    }
    
    /// Two accounts found them: a number's row can't name the second, whose handle does.
    @Test
    func theSecondAccountsCallKeepsTheHandleThatNamesIt() async throws {
        olenaIsFound()
        userIDs = [alice, bob]
        ContactMatchStore(userID: bob, files: storage.files).update { $0.matches = [ContactMatch(id: "bobs", contactID: "olena", number: olenasNumber, userID: olena)] }
        try await expectOlena(ring(from: olena).update)
        let bobs = try await ring(from: olena, to: bob, notification: "$bob", roomID: "!bobs:spiral.md", lifetime: 0)
        #expect(bobs.update.remoteHandle?.type == .generic)
        #expect(bobs.update.remoteHandle?.value == "!bobs:spiral.md|\(bob)")
    }
    
    // MARK: - The match ends
    
    @Test
    func aMatchThatEndsInTheCallTakesItsNumberBack() async throws {
        olenaIsFound()
        let callKitID = try await callOlena()
        
        lookup.value.matches = []
        
        let update = try #require(lastUpdate(of: callKitID))
        #expect(update.remoteHandle?.type == .generic)
        #expect(update.remoteHandle?.value == "!room:example.com")
        #expect(update.localizedCallerName == "olena.k")
        #expect(calls.matchIDs(of: alice).isEmpty)
        #expect(calls.donationsToDelete == ["match-olena"])
        #expect(callProvider.configuration.supportedHandleTypes == Self.noNumbers, "nobody found any more: Spiral leaves the contact cards")
        
        service.updateCallVideoState(hasVideo: true, callKitID: callKitID)
        #expect(lastUpdate(of: callKitID)?.remoteHandle?.type == .generic, "it doesn't come back")
    }
    
    @Test
    func aMatchThatEndsLeavesTheOthersCallsAlone() async throws {
        olenaIsFound()
        let callKitID = try await callOlena()
        let updates = callProvider.reportCallWithUpdatedCallsCount
        lookup.value.matches = [olenasMatch, ContactMatch(id: "new", contactID: "danylo", number: danylosNumber, userID: danylo)]
        lookup.value.matches = [olenasMatch]
        #expect(callProvider.reportCallWithUpdatedCallsCount == updates)
        try expectOlena(#require(lastUpdate(of: callKitID)))
        #expect(callProvider.configuration.supportedHandleTypes == Self.numbersToo)
    }
    
    /// Hold & Accept, the camera while held, the swap back: each call keeps its own contact.
    @Test
    func aHeldCallKeepsItsNumberThroughTheSwap() async throws {
        let held = try await olenaHeldForDanylo()
        #expect(service.heldCallPublisher.value?.roomID == "!room:example.com")
        service.updateCallVideoState(hasVideo: true, callKitID: held.danylo)
        #expect(lastUpdate(of: held.danylo)?.remoteHandle?.value == danylosNumber)
        resume(held.olena)
        #expect(service.heldCallPublisher.value?.roomID == "!danylo:spiral.md")
        service.updateCallVideoState(hasVideo: true, callKitID: held.olena)
        let update = try #require(lastUpdate(of: held.olena))
        #expect(update.hasVideo)
        expectOlena(update)
    }
    
    @Test
    func aMatchThatEndsWhileItsCallIsHeldTakesOnlyThatNumberBack() async throws {
        let held = try await olenaHeldForDanylo()
        lookup.value.matches = [danylosMatch]
        let update = try #require(lastUpdate(of: held.olena))
        #expect(update.remoteHandle?.type == .generic && update.remoteHandle?.value == "!room:example.com")
        #expect(update.localizedCallerName == "olena.k")
        #expect(lastUpdate(of: held.danylo)?.remoteHandle?.value == danylosNumber)
        resume(held.olena)
        service.updateCallVideoState(hasVideo: true, callKitID: held.olena)
        #expect(lastUpdate(of: held.olena)?.remoteHandle?.value == "!room:example.com", "the same row")
    }
    
    /// The ring goes on as anybody's.
    @Test
    func aMatchThatEndsWhileItRingsTakesItsNumberBack() async throws {
        olenaIsFound()
        let ring = try await ring(from: olena)
        lookup.value.matches = []
        let update = try #require(lastUpdate(of: ring.uuid))
        #expect(update.remoteHandle?.type == .generic && update.remoteHandle?.value == olena)
        #expect(update.localizedCallerName == "Tester")
        #expect(service.hasCallInProgress)
        #expect(try await self.ring(from: olena).update.remoteHandle?.type == .generic, "and its push again")
    }
    
    /// What is said as the match ends and what a camera says after is one row.
    @Test
    func aMatchThatEndsInAnAnsweredCallLeavesItTheHandleItsUpdatesUse() async throws {
        olenaIsFound()
        let ring = try await ring(from: olena)
        answer(ring.uuid)
        await service.setupCallSession(roomID: "!room:example.com", roomDisplayName: "olena.k", isVoiceCall: true, userID: alice, personID: olena)
        lookup.value.matches = []
        let ended = try #require(lastUpdate(of: ring.uuid))
        service.updateCallVideoState(hasVideo: true, callKitID: ring.uuid)
        let camera = try #require(lastUpdate(of: ring.uuid))
        #expect(camera.hasVideo)
        #expect(ended.remoteHandle?.value == camera.remoteHandle?.value)
        #expect(ended.localizedCallerName == camera.localizedCallerName)
        #expect(ended.remoteHandle?.type == .generic)
    }
    
    /// A launch before the accounts are restored knows nothing yet, and Contacts keeps offering Spiral meanwhile.
    @Test
    func spiralStaysOnTheCardsUntilTheAccountsSayNobodyIsFound() {
        calls.takesPhoneNumbers = true
        _ = service
        #expect(calls.takesPhoneNumbers)
        sessions.send([session(of: alice)])
        #expect(!calls.takesPhoneNumbers)
        #expect(callProvider.configuration.supportedHandleTypes == Self.noNumbers)
    }
    
    // MARK: - Helpers
    
    private static let numbersToo: Set<CXHandle.HandleType> = [.generic, .phoneNumber]
    private static let noNumbers: Set<CXHandle.HandleType> = [.generic]
    
    private func olenaIsFound() {
        ContactMatchStore(userID: alice, files: storage.files).update { [olenasMatch] in $0.matches = [olenasMatch] }
        lookup.value.matches = [olenasMatch]
        sessions.value = [session(of: alice)]
    }
    
    private var danylosMatch: ContactMatch {
        ContactMatch(id: "match-danylo", contactID: "danylo", number: danylosNumber, userID: danylo)
    }
    
    /// Olena is called, then Danylo calls and is answered by Hold & Accept.
    private func olenaHeldForDanylo() async throws -> (olena: UUID, danylo: UUID) {
        phoneBook.change(numbers: [.init(contactID: "olena", number: olenasNumber), .init(contactID: "danylo", number: danylosNumber)])
        olenaIsFound()
        ContactMatchStore(userID: alice, files: storage.files).update { [danylosMatch] in $0.matches.append(danylosMatch) }
        lookup.value.matches.append(danylosMatch)
        let olenas = try await callOlena()
        let danylos = try await ring(from: danylo, notification: "$danylo", roomID: "!danylo:spiral.md")
        #expect(danylos.update.remoteHandle?.value == danylosNumber)
        answer(danylos.uuid)
        await service.setupCallSession(roomID: "!danylo:spiral.md", roomDisplayName: "danylo", isVoiceCall: true, userID: alice, personID: danylo)
        #expect(lastUpdate(of: danylos.uuid)?.remoteHandle?.value == danylosNumber)
        return (olenas, danylos.uuid)
    }
    
    private func answer(_ callKitID: UUID) {
        service.provider(CXProvider(configuration: CXProviderConfiguration()), perform: CXAnswerCallAction(call: callKitID))
    }
    
    /// The system's swap.
    private func resume(_ callKitID: UUID) {
        service.provider(CXProvider(configuration: CXProviderConfiguration()), perform: CXSetHeldCallAction(call: callKitID, onHold: false))
    }
    
    /// As the system says no to a ring. It is asked all the same.
    private func refuse(_ reason: CXErrorCodeIncomingCallError.Code) {
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in completion(CXErrorCodeIncomingCallError(reason)) }
    }
    
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }
    
    private func callOlena() async throws -> UUID {
        let callKitID = await service.setupCallSession(roomID: "!room:example.com", roomDisplayName: "olena.k", isVoiceCall: true, userID: alice, personID: olena)
        return try #require(callKitID)
    }
    
    private func session(of userID: String) -> UserSessionMock {
        let clientProxy = ClientProxyMock(.init(userID: userID))
        room.subscribeToCallDeclineEventsRtcNotificationEventIDListenerReturnValue = .success(TaskHandleSDKMock())
        clientProxy.roomForIdentifierClosure = { [room] _ in .joined(room) }
        let session = UserSessionMock(.init(clientProxy: clientProxy))
        let lookupService = ContactsLookupServiceMock()
        lookupService.statePublisher = lookup.asCurrentValuePublisher()
        session.contacts = SpiralContacts(number: OwnPhoneNumberServiceMock(),
                                          links: PhoneLinkServiceMock(),
                                          lookup: lookupService,
                                          store: ContactMatchStore(userID: userID, files: storage.files)) { }
        return session
    }
    
    private func makeService(phoneBook: PhoneBookProtocol? = nil, limit: DispatchTimeInterval = .seconds(30)) -> CallKitService {
        let service = CallKitService(callProvider: callProvider,
                                     callController: callController,
                                     timeProvider: TimeProvider(clock: clock),
                                     notificationCenter: notificationCenter,
                                     roomRouting: recents,
                                     phoneBookCallers: PhoneBookCallers(files: storage.files, phoneBook: phoneBook ?? self.phoneBook, limit: limit))
        service.observeSessions(sessions.asCurrentValuePublisher()) { [weak self] in self?.userIDs ?? [] }
        actionsCancellable = service.actions.sink { [weak self] action in
            switch action {
            case .startInAppRinging(let roomID, _, _, _, _, _): self?.actions.append("ring \(roomID)")
            case .receivedIncomingCallRequest: self?.actions.append("received")
            default: break
            }
        }
        return service
    }
    
    private func ring(from callerID: String,
                      to accountID: String = "@alice:spiral.md",
                      isDM: Bool = true,
                      notification: String = "$ring",
                      roomID: String = "!room:example.com",
                      lifetime: TimeInterval = 30) async throws -> (uuid: UUID, update: CXCallUpdate) {
        let push = PKPushPayloadMock().updatingExpiration(.now, lifetime: lifetime).updateIsVoice(true).updateIsDM(isDM)
        push.dict[CallKitNotificationKey.callerID.rawValue] = callerID
        push.dict[CallKitNotificationKey.receiverID.rawValue] = accountID
        push.dict[CallKitNotificationKey.rtcNotifyEventID.rawValue] = notification
        push.dict[CallKitNotificationKey.roomID.rawValue] = roomID
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        let reported = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last)
        return (reported.uuid, reported.update)
    }
    
    private func expectOlena(_ update: CXCallUpdate, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(update.remoteHandle?.type == .phoneNumber, sourceLocation: sourceLocation)
        #expect(update.remoteHandle?.value == olenasNumber, sourceLocation: sourceLocation)
    }
    
    /// What CallKit was last told of the call: its ring counts, until something is said after it.
    private func lastUpdate(of callKitID: UUID) -> CXCallUpdate? {
        callProvider.reportCallWithUpdatedReceivedInvocations.last { $0.uuid == callKitID && $0.update.remoteHandle != nil }?.update
            ?? callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last { $0.uuid == callKitID }?.update
    }
}

/// Slow the first time, as a phone book just opened may be.
private final nonisolated class SlowOnce: PhoneBookProtocol {
    private let book: FakePhoneBook
    private let wasAsked = Mutex(false)
    
    init(_ book: FakePhoneBook) {
        self.book = book
    }
    
    var access: PhoneBookAccess {
        book.access
    }
    
    var changesPublisher: AnyPublisher<Void, Never> {
        book.changesPublisher
    }
    
    func requestAccess() async -> PhoneBookAccess {
        await book.requestAccess()
    }
    
    func numbers() async throws -> [PhoneBookNumber] {
        try await book.numbers()
    }
    
    func names(ofContacts contactIDs: Set<String>) async throws -> [String: String] {
        try await book.names(ofContacts: contactIDs)
    }
    
    func numbers(ofContact contactID: String) throws -> [String] {
        try book.numbers(ofContact: contactID)
    }
    
    func contacts(withNumber number: String) throws -> [PhoneBookContact] {
        let isFirst = wasAsked.withLock { wasAsked in
            defer { wasAsked = true }
            return !wasAsked
        }
        if isFirst { Thread.sleep(forTimeInterval: 0.4) }
        return try book.contacts(withNumber: number)
    }
}

/// CallKit accepting every transaction.
private final class RecordingCalls: CXCallControllerProtocol {
    private(set) var starts: [CXStartCallAction] = []
    
    func request(_ transaction: CXTransaction) async throws {
        starts += transaction.actions.compactMap { $0 as? CXStartCallAction }
    }
    
    func request(_ transaction: CXTransaction, completion: @escaping @Sendable (Error?) -> Void) {
        completion(nil)
    }
}
