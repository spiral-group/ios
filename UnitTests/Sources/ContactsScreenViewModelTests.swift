//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): Contacts, the Calls tab's second half.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@Suite("Contacts: what the screen says")
struct ContactsScreenContentTests {
    private static let olena = ContactPerson(userID: "@olena:spiral.md", name: "Olena Koval", ownName: "Lena", avatarURL: nil)
    private static let maria = ContactPerson(userID: "@maria:spiral.md", name: "Maria Bondar", ownName: "Maria Bondar", avatarURL: nil)
    private static let nova = ContactPerson(userID: "@assistant-me:spiral.md", name: "Nova", ownName: "Nova", avatarURL: nil, kind: .assistant)
    private static let added = OwnPhoneNumberState.added(nil, canLookUp: true)
    private nonisolated static let today = Date(timeIntervalSince1970: 1_797_940_800)
    private nonisolated static let tomorrow = Date(timeIntervalSince1970: 1_797_984_000)
    
    @Test("The number comes first, then our own words, then the phone's answer", arguments: [
        (OwnPhoneNumberState.missing(isReconfirmNeeded: false), PhoneBookAccess.full, true, ContactsCard?.some(.addNumber)),
        (.missing(isReconfirmNeeded: true), .notAsked, false, .addNumber),
        (.added(nil, canLookUp: true), .notAsked, false, .findPeople),
        // Another account of this phone was allowed: this one hasn't read what is sent.
        (.added(nil, canLookUp: true), .full, false, .findPeople),
        (.added(nil, canLookUp: true), .denied, false, .findPeople),
        (.added(nil, canLookUp: true), .notAsked, true, .findPeople),
        (.added(nil, canLookUp: true), .denied, true, .noAccess),
        (.added(nil, canLookUp: true), .limited, true, nil),
        (.added(nil, canLookUp: true), .full, true, nil),
        (.added(nil, canLookUp: false), .notAsked, false, nil),
        (.unavailable, .notAsked, false, nil),
        (.unknown, .notAsked, false, nil)
    ])
    func card(number: OwnPhoneNumberState, access: PhoneBookAccess, isAccepted: Bool, card: ContactsCard?) {
        let sections = sections(number: number, access: access, isAccepted: isAccepted)
        #expect(sections.card == card)
        #expect(sections.chats == [Self.maria], "the rest of the list goes on")
        #expect(sections.assistants == [Self.nova])
    }
    
    @Test("«Nobody» is said only once the whole book was asked about", arguments: [
        (Optional(ContactsRoundEnd.askedAboutAll), FoundSection.nobody, false),
        (.askedAboutPart(restAt: tomorrow), .hidden, true),
        (.failed, .failed, false),
        (nil, .looking, false)
    ])
    func nobodyFound(end: ContactsRoundEnd?, found: FoundSection, isLimitReached: Bool) {
        let sections = sections(end: end)
        #expect(sections.found == found)
        #expect(sections.isLimitReached == isLimitReached)
        #expect(sections.empty == nil)
    }
    
    @Test("Whoever was found stays through a later failure and a spent day", arguments: [ContactsRoundEnd?.none, .failed, .askedAboutPart(restAt: tomorrow)])
    func foundStay(end: ContactsRoundEnd?) {
        #expect(sections(found: [Self.olena], end: end).found == .people([Self.olena]))
    }
    
    @Test("With the number unknown, or phone numbers not offered, the phone book isn't spoken of, whatever its last round says",
          arguments: [OwnPhoneNumberState.unknown, .unavailable], [Optional(ContactsRoundEnd.failed), .askedAboutAll, .askedAboutPart(restAt: tomorrow), nil])
    func phoneBookNotOffered(number: OwnPhoneNumberState, end: ContactsRoundEnd?) {
        for access in [PhoneBookAccess.full, .limited] {
            let sections = sections(number: number, access: access, end: end)
            #expect(sections == ContactsSections(chats: [Self.maria], assistants: [Self.nova]))
        }
        #expect(sections(number: number, end: end, chats: []).empty == .nobody)
    }
    
    @Test("Without a number, the permission or our words nobody found is shown", arguments: [
        (OwnPhoneNumberState.missing(isReconfirmNeeded: false), PhoneBookAccess.full, true),
        (.unavailable, .full, true), (.added(nil, canLookUp: false), .full, true),
        (.added(nil, canLookUp: true), .denied, true), (.added(nil, canLookUp: true), .full, false)
    ])
    func foundHidden(number: OwnPhoneNumberState, access: PhoneBookAccess, isAccepted: Bool) {
        #expect(sections(number: number, access: access, isAccepted: isAccepted, found: [Self.olena], end: .askedAboutAll).found == .hidden)
    }
    
    @Test("Of the contacts the person chose, nobody found isn't nobody of the book: the card to choose more says it")
    func limitedAccess() {
        let nobody = sections(access: .limited, end: .askedAboutAll, chats: [])
        #expect(nobody.isAccessLimited)
        #expect(nobody.found == .hidden)
        #expect(nobody.empty == nil)
        #expect(sections(access: .limited, found: [Self.olena], end: .askedAboutAll).isAccessLimited)
        #expect(sections(access: .limited, end: .failed).found == .failed)
        #expect(!sections(number: .missing(isReconfirmNeeded: false), access: .limited).isAccessLimited)
    }
    
    @Test("«No contacts yet» only when everything was read; it stands for «Nobody» too")
    func empty() {
        let empty = sections(end: .askedAboutAll, chats: [])
        #expect(empty.empty == .nobody)
        #expect(empty.found == .hidden)
        #expect(empty.assistants == [Self.nova])
        
        #expect(sections(end: .askedAboutAll, chats: [], areChatsKnown: false).empty == .notKnown)
        #expect(sections(end: .askedAboutPart(restAt: Self.tomorrow), chats: []).empty == .notKnown)
        #expect(sections(number: .unavailable, chats: []).empty == .nobody)
        #expect(sections(end: .failed, chats: []).empty == nil)
        #expect(sections(end: nil, chats: []).empty == nil)
        #expect(sections(access: .denied, chats: []).empty == nil, "the card says what to do")
        #expect(sections(found: [Self.olena], end: .askedAboutAll, chats: []).empty == nil)
    }
    
    @Test("«Tomorrow» is said until that day; after it nothing is, «nobody» neither", arguments: [
        (tomorrow - 1, true), (tomorrow, false), (tomorrow + 24 * 60 * 60, false)
    ])
    func restTomorrow(now: Date, isSaid: Bool) {
        let end = ContactsRoundEnd.askedAboutPart(restAt: Self.tomorrow)
        for found in [[], [Self.olena]] {
            let sections = sections(found: found, end: end, now: now)
            #expect(sections.isLimitReached == isSaid)
            #expect(sections.found == (found.isEmpty ? .hidden : .people(found)))
        }
        #expect(sections(end: end, chats: [], now: now).empty == .notKnown, "the rest of the book wasn't asked about yet")
    }
    
    @Test("Where the server doesn't say when its day ends, the UTC day does")
    func restWithoutATime() {
        #expect(ContactsRoundEnd(.matched(notAsked: 1, resetsAtMs: nil), now: Self.today) == .askedAboutPart(restAt: Self.tomorrow))
        #expect(ContactsRoundEnd(.matched(notAsked: 1, resetsAtMs: nil), now: Self.tomorrow) == .askedAboutPart(restAt: Self.tomorrow + 24 * 60 * 60))
        #expect(ContactsRoundEnd(.matched(notAsked: 1, resetsAtMs: 1_797_970_000_000), now: Self.today) == .askedAboutPart(restAt: Date(timeIntervalSince1970: 1_797_970_000)))
    }
    
    @Test("A person answers by the book's name, their own and their handle, as the calls' names are compared", arguments: [
        ("koval", ["@olena:spiral.md"]), ("LENA", ["@olena:spiral.md"]), ("@mar", ["@maria:spiral.md"]), ("nov", ["@assistant-me:spiral.md"]),
        ("bondár", ["@maria:spiral.md"]), ("spiral.md", []), ("a", ["@olena:spiral.md", "@maria:spiral.md", "@assistant-me:spiral.md"])
    ])
    func answers(query: String, userIDs: [String]) {
        #expect(sections(found: [Self.olena], end: .askedAboutAll).people.filter { $0.answers(to: query) }.map(\.userID) == userIDs)
    }
    
    @Test("«Connecting…» stands on the highest heading, whichever it is")
    func firstHeading() {
        #expect(sections(found: [Self.olena], end: .askedAboutAll).firstHeading == .found)
        #expect(sections(access: .limited, end: .askedAboutAll).firstHeading == .found, "over the card to choose more")
        #expect(sections(access: .denied).firstHeading == .chats)
        #expect(sections(access: .denied, chats: []).firstHeading == .assistants)
        #expect(ContactsSections(card: .addNumber).firstHeading == nil)
    }
    
    @Test("Nothing of a person is in a description")
    func descriptions() {
        let sections = sections(found: [Self.olena], end: .askedAboutAll)
        let lists = ContactLists(found: [Self.olena], chats: [Self.maria])
        for text in ["\(Self.olena)", String(reflecting: Self.olena), "\(sections)", "\(lists)", String(reflecting: lists), "\(ContactsScreenContent.people(sections))"] {
            #expect(!text.localizedCaseInsensitiveContains("olena") && !text.localizedCaseInsensitiveContains("maria"), "\(text.count) characters")
        }
    }
    
    // MARK: - Helpers
    
    private func sections(number: OwnPhoneNumberState = added,
                          access: PhoneBookAccess = .full,
                          isAccepted: Bool = true,
                          found: [ContactPerson] = [],
                          end: ContactsRoundEnd? = nil,
                          chats: [ContactPerson] = [maria],
                          areChatsKnown: Bool = true,
                          now: Date = today) -> ContactsSections {
        ContactsSections(lists: .init(found: found, chats: chats, assistants: [Self.nova], areChatsKnown: areChatsKnown),
                         number: number,
                         lookup: .init(access: access, isPrivacyNoteAccepted: isAccepted, lastRoundEnd: end),
                         now: now)
    }
}

@Suite("Contacts: a tap on a call button")
struct ContactTapGuardTests {
    /// The guard behind a reference: `#expect` takes no mutating call.
    private final class Rows {
        private var tapGuard: ContactTapGuard
        
        init(_ rows: Rows? = nil) {
            tapGuard = rows?.tapGuard ?? ContactTapGuard()
        }
        
        func setRows(_ rows: [String], at now: ContinuousClock.Instant) {
            tapGuard.setRows(rows, at: now)
        }
        
        func allowsCall(byFinger: Bool, at now: ContinuousClock.Instant) -> Bool {
            tapGuard.allowsCall(byFinger: byFinger, at: now)
        }
    }
    
    private let start = ContinuousClock.now
    
    @Test("Not on a row that has just moved under the finger; VoiceOver has no finger to miss")
    func movedRows() {
        let tapGuard = Rows()
        tapGuard.setRows(["chats", "maria", "oleh"], at: start)
        #expect(!tapGuard.allowsCall(byFinger: true, at: start + .milliseconds(1)), "the first rows take the placeholders' places")
        #expect(tapGuard.allowsCall(byFinger: true, at: start + CallTapGuard.movedRows))
        
        tapGuard.setRows(["findPeople", "chats", "maria", "oleh"], at: start + .seconds(5))
        let tooSoon = start + .seconds(5) + CallTapGuard.movedRows - .milliseconds(1)
        let spoken = Rows(tapGuard)
        #expect(!tapGuard.allowsCall(byFinger: true, at: tooSoon))
        #expect(spoken.allowsCall(byFinger: false, at: tooSoon))
        #expect(tapGuard.allowsCall(byFinger: true, at: start + .seconds(5) + CallTapGuard.movedRows))
    }
    
    @Test("Rows that come under the others move nothing")
    func rowsUnderneath() {
        let tapGuard = Rows()
        tapGuard.setRows(["chats", "maria"], at: start)
        tapGuard.setRows(["chats", "maria", "assistants", "nova"], at: start + .seconds(5))
        #expect(tapGuard.allowsCall(byFinger: true, at: start + .seconds(5)))
    }
    
    @Test("A second tap within a second is the first one")
    func secondTap() {
        let tapGuard = Rows()
        tapGuard.setRows(["maria"], at: start)
        let calledAt = start + .seconds(5)
        for isByFinger in [true, false] {
            let tapGuard = Rows(tapGuard)
            #expect(tapGuard.allowsCall(byFinger: isByFinger, at: calledAt))
            #expect(!tapGuard.allowsCall(byFinger: isByFinger, at: calledAt + CallTapGuard.secondTap - .milliseconds(1)))
            #expect(tapGuard.allowsCall(byFinger: isByFinger, at: calledAt + CallTapGuard.secondTap))
        }
    }
}

@Suite("Contacts: the screen")
@MainActor
struct ContactsScreenViewModelTests {
    private let world = ContactsWorld()
    
    // MARK: - Who is where
    
    @Test("A person is shown once: with the book's name if it has them, and somebody else's assistant isn't a person")
    func groups() async throws {
        world.lookup.value = .found(["olena", "sofia", "kateryna"])
        world.rooms.value = CallHistoryFixture.rooms + [
            .mock(id: "!left", name: "Left", isDirect: true, isJoined: false, heroes: [.init(userID: "@left:spiral.md", displayName: "Left")]),
            .mock(id: "!bot", name: "Bridge", isDirect: true, heroes: [.init(userID: "@telegrambot:spiral.md", displayName: "Bridge")]),
            // They left the chat, or deleted their account: nobody to call.
            .mock(id: "!gone", name: "Gone", isDirect: true, heroes: [.init(userID: "@gone:spiral.md", displayName: nil)], activeMembersCount: 1)
        ]
        world.names = ["olena": "Olena from work", "sofia": "Sofia Hrytsenko"]
        let viewModel = world.open()
        
        try await world.waitFor { viewModel.sections?.assistants.isEmpty == false }
        let sections = try #require(viewModel.sections)
        #expect(sections.found == .people([
            .init(userID: "@kateryna:spiral.md", name: "Kateryna Moroz", ownName: "Kateryna Moroz", avatarURL: nil),
            .init(userID: "@olena:spiral.md", name: "Olena from work", ownName: "Olena Koval", avatarURL: nil),
            .init(userID: "@sofia:spiral.md", name: "Sofia Hrytsenko", ownName: "Sofia Hrytsenko", avatarURL: nil)
        ]))
        #expect(sections.chats.map(\.handle) == ["@anastasiia", "@maksym", "@maria", "@oleh"])
        #expect(sections.assistants.map(\.kind) == [.assistant])
    }
    
    @Test("A name changed in the phone book changes here, and whoever leaves the matches goes at once")
    func bookChanges() async throws {
        world.lookup.value = .found(["olena", "sofia"])
        world.names = ["olena": "Olena", "sofia": "Sofia"]
        let viewModel = world.open()
        try await world.waitFor { viewModel.sections?.found.names == ["Olena", "Sofia"] }
        
        world.names["sofia"] = "Andriy"
        world.bookChanges.send()
        try await world.waitFor { viewModel.sections?.found.names == ["Andriy", "Olena"] }
        
        world.holdsNames = true
        world.lookup.value = .found(["olena"])
        #expect(viewModel.sections?.found.names == ["Olena"], "without waiting for the book")
    }
    
    @Test("While the first people's names are read nobody says that there is nobody; whoever has a name stays")
    func matchBeforeItsName() async throws {
        let viewModel = world.open()
        try await world.waitFor { viewModel.sections?.found == .nobody }
        
        world.holdsNames = true
        world.lookup.value = .found(["olena"])
        #expect(viewModel.sections?.found == .looking)
        try await Task.sleep(for: .milliseconds(50))
        #expect(viewModel.sections?.found == .looking)
        
        world.holdsNames = false
        world.names = ["olena": "Olena", "sofia": "Sofia"]
        world.bookChanges.send()
        try await world.waitFor { viewModel.sections?.found.names == ["Olena"] }
        
        world.holdsNames = true
        world.lookup.value = .found(["olena", "sofia"])
        #expect(viewModel.sections?.found.names == ["Olena"], "no placeholders in the place of somebody who is there")
        world.lookup.value = .found(["sofia"])
        #expect(viewModel.sections?.found == .looking)
        world.lookup.value = .found([])
        #expect(viewModel.sections?.found == .nobody)
    }
    
    @Test("The picture of somebody without a chat is read once, when their row is seen")
    func profiles() async throws {
        world.lookup.value = .found(["olena", "yurii"])
        let picture = URL(string: "mxc://spiral.md/yurii")
        world.clientProxy.profileForClosure = { .success(.init(userID: $0, displayName: "Yurii himself", avatarURL: picture)) }
        let viewModel = world.open()
        try await world.waitFor { viewModel.sections?.people.isEmpty == false }
        #expect(!world.clientProxy.profileForCalled)
        
        for name in ["yurii", "yurii", "olena"] {
            viewModel.context.send(viewAction: .seen(userID: "@\(name):spiral.md"))
        }
        
        try await world.waitFor { viewModel.person("yurii")?.avatarURL == picture }
        #expect(viewModel.person("yurii")?.name == "Yurii himself", "the book has no name for them")
        #expect(world.clientProxy.profileForCallsCount == 1)
    }
    
    // MARK: - When it is read
    
    @Test("The contacts are looked at only while the half, its tab and the app are in front, each time anew")
    func shown() {
        let viewModel = world.makeViewModel()
        viewModel.setTabShown(true)
        viewModel.setAppInFront(true)
        #expect(world.lookupService.contactsShownCallsCount == 0, "the calls' half is the one shown")
        viewModel.context.send(viewAction: .appeared)
        #expect(world.lookupService.contactsShownCallsCount == 1)
        
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        #expect(world.lookupService.contactsShownCallsCount == 2)
        viewModel.setTabShown(false)
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        #expect(world.lookupService.contactsShownCallsCount == 2, "behind another tab")
        viewModel.setTabShown(true)
        viewModel.context.send(viewAction: .disappeared)
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        #expect(world.lookupService.contactsShownCallsCount == 3)
    }
    
    @Test("Until what is known is read there are placeholders, but not for ever")
    func loading() async throws {
        world.number.value = .unknown
        world.lookup.value = .init(access: .notAsked)
        world.waits.firstAnswer = .milliseconds(100)
        let viewModel = world.open()
        #expect(viewModel.context.viewState.content == .loading)
        
        try await world.waitFor { viewModel.sections != nil }
        #expect(viewModel.sections?.card == nil)
        
        world.number.value = .missing(isReconfirmNeeded: false)
        #expect(viewModel.sections?.card == .addNumber)
    }
    
    @Test("«The rest tomorrow» goes by itself when the day comes, and isn't there for who comes back later")
    func restTomorrow() async throws {
        let tomorrow = world.date + 0.2
        world.lookup.value.lastRoundEnd = .askedAboutPart(restAt: tomorrow)
        let viewModel = world.open()
        try await world.waitFor { viewModel.sections?.isLimitReached == true }
        
        try await Task.sleep(for: .milliseconds(300))
        #expect(viewModel.sections?.isLimitReached == true, "the day hasn't come")
        world.date = tomorrow
        try await world.waitFor { viewModel.sections?.isLimitReached == false }
        #expect(viewModel.sections?.found == .hidden)
        
        world.lookup.value.lastRoundEnd = .askedAboutPart(restAt: world.date + 60 * 60)
        #expect(viewModel.sections?.isLimitReached == true)
        viewModel.setAppInFront(false)
        world.date += 60 * 60
        viewModel.setAppInFront(true)
        #expect(viewModel.sections?.isLimitReached == false, "at once, without a round's word")
    }
    
    // MARK: - What the cards do
    
    @Test("«Continue» asks once, and each card's button does its own")
    func cards() async throws {
        world.lookup.value = .init(access: .notAsked)
        let gate = Gate()
        world.lookupService.allowContactsClosure = { await gate.wait()
            return .full
        }
        let viewModel = world.open()
        viewModel.context.send(viewAction: .useCard(.findPeople))
        viewModel.context.send(viewAction: .useCard(.findPeople))
        try await world.waitFor { world.lookupService.allowContactsCalled }
        try await Task.sleep(for: .milliseconds(50))
        #expect(world.lookupService.allowContactsCallsCount == 1, "a second round would spend the day's numbers twice")
        gate.open()
        
        viewModel.context.send(viewAction: .useCard(.addNumber))
        viewModel.context.send(viewAction: .useCard(.noAccess))
        viewModel.context.send(viewAction: .invite)
        viewModel.context.send(viewAction: .openProfile(userID: "@olena:spiral.md"))
        #expect(world.actions == [.addNumber, .openSystemSettings, .invite, .openProfile(userID: "@olena:spiral.md")])
    }
    
    @Test("A pull waits for the round it asked for, and a second one meanwhile asks for no other")
    func refresh() async throws {
        let gate = Gate()
        world.lookupService.refreshClosure = { await gate.wait() }
        let viewModel = world.open()
        viewModel.context.send(viewAction: .refresh)
        #expect(viewModel.context.viewState.isRefreshing)
        viewModel.context.send(viewAction: .refresh)
        try await world.waitFor { world.lookupService.refreshCallsCount == 1 }
        
        gate.open()
        try await world.waitFor { !viewModel.context.viewState.isRefreshing }
        #expect(world.lookupService.refreshCallsCount == 1)
    }
    
    // MARK: - More contacts to read
    
    @Test("«Choose more contacts» leads to Settings, and the way back is a pull, once")
    func chooseContacts() async throws {
        let viewModel = world.open()
        #expect(world.lookupService.contactsShownCallsCount == 1)
        
        viewModel.context.send(viewAction: .chooseContacts)
        #expect(world.actions == [.openSystemSettings])
        viewModel.setAppInFront(false)
        #expect(!world.lookupService.refreshCalled, "nothing was chosen yet")
        viewModel.setAppInFront(true)
        try await world.waitFor { world.lookupService.refreshCallsCount == 1 }
        #expect(world.lookupService.contactsShownCallsCount == 1)
        
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        #expect(world.lookupService.contactsShownCallsCount == 2, "an opening as any other")
        #expect(world.lookupService.refreshCallsCount == 1)
    }
    
    @Test("On the iPhone the book's change, told while away and again on coming back, asks no second time")
    func chooseContactsOnce() async throws {
        let viewModel = world.open()
        viewModel.context.send(viewAction: .chooseContacts)
        viewModel.setAppInFront(false)
        world.readable.insert("taras")
        world.bookChanges.send()
        viewModel.setAppInFront(true)
        world.bookChanges.send()
        try await world.waitFor { world.lookupService.refreshCallsCount == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(world.lookupService.refreshCallsCount == 1)
        #expect(world.lookupService.contactsShownCallsCount == 1)
    }
    
    @Test("Beside Settings on an iPad a contact more is a pull, once, and the app lock holds it back")
    func chooseContactsBesideSettings() async throws {
        let viewModel = world.open()
        viewModel.context.send(viewAction: .chooseContacts)
        try await world.waitFor { world.readableReads == 1 }
        viewModel.setAppInFront(false)
        world.readable.insert("taras")
        world.bookChanges.send()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!world.lookupService.refreshCalled, "locked")
        viewModel.setAppInFront(true)
        try await world.waitFor { world.lookupService.refreshCallsCount == 1 }
        
        viewModel.context.send(viewAction: .chooseContacts)
        try await world.waitFor { world.readableReads == 2 }
        world.readable.insert("maria")
        world.bookChanges.send()
        world.bookChanges.send()
        try await world.waitFor { world.lookupService.refreshCallsCount == 2 }
        world.readable.insert("ivan")
        world.bookChanges.send()
        try await Task.sleep(for: .milliseconds(50))
        #expect(world.lookupService.refreshCallsCount == 2)
        #expect(world.lookupService.contactsShownCallsCount == 1)
    }
    
    @Test("The app active again before anything was chosen leaves the pull to the real return")
    func nothingChosenYet() async throws {
        let viewModel = world.open()
        viewModel.context.send(viewAction: .chooseContacts)
        try await world.waitFor { world.readableReads == 1 }
        world.bookChanges.send()
        try await world.waitFor { world.readableReads == 2 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!world.lookupService.refreshCalled)
        
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        try await world.waitFor { world.lookupService.refreshCallsCount == 1 }
    }
    
    enum OtherPlace: CaseIterable {
        case tab, chat
    }
    
    @Test("Back from Settings to another place, the pull waits until Contacts is open again", arguments: OtherPlace.allCases)
    func backToAnotherPlace(_ place: OtherPlace) async throws {
        let viewModel = world.open()
        viewModel.context.send(viewAction: .chooseContacts)
        viewModel.setAppInFront(false)
        switch place {
        case .tab: viewModel.setTabShown(false)
        case .chat: viewModel.context.send(viewAction: .disappeared)
        }
        world.readable.insert("taras")
        viewModel.setAppInFront(true)
        world.bookChanges.send()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!world.lookupService.refreshCalled)
        
        switch place {
        case .tab: viewModel.setTabShown(true)
        case .chat: viewModel.context.send(viewAction: .appeared)
        }
        try await world.waitFor { world.lookupService.refreshCallsCount == 1 }
        #expect(world.lookupService.contactsShownCallsCount == 1)
    }
    
    enum RoundBefore: CaseIterable {
        case foundNobody, failed, stillRunning
    }
    
    /// Rust's own rounds, over a phone book that holds one more contact when the person is back.
    @Test("Whoever was chosen in Settings is there on coming back, whatever the round before came to", arguments: RoundBefore.allCases, [false, true])
    func contactsChosenInSettings(before: RoundBefore, isBesideSettings: Bool) async throws {
        let files = TemporaryContactMatchFiles()
        ContactMatchStore(userID: "@me:spiral.md", files: files.files).update { $0.isPrivacyNoteAccepted = true }
        let platform = FakePhonePlatform()
        platform.people = ["+380507654321": "@taras:spiral.md"]
        let olena = PhoneBookNumber(contactID: "olena", number: "+380501234567")
        let book = FakePhoneBook(access: .limited, numbers: [olena])
        let gate = Gate()
        if before == .failed { platform.lookupAnswers = [.http(status: 503, body: "")] }
        if before == .stillRunning { platform.willAnswer = { if case .lookup = $0 { await gate.wait() } } }
        let contacts = contacts("@me:spiral.md", files, platform, book)
        let viewModel = world.makeViewModel(contacts: contacts)
        world.show(viewModel)
        try await world.waitFor { platform.lookups.count == 1 }
        if before != .stillRunning {
            try await world.waitFor { contacts.lookup.statePublisher.value.hasLooked }
            #expect(viewModel.sections?.found == (before == .failed ? .failed : .hidden))
        }
        #expect(viewModel.sections?.isAccessLimited == true)
        
        let reads = book.reads
        viewModel.context.send(viewAction: .chooseContacts)
        try await world.waitFor { book.reads > reads }
        if !isBesideSettings { viewModel.setAppInFront(false) }
        book.change(numbers: [olena, .init(contactID: "taras", number: "050 765 43 21")])
        if !isBesideSettings { viewModel.setAppInFront(true) }
        gate.open()
        
        try await world.waitFor { viewModel.sections?.found.names == ["Name of taras"] }
        #expect(viewModel.sections?.isAccessLimited == true)
    }
    
    /// iOS may end the app when what it may read changes.
    @Test("Whoever was chosen in Settings while the app was ended is there when Contacts is opened next")
    func contactsChosenBeforeALaunch() async throws {
        let files = TemporaryContactMatchFiles()
        ContactMatchStore(userID: "@me:spiral.md", files: files.files).update { $0.isPrivacyNoteAccepted = true }
        let platform = FakePhonePlatform()
        platform.people = ["+380507654321": "@taras:spiral.md"]
        let olena = PhoneBookNumber(contactID: "olena", number: "+380501234567")
        let first = world.makeViewModel(contacts: contacts("@me:spiral.md", files, platform, FakePhoneBook(access: .limited, numbers: [olena])))
        world.show(first)
        try await world.waitFor { first.sections?.found == .hidden }
        first.context.send(viewAction: .chooseContacts)
        first.setAppInFront(false)
        first.stop()
        
        let book = FakePhoneBook(access: .limited, numbers: [olena, .init(contactID: "taras", number: "+380507654321")])
        let second = world.makeViewModel(contacts: contacts("@me:spiral.md", files, platform, book))
        world.show(second)
        try await world.waitFor { second.sections?.found.names == ["Name of taras"] }
    }
    
    // MARK: - The search
    
    @Test("Everybody is searched from either half, and the half stays as it was")
    func search() async throws {
        let viewModel = world.open()
        try await world.waitFor { viewModel.sections?.chats.isEmpty == false && viewModel.sections?.assistants.isEmpty == false }
        let everybody = viewModel.sections
        viewModel.search("")
        #expect(viewModel.foundPublisher.value == nil, "nothing is asked yet")
        viewModel.search("mar")
        #expect(viewModel.foundPublisher.value?.people.map(\.handle) == ["@maria"])
        #expect(viewModel.foundPublisher.value?.isKnown == true)
        #expect(viewModel.sections == everybody)
        viewModel.search("zoo")
        #expect(viewModel.foundPublisher.value == .init(people: [], isKnown: true))
        viewModel.search(nil)
        #expect(viewModel.foundPublisher.value == nil)
    }
    
    @Test("Opened from the calls, the search reads the contacts as Contacts does, and finds whoever is read already")
    func searchFromTheCalls() async throws {
        world.number.value = .unknown
        world.lookup.value = .init(access: .notAsked)
        world.waits.firstAnswer = .milliseconds(100)
        let viewModel = world.makeViewModel()
        viewModel.setTabShown(true)
        viewModel.setAppInFront(true)
        #expect(world.lookupService.contactsShownCallsCount == 0)
        
        viewModel.search("")
        #expect(world.lookupService.contactsShownCallsCount == 1)
        viewModel.search("mar")
        try await world.waitFor { viewModel.foundPublisher.value?.people.map(\.handle) == ["@maria"] }
        #expect(viewModel.foundPublisher.value?.isKnown == false, "the number isn't read yet")
        try await world.waitFor { viewModel.foundPublisher.value?.isKnown == true }
        
        viewModel.search(nil)
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        #expect(world.lookupService.contactsShownCallsCount == 1, "closed, nobody looks at the contacts")
    }
    
    @Test("Somebody found is called as from Contacts; a chat on its way ends with the search")
    func callFromTheSearch() async throws {
        let gate = Gate()
        world.chat(with: "olena", membership: .join, gate: gate)
        world.waits.progress = .milliseconds(20)
        let viewModel = world.makeViewModel()
        viewModel.setTabShown(true)
        viewModel.setAppInFront(true)
        viewModel.search("olena")
        try await world.waitFor { viewModel.foundPublisher.value?.people.isEmpty == false }
        viewModel.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: true, byFinger: false))
        try await world.waitFor { viewModel.context.viewState.isStartingChat }
        
        viewModel.search(nil)
        #expect(!viewModel.context.viewState.isStartingChat)
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(world.actions.isEmpty)
        
        world.now += CallTapGuard.secondTap
        viewModel.search("olena")
        viewModel.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: true, byFinger: false))
        try await world.waitFor { !world.actions.isEmpty }
        #expect(world.actions == [.call(roomID: "!olena", isVoiceCall: true, name: "Olena Koval")])
    }
    
    @Test("A finger on a person the letters moved calls nobody")
    func tapInTheSearch() async throws {
        world.chat(with: "maria", membership: .join)
        let viewModel = try await world.openWithPeople()
        world.now += .seconds(5)
        viewModel.search("mar")
        viewModel.context.send(viewAction: .call(userID: "@maria:spiral.md", isVoiceCall: true, byFinger: true))
        try await Task.sleep(for: .milliseconds(50))
        #expect(world.actions.isEmpty)
        world.now += CallTapGuard.movedRows
        viewModel.context.send(viewAction: .call(userID: "@maria:spiral.md", isVoiceCall: true, byFinger: true))
        try await world.waitFor { !world.actions.isEmpty }
    }
    
    // MARK: - A call
    
    @Test("In a chat both are in the call starts at once, with the name of the row", arguments: [true, false])
    func callAtOnce(isVoiceCall: Bool) async throws {
        world.lookup.value = .found(["olena"])
        world.names = ["olena": "Olena from work"]
        world.chat(with: "olena", membership: .join)
        let viewModel = try await world.openWithPeople()
        
        viewModel.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: isVoiceCall, byFinger: false))
        
        try await world.waitFor { !world.actions.isEmpty }
        #expect(world.actions == [.call(roomID: "!olena", isVoiceCall: isVoiceCall, name: "Olena from work")])
        #expect(viewModel.context.personToInvite == nil)
        #expect(!viewModel.context.viewState.isStartingChat)
    }
    
    @Test("Whoever isn't in the chat isn't rung: it opens", arguments: [MembershipKind.invited, .left, .unread, .myInvite])
    func nobodyIsRung(kind: MembershipKind) async throws {
        switch kind {
        case .invited: world.chat(with: "olena", membership: .invite)
        case .left: world.chat(with: "olena", membership: .leave)
        case .unread: world.chat(with: "olena", membership: nil)
        case .myInvite:
            world.clientProxy.directRoomForUserIDClosure = { _ in .success("!olena") }
            world.clientProxy.roomForIdentifierClosure = { _ in .invited(InvitedRoomProxyMock(.init())) }
        }
        let viewModel = try await world.openWithPeople()
        
        viewModel.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: true, byFinger: false))
        
        try await world.waitFor { !world.actions.isEmpty }
        #expect(world.actions == [.openChat(roomID: "!olena")])
        #expect(!world.clientProxy.createRoomCalled, "no second invitation")
    }
    
    enum MembershipKind {
        case invited, left, unread, myInvite
    }
    
    @Test("Without a chat the person is asked first; the new chat opens, and nobody is rung")
    func newChat() async throws {
        world.lookup.value = .found(["sofia"])
        world.names = ["sofia": "Sofia from work"]
        world.rooms.value = []
        world.clientProxy.directRoomForUserIDClosure = { _ in .success(nil) }
        world.clientProxy.userIdentityForFallBackToServerReturnValue = .success(nil)
        world.clientProxy.createRoomReturnValue = .success("!new")
        let viewModel = try await world.openWithPeople()
        
        viewModel.context.send(viewAction: .call(userID: "@sofia:spiral.md", isVoiceCall: true, byFinger: false))
        try await world.waitFor { viewModel.context.personToInvite != nil }
        #expect(viewModel.context.personToInvite?.id == "@sofia:spiral.md")
        #expect(viewModel.context.personToInvite?.displayName == "Sofia from work")
        #expect(viewModel.context.personToInvite?.isUnknown == true)
        #expect(!world.clientProxy.createRoomCalled, "not before a yes")
        #expect(world.actions.isEmpty)
        
        viewModel.context.personToInvite = nil // The sheet closes, then says yes.
        viewModel.context.send(viewAction: .createChat)
        #expect(viewModel.context.viewState.isStartingChat)
        try await world.waitFor { !world.actions.isEmpty }
        #expect(world.actions == [.openChat(roomID: "!new")])
        #expect(world.clientProxy.createRoomCallsCount == 1)
        #expect(!viewModel.context.viewState.isStartingChat)
    }
    
    @Test("A chat that couldn't be found or made says so", arguments: [true, false])
    func chatFails(isFound: Bool) async throws {
        world.clientProxy.directRoomForUserIDClosure = { _ in isFound ? .success(nil) : .failure(.sdkError(CocoaError(.fileReadUnknown))) }
        world.clientProxy.createRoomReturnValue = .failure(.sdkError(CocoaError(.fileReadUnknown)))
        let viewModel = try await world.openWithPeople()
        viewModel.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: true, byFinger: false))
        if isFound {
            try await world.waitFor { viewModel.context.personToInvite != nil }
            viewModel.context.send(viewAction: .createChat)
        }
        try await world.waitFor { viewModel.context.alertInfo?.id == .chatNotStarted }
        #expect(world.actions.isEmpty)
        #expect(!viewModel.context.viewState.isStartingChat)
    }
    
    /// A chat that gets ready an hour later rang the person then.
    @Test("Nothing starts once the person looked away or gave it up", arguments: Leaving.allCases)
    func leaves(_ leaving: Leaving) async throws {
        let gate = Gate()
        world.chat(with: "olena", membership: .join, gate: gate)
        world.waits.progress = .milliseconds(20)
        let viewModel = try await world.openWithPeople()
        viewModel.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: true, byFinger: false))
        try await world.waitFor { viewModel.context.viewState.isStartingChat }
        
        switch leaving {
        case .background: viewModel.setAppInFront(false)
        case .tab: viewModel.setTabShown(false)
        case .half: viewModel.context.send(viewAction: .disappeared)
        case .cancel: viewModel.context.send(viewAction: .cancelCall)
        case .account: viewModel.stop()
        }
        #expect(!viewModel.context.viewState.isStartingChat)
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(world.actions.isEmpty)
        #expect(viewModel.context.alertInfo == nil)
    }
    
    enum Leaving: CaseIterable {
        case background, tab, half, cancel, account
    }
    
    @Test("A question stays through the background and goes with the tab")
    func questionStays() async throws {
        world.clientProxy.directRoomForUserIDClosure = { _ in .success(nil) }
        let viewModel = try await world.openWithPeople()
        viewModel.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: true, byFinger: false))
        try await world.waitFor { viewModel.context.personToInvite != nil }
        viewModel.setAppInFront(false)
        viewModel.setAppInFront(true)
        #expect(viewModel.context.personToInvite != nil)
        viewModel.setTabShown(false)
        #expect(viewModel.context.personToInvite == nil)
    }
    
    @Test("A chat being made is made once, however often it is asked for")
    func oneChat() async throws {
        let gate = Gate()
        world.clientProxy.directRoomForUserIDClosure = { _ in .success(nil) }
        world.clientProxy.createRoomClosure = { _ in await gate.wait()
            return .success("!new")
        }
        let viewModel = try await world.openWithPeople()
        viewModel.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: true, byFinger: false))
        try await world.waitFor { viewModel.context.personToInvite != nil }
        viewModel.context.send(viewAction: .createChat)
        try await world.waitFor { world.clientProxy.createRoomCalled }
        viewModel.context.send(viewAction: .cancelCall)
        
        world.now += CallTapGuard.secondTap
        viewModel.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: false, byFinger: false))
        #expect(viewModel.context.viewState.isStartingChat, "it joins the one on its way, and asks nothing again")
        gate.open()
        try await world.waitFor { !world.actions.isEmpty }
        #expect(world.actions == [.openChat(roomID: "!new")])
        #expect(world.clientProxy.createRoomCallsCount == 1)
    }
    
    @Test("The person's own assistant is called in the chat its page names; the app makes none with it")
    func ownAssistant() async throws {
        world.rooms.value = [.mock(id: "!nova", name: "Nova", isDirect: true, heroes: [.init(userID: ContactsFixture.assistant.matrixUserID, displayName: "Nova")])]
        world.clientProxy.directRoomForUserIDClosure = { _ in .success("!another") }
        world.room("!nova", with: ContactsFixture.assistant.matrixUserID, membership: .join)
        world.service.fetchAgentReadModelAgentIDReturnValue = .success(.init(agentID: "agent-1", matrixUserID: ContactsFixture.assistant.matrixUserID, displayName: "Nova",
                                                                             avatarMXC: nil, kind: "personal_assistant", visibility: "private", lifecycleState: "active",
                                                                             organizationID: "org-1", roomCount: 1, activeToolCount: 0, configVersionNumber: 1,
                                                                             persona: nil, ownerDMReachable: true, ownerDMRoomID: "!nova"))
        world.service.fetchAgentRoomsAgentIDReturnValue = .success([])
        let viewModel = world.open()
        try await world.waitFor { viewModel.sections?.assistants.isEmpty == false }
        #expect(viewModel.sections?.chats.isEmpty == true, "it isn't somebody one chats with")
        
        viewModel.context.send(viewAction: .call(userID: ContactsFixture.assistant.matrixUserID, isVoiceCall: true, byFinger: false))
        
        try await world.waitFor { !world.actions.isEmpty }
        #expect(world.actions == [.call(roomID: "!nova", isVoiceCall: true, name: "Nova")])
        #expect(!world.clientProxy.createRoomCalled)
    }
    
    @Test("Where the assistant's chat can't be reached nothing is made: the person is told once, and may try again", arguments: [true, false])
    func ownAssistantOutOfReach(isRefused: Bool) async throws {
        let assistant = ContactsFixture.assistant.matrixUserID
        world.rooms.value = []
        world.service.fetchAgentRoomsAgentIDReturnValue = .success([])
        if isRefused {
            world.clientProxy.directRoomForUserIDClosure = { _ in .success(nil) }
            world.service.fetchAgentReadModelAgentIDReturnValue = .success(.init(agentID: "agent-1", matrixUserID: assistant, displayName: "Nova",
                                                                                 avatarMXC: nil, kind: "personal_assistant", visibility: "private", lifecycleState: "active",
                                                                                 organizationID: "org-1", roomCount: 1, activeToolCount: 0, configVersionNumber: 1,
                                                                                 persona: nil, ownerDMReachable: false))
            world.service.inviteOwnerToAgentDMAgentIDReturnValue = .failure(.agentPaused)
        } else {
            world.clientProxy.directRoomForUserIDClosure = { _ in .failure(.sdkError(CocoaError(.fileReadUnknown))) }
            world.service.fetchAgentReadModelAgentIDReturnValue = .failure(.serverError(status: 503))
        }
        let viewModel = world.open()
        try await world.waitFor { viewModel.sections?.assistants.isEmpty == false }
        
        for attempt in 1...2 {
            viewModel.context.send(viewAction: .call(userID: assistant, isVoiceCall: true, byFinger: false))
            try await world.waitFor { isRefused ? world.indicators.submitIndicatorDelayCallsCount == attempt : viewModel.context.alertInfo != nil }
            viewModel.context.alertInfo = nil // Read, and closed.
            try await Task.sleep(for: .milliseconds(200))
            #expect(viewModel.context.alertInfo == nil, "it doesn't come back by itself")
            #expect(world.indicators.submitIndicatorDelayCallsCount == (isRefused ? attempt : 0))
            #expect(!viewModel.context.viewState.isStartingChat)
            world.now += CallTapGuard.secondTap
        }
        #expect(viewModel.context.personToInvite == nil, "nobody is asked about a chat the app doesn't make")
        #expect(!world.clientProxy.createRoomCalled)
        #expect(world.actions.isEmpty)
    }
    
    // MARK: - Accounts
    
    @Test("What one account agreed to doesn't speak for the next, and nothing of the first stays on the screen")
    func accountSwitch() async throws {
        let files = TemporaryContactMatchFiles()
        let platform = FakePhonePlatform()
        platform.people = ["+380501234567": "@olena:spiral.md"]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")])
        let first = world.makeViewModel(contacts: contacts("@first:spiral.md", files, platform, book))
        world.show(first)
        try await world.waitFor { first.sections?.card == .findPeople }
        #expect(platform.lookups.isEmpty)
        first.context.send(viewAction: .useCard(.findPeople))
        try await world.waitFor { first.sections?.found.names == ["Name of olena"] }
        #expect(platform.lookups.count == 1)
        
        first.stop()
        #expect(first.context.viewState.content == .loading)
        first.context.send(viewAction: .refresh)
        
        let second = world.makeViewModel(contacts: contacts("@second:spiral.md", files, platform, book))
        world.show(second)
        try await world.waitFor { second.sections?.card == .findPeople }
        try await Task.sleep(for: .milliseconds(100))
        #expect(second.sections?.found == .hidden)
        #expect(platform.lookups.count == 1, "nothing is sent for the second account before it was told what is")
        #expect(book.accessRequests == 0, "the phone's answer stands for both")
    }
    
    @Test("A server without phone numbers leaves the people one chats with and one's assistants, and no error")
    func serverWithoutPhoneNumbers() async throws {
        let files = TemporaryContactMatchFiles()
        ContactMatchStore(userID: "@me:spiral.md", files: files.files).update { $0.isPrivacyNoteAccepted = true }
        let platform = FakePhonePlatform()
        platform.statusAnswer = .http(status: 404, body: "")
        let contacts = contacts("@me:spiral.md", files, platform, FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")]))
        let viewModel = world.makeViewModel(contacts: contacts)
        world.show(viewModel)
        
        try await world.waitFor { contacts.lookup.statePublisher.value.lastRoundEnd == .failed && viewModel.sections?.assistants.isEmpty == false }
        
        #expect(contacts.number.statePublisher.value == .unknown)
        #expect(viewModel.sections?.card == nil)
        #expect(viewModel.sections?.found == .hidden)
        #expect(viewModel.sections?.empty == nil)
        #expect(viewModel.sections?.chats.isEmpty == false)
    }
    
    /// Rust asks nothing within its pause and says nothing; how the failed round ended is kept with the matches.
    @Test("Opened again in the pause after a failed round, by another launch, it says so and not «looking» for ever; Retry asks at once")
    func pauseOutlivesTheApp() async throws {
        let files = TemporaryContactMatchFiles()
        ContactMatchStore(userID: "@me:spiral.md", files: files.files).update { $0.isPrivacyNoteAccepted = true }
        let platform = FakePhonePlatform()
        platform.people = ["+380501234567": "@olena:spiral.md"]
        platform.lookupAnswers = [.http(status: 503, body: "")]
        let book = FakePhoneBook(numbers: [.init(contactID: "olena", number: "+380501234567")])
        let first = world.makeViewModel(contacts: contacts("@me:spiral.md", files, platform, book))
        world.show(first)
        try await world.waitFor { first.sections?.found == .failed }
        first.stop()
        let asked = platform.requests.count
        
        let relaunched = contacts("@me:spiral.md", files, platform, book)
        let second = world.makeViewModel(contacts: relaunched)
        world.show(second)
        try await world.waitFor { second.sections?.found == .failed }
        try await world.waitFor { relaunched.lookup.statePublisher.value.hasLooked }
        #expect(second.sections?.found == .failed)
        #expect(platform.requests.count == asked, "Rust's pause holds")
        
        second.context.send(viewAction: .refresh)
        try await world.waitFor { second.sections?.found.names == ["Name of olena"] }
    }
    
    private func contacts(_ userID: String, _ files: TemporaryContactMatchFiles, _ platform: FakePhonePlatform, _ book: FakePhoneBook) -> SpiralContacts {
        let service = AgentPlatformServiceMock()
        service.phoneLookupAnswerToClosure = { await platform.answer(to: $0) }
        let clientProxy = ClientProxyMock(.init(userID: userID))
        clientProxy.spiralContactProfileForReturnValue = .found
        return SpiralContacts(clientProxy: clientProxy, agentPlatformService: service, phoneBook: book, files: files.files)
    }
}

// MARK: - Helpers

/// An account with chats, an assistant and a phone book, and what a view model over them did.
@MainActor
private final class ContactsWorld {
    let number = CurrentValueSubject<OwnPhoneNumberState, Never>(ContactsFixture.number)
    let lookup = CurrentValueSubject<ContactsLookupState, Never>(.found([]))
    let rooms = CurrentValueSubject<[RoomSummary], Never>(CallHistoryFixture.rooms)
    let bookChanges = PassthroughSubject<Void, Never>()
    let lookupService = ContactsLookupServiceMock()
    let session = ContactsFixture.userSession()
    let indicators = UserIndicatorControllerMock()
    var names = [String: String]()
    /// The book doesn't answer.
    var holdsNames = false
    var readable: Set = ["olena"]
    var readableReads = 0
    var waits = ContactsScreenViewModel.Waits(firstAnswer: .seconds(60), progress: .seconds(60))
    var now = ContinuousClock.now
    var date = Date(timeIntervalSince1970: 1_797_940_800)
    private(set) var actions = [ContactsScreenViewModelAction]()
    private var cancellables = Set<AnyCancellable>()
    
    var clientProxy: ClientProxyMock {
        session.clientProxy as! ClientProxyMock // swiftlint:disable:this force_cast
    }
    
    var service: AgentPlatformServiceMock {
        session.agentPlatformService as! AgentPlatformServiceMock // swiftlint:disable:this force_cast
    }
    
    init() {
        let provider = RoomSummaryProviderMock(.init(state: .loaded([])))
        provider.roomListPublisher = rooms.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = provider
        clientProxy.userIdentityForFallBackToServerReturnValue = .success(nil)
        lookupService.statePublisher = lookup.asCurrentValuePublisher()
        lookupService.phoneBookChangesPublisher = bookChanges.eraseToAnyPublisher()
        lookupService.allowContactsReturnValue = .full
        lookupService.readableContactsClosure = { [weak self] in
            // Counted once it is read: the mock counts before.
            defer { self?.readableReads += 1 }
            return self?.readable
        }
        lookupService.namesOfContactsClosure = { [weak self] contactIDs in
            guard let self else { return [:] }
            if holdsNames { try? await Task.sleep(for: .seconds(60)) }
            return names.filter { contactIDs.contains($0.key) }
        }
    }
    
    func makeViewModel(contacts: SpiralContacts? = nil) -> ContactsScreenViewModel {
        let numberService = OwnPhoneNumberServiceMock()
        numberService.statePublisher = number.asCurrentValuePublisher()
        let contacts = contacts ?? SpiralContacts(number: numberService, links: PhoneLinkServiceMock(), lookup: lookupService,
                                                  store: ContactMatchStore(userID: "@me:spiral.md")) { }
        let viewModel = ContactsScreenViewModel(contacts: contacts,
                                                userSession: session,
                                                userIndicatorController: indicators,
                                                analytics: AnalyticsServiceMock(.init()),
                                                waits: waits,
                                                clock: { [weak self] in self?.now ?? .now },
                                                now: { [weak self] in self?.date ?? .now })
        viewModel.actionsPublisher
            .sink { [weak self] in self?.actions.append($0) }
            .store(in: &cancellables)
        return viewModel
    }
    
    func show(_ viewModel: ContactsScreenViewModel) {
        viewModel.setTabShown(true)
        viewModel.setAppInFront(true)
        viewModel.context.send(viewAction: .appeared)
    }
    
    func open() -> ContactsScreenViewModel {
        let viewModel = makeViewModel()
        show(viewModel)
        return viewModel
    }
    
    func openWithPeople() async throws -> ContactsScreenViewModel {
        let viewModel = open()
        try await waitFor { viewModel.sections?.people.isEmpty == false }
        return viewModel
    }
    
    /// The direct chat of a person, where they are as given; nil for a membership that can't be read.
    func chat(with name: String, membership: MembershipState?, gate: Gate? = nil) {
        clientProxy.directRoomForUserIDClosure = { _ in .success("!\(name)") }
        room("!\(name)", with: "@\(name):spiral.md", membership: membership, gate: gate)
    }
    
    func room(_ roomID: String, with userID: String, membership: MembershipState?, gate: Gate? = nil) {
        let member = membership.map { RoomMemberProxyMock(with: .init(userID: userID, membership: $0)) }
        let room = JoinedRoomProxyMock(.init(id: roomID, isDirect: true, members: [member].compactMap(\.self)))
        clientProxy.roomForIdentifierClosure = { _ in
            await gate?.wait()
            return .joined(room)
        }
    }
    
    func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}

/// Holds whoever waits until it is opened.
@MainActor
private final class Gate {
    private var isOpen = false
    
    func open() {
        isOpen = true
    }
    
    func wait() async {
        while !isOpen, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

private extension ContactsLookupState {
    static func found(_ names: [String]) -> ContactsLookupState {
        .init(access: .full, isPrivacyNoteAccepted: true, matches: names.map(ContactsFixture.match), lastRoundEnd: .askedAboutAll, hasLooked: true)
    }
}

private extension FoundSection {
    var names: [String]? {
        if case .people(let people) = self { people.map(\.title) } else { nil }
    }
}

private extension ContactsScreenViewModel {
    /// Everybody, whatever is searched for.
    var sections: ContactsSections? {
        if case .people(let sections) = context.viewState.content { sections } else { nil }
    }
    
    func person(_ name: String) -> ContactPerson? {
        sections?.people.first { $0.handle == "@\(name)" }
    }
}
