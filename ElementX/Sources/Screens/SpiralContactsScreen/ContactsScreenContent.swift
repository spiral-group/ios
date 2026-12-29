//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): what Contacts says of the people it knows. Who may look up, when, and what a round's end means are
// Rust's and the server's, read from `OwnPhoneNumberState` and `ContactsLookupState`: nothing here decides them.
//

import Foundation

nonisolated enum ContactsScreenContent: Equatable {
    /// What is known isn't read yet.
    case loading
    case people(ContactsSections)
}

/// The list, from the top.
nonisolated struct ContactsSections: Equatable {
    /// What the person can do to see their contacts here.
    var card: ContactsCard?
    /// The day's lookups ended before the phone book did: the rest is checked tomorrow. No error, and said until that day only.
    var isLimitReached = false
    var found = FoundSection.hidden
    /// iOS lets the app read only the contacts the person chose.
    var isAccessLimited = false
    /// Nobody to show but one's assistants.
    var empty: ContactsEmpty?
    var chats = [ContactPerson]()
    var assistants = [ContactPerson]()
}

nonisolated enum ContactsCard: Equatable {
    /// «See who you know here»: the account has no number, and only somebody with one may look others up.
    case addNumber
    /// «Find people you know»: our own words before the system's question.
    case findPeople
    /// «No access to your contacts».
    case noAccess
}

/// «Already on Spiral».
nonisolated enum FoundSection: Equatable {
    /// Nothing to say: the feature isn't there, a card says what to do first, or part of the book waits for tomorrow.
    case hidden
    /// The first round is on its way.
    case looking
    case people([ContactPerson])
    /// The whole phone book was asked about, and nobody of it is here.
    case nobody
    /// It couldn't be checked, and there is nobody from before: that isn't «nobody».
    case failed
}

nonisolated enum ContactsEmpty: Equatable {
    /// Everything was read, and there is nobody.
    case nobody
    /// Something isn't read yet: only what will be here is said.
    case notKnown
}

nonisolated extension ContactsSections {
    /// - Parameters:
    ///   - lists: Everyone there is.
    ///   - number: The account's own number.
    ///   - lookup: How far the phone book was checked.
    ///   - now: «Tomorrow» is said of the day it was found out on.
    init(lists: ContactLists, number: OwnPhoneNumberState, lookup: ContactsLookupState, now: Date) {
        let isLookedUp = number.canLookUp && lookup.isAllowed
        card = Self.card(number: number, lookup: lookup)
        found = Self.found(lists: lists, number: number, lookup: lookup)
        isAccessLimited = isLookedUp && lookup.access == .limited
        var isPartAsked = false
        if isLookedUp, case .askedAboutPart(let restAt) = lookup.lastRoundEnd {
            isPartAsked = true
            isLimitReached = now < restAt
        }
        chats = lists.chats
        assistants = lists.assistants
        
        // «Nobody» is said of the whole book, and the card to choose more contacts says that it wasn't.
        if isAccessLimited, found == .nobody { found = .hidden }
        
        if card == nil, !isAccessLimited, chats.isEmpty, [.hidden, .nobody].contains(found) {
            empty = lists.areChatsKnown && !isPartAsked ? .nobody : .notKnown
            // «No contacts yet» says it for both.
            found = .hidden
        }
    }
    
    /// The number comes first: without one the contacts would be asked for in vain.
    private static func card(number: OwnPhoneNumberState, lookup: ContactsLookupState) -> ContactsCard? {
        switch number {
        case .unknown, .unavailable:
            nil
        case .missing:
            .addNumber
        case .added(_, canLookUp: false):
            // The server holds the lookups back: there is nothing to do about it here.
            nil
        case .added(_, canLookUp: true):
            switch lookup.access {
            case _ where !lookup.isPrivacyNoteAccepted: .findPeople
            case .notAsked: .findPeople
            case .denied: .noAccess
            case .limited, .full: nil
            }
        }
    }
    
    private static func found(lists: ContactLists, number: OwnPhoneNumberState, lookup: ContactsLookupState) -> FoundSection {
        // Also while nothing is known of the number, whatever the lookup says of its rounds: a server without phone numbers never
        // answers, and there is nothing to try again.
        guard number.canLookUp, lookup.isAllowed else { return .hidden }
        guard let found = lists.found else { return .looking }
        guard found.isEmpty else { return .people(found) }
        return switch lookup.lastRoundEnd {
        case .askedAboutAll: .nobody
        case .askedAboutPart: .hidden
        case .failed: .failed
        case nil: .looking
        }
    }
    
    // MARK: - The headings
    
    enum Heading {
        /// «Already on Spiral».
        case found
        case chats
        case assistants
    }
    
    var showsFound: Bool {
        found != .hidden || isAccessLimited
    }
    
    /// The highest on the screen; none with a card alone, or with nobody at all.
    var firstHeading: Heading? {
        if showsFound {
            .found
        } else if !chats.isEmpty {
            .chats
        } else {
            assistants.isEmpty ? nil : .assistants
        }
    }
    
    // MARK: - Who there is
    
    var people: [ContactPerson] {
        let found = if case .people(let found) = found { found } else { [ContactPerson]() }
        return found + chats + assistants
    }
    
    // MARK: - Where things stand
    
    /// What stands where, from the top, for `ContactTapGuard`.
    var order: [String] {
        var order = [String]()
        if let card { order.append("\(card)") }
        if isLimitReached { order.append("limit") }
        switch found {
        case .hidden: break
        case .people(let people): order += ["found"] + people.map(\.userID)
        case .looking, .nobody, .failed: order += ["found", "\(found)"]
        }
        if isAccessLimited { order.append("limited") }
        if empty != nil { order.append("empty") }
        if !chats.isEmpty { order += ["chats"] + chats.map(\.userID) }
        if !assistants.isEmpty { order += ["assistants"] + assistants.map(\.userID) }
        return order
    }
}
