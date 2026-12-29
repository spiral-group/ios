//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): drives Rust's round of matching (`SpiralPhoneLookupRound`): does each step it names,
// gives the answer back, and does with the store what it says. What is asked, how many, in what order, what a refusal means
// and which matches stay is all decided there.
//

import Foundation
import MatrixRustSDK

nonisolated struct ContactMatcher {
    struct Requests {
        let readStatus: @Sendable () async -> SpiralPhoneLookupAnswer
        let lookUp: @Sendable (_ hashes: [String]) async -> SpiralPhoneLookupAnswer
    }
    
    enum End {
        /// Nothing was asked. It says nothing to the person: what the last round said stays, its failure too. Whoever left the
        /// phone book may have gone from the matches all the same.
        case nothingToAsk
        /// `roundEnd` is `nil` when it isn't about the contacts: the account's number or the permission say it themselves.
        case ended(ContactsRoundEnd?, checkProfiles: [String])
        /// Cancelled, forgotten meanwhile, or the store couldn't be read or written: nothing changed.
        case notStored
    }
    
    let requests: Requests
    let phoneBook: PhoneBookProtocol
    let normalizer: PhoneNumberNormalizerProtocol
    let store: ContactMatchStore
    
    /// One round, its result stored. Thousands of numbers parsed and hashed, answers of a thousand people
    /// read: off the caller's thread.
    ///
    /// Whether anything is asked is the round's to say. One for a phone book that changed asks for nothing: it takes out whoever
    /// left the book.
    ///
    /// - Parameter lastStatus: the newest answer to `GET /me/phone` the app has, from any screen.
    @concurrent
    func run(_ reason: SpiralPhoneLookupReason, now: Date, lastStatus: SpiralPhoneLookupAnswer?) async -> End {
        // Read first: whatever is forgotten from here on makes the write below a no-op.
        let generation = store.generation
        let stored = try? store.contacts()
        // Before the phone's first unlock neither can be read, and a phone book that seems empty would take every match away. For
        // a round the person waits for, a store that can't be read is one to fill again.
        if reason == .bookChanged, stored == nil { return .notStored }
        let round = SpiralPhoneLookupRound(start: .init(canReadContacts: phoneBook.access.canRead,
                                                        reason: reason,
                                                        nowMs: Int64(now.timeIntervalSince1970 * 1000),
                                                        memory: stored?.memory,
                                                        lastStatus: lastStatus))
        var book = Book()
        var step = round.start()
        while let current = step, !Task.isCancelled {
            switch current {
            case .readStatus:
                step = await round.status(answer: requests.readStatus())
            case .readBook(let region):
                do {
                    book = try await Book(numbers: phoneBook.numbers(), region: region, normalizer: normalizer)
                } catch {
                    MXLog.warning("The phone book couldn't be read: \(PhoneLookupLog.kind(of: error))")
                    step = round.bookUnreadable()
                    continue
                }
                // A store that can't be read gives neither: the round fills it again.
                let stored = (try? store.contacts()) ?? StoredContacts()
                step = round.book(entries: book.entries, stored: stored.matches.map(book.stored), cursor: stored.cursor)
            case .lookup(let batch, let hashes):
                // Nothing more is sent for an account that went.
                guard store.generation == generation else { return .notStored }
                let answer = await requests.lookUp(hashes)
                step = round.answer(batch: batch, answer: answer)
            case .done(let outcome):
                return finish(outcome, book: book, generation: generation, now: now)
            }
        }
        return .notStored
    }
    
    /// The store's change first, whatever the round came to.
    private func finish(_ outcome: SpiralPhoneLookupOutcome, book: Book, generation: Int, now: Date) -> End {
        let roundEnd = ContactsRoundEnd(outcome.result, now: now)
        let isStored = switch outcome.store {
        case .leave:
            true
        case .empty:
            { store.forgetThePhoneBook(); return true }()
        case .remember(let memory):
            store.update(generation: generation) { $0.memory = memory }
        case .write(let cursor, let memory, let keep, let add):
            store.update(generation: generation) { contacts in
                let kept = Set(keep)
                contacts.matches = contacts.matches.filter { kept.contains($0.id) } + add.compactMap(book.match)
                contacts.cursor = cursor
                contacts.memory = memory
                if case .matched = outcome.result {
                    contacts.lastRoundEnd = roundEnd
                }
            }
        }
        // Not the round's affair, which counts E.164 alone: whatever it says of the matches, their forms are as the book has them now.
        if isStored, !book.entries.isEmpty {
            store.update(generation: generation) { $0.matches = $0.matches.map(book.withForm) }
        }
        // Rust's descriptions print counts only.
        MXLog.info("Contacts matched: \(book.entries.count) numbers, \(outcome), stored: \(isStored)")
        guard isStored else { return .notStored }
        return outcome.result == .nothingToAsk ? .nothingToAsk : .ended(roundEnd, checkProfiles: outcome.checkProfiles)
    }
    
    /// The phone book as a round counts it: Rust gets a contact as a number that means nothing outside the round.
    private struct Book {
        private(set) var entries: [SpiralPhoneBookEntry] = []
        /// Each entry's contact, by the entry's place.
        private var contactIDs: [String] = []
        private var places: [String: UInt32] = [:]
        /// `ContactMatch.foundAs`, by the contact and the number.
        private var forms: [[String]: String] = [:]
        
        init() { }
        
        init(numbers: [PhoneBookNumber], region: String?, normalizer: PhoneNumberNormalizerProtocol) {
            for (number, e164) in zip(numbers, normalizer.normalize(numbers.map(\.number), region: region)) {
                let place = places[number.contactID] ?? UInt32(places.count)
                places[number.contactID] = place
                guard let e164 else { continue }
                entries.append(SpiralPhoneBookEntry(contact: place, number: e164))
                contactIDs.append(number.contactID)
                // Written twice in one contact, E.164 before the other.
                let key = [number.contactID, e164]
                if forms[key] != e164 {
                    forms[key] = ContactMatch.form(of: e164, writtenAs: number.number)
                }
            }
        }
        
        /// As it is for one the book hasn't: whether it stays is the round's to say.
        func withForm(_ match: ContactMatch) -> ContactMatch {
            var match = match
            match.foundAs = forms[[match.contactID, match.number]] ?? match.foundAs
            return match
        }
        
        func stored(_ match: ContactMatch) -> SpiralStoredContactMatch {
            SpiralStoredContactMatch(id: match.id, contact: places[match.contactID], number: match.number, userId: match.userID)
        }
        
        func match(_ new: SpiralNewContactMatch) -> ContactMatch? {
            guard entries.indices.contains(Int(new.entry)) else { return nil }
            return withForm(ContactMatch(id: UUID().uuidString, contactID: contactIDs[Int(new.entry)], number: entries[Int(new.entry)].number, userID: new.userId))
        }
    }
}

nonisolated extension ContactsRoundEnd {
    /// `nil` for what isn't about the contacts: the account's number or the permission say it themselves, and a round that asked
    /// nothing says nothing.
    ///
    /// - Parameter now: The round's time. Where the server doesn't say when its day ends, the UTC day it counts by does.
    init?(_ result: SpiralPhoneLookupResult, now: Date) {
        switch result {
        case .matched(let notAsked, _) where notAsked == 0:
            self = .askedAboutAll
        case .matched(_, let resetsAtMs):
            let day: TimeInterval = 24 * 60 * 60
            self = .askedAboutPart(restAt: resetsAtMs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
                ?? Date(timeIntervalSince1970: (now.timeIntervalSince1970 / day).rounded(.down) * day + day))
        case .bookUnreadable, .failed:
            self = .failed
        case .noContactsPermission, .numberRequired, .unavailable, .notForThisAccount, .nothingToAsk:
            return nil
        }
    }
}
