//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): Spiral's calls in the iPhone's Recents as the phone book has the person, and Spiral among the ways to
// call in their contact card. This says whose number the system is given for a call, and whom a number it hands back is.
//
// iOS does the matching: a call reported with a phone number shows that contact's name and photo. So a number is given only for
// somebody the phone book found on Spiral (`ContactMatch`) whose contact holds that number still, and nobody else's call changes.
//

import Dispatch
import Foundation
import Intents
import Synchronization

/// Somebody a call is with, as the phone's own book has them: what the system is given of them.
nonisolated struct PhoneBookCaller: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The match's random ID, which goes with the match: nothing of the person can be told from it.
    let matchID: String
    /// In E.164; or as it is written in the book, where iOS finds the contact only by that: one without a country code, in a
    /// phone whose own country is another.
    let number: String
    /// Their contact; `nil` when several hold the number, since then it is for iOS to say which it shows.
    let contactID: String?
    /// The contact's name in the book; `nil` with several contacts, or for one without a name.
    let name: String?
    
    var description: String {
        "PhoneBookCaller(…)"
    }
    
    var debugDescription: String {
        description
    }
}

/// Whom a number the system handed back is: a tap in Recents, on a contact card, or a suggestion of Siri's.
nonisolated enum PhoneBookCallBack: Equatable, CustomStringConvertible {
    /// The person, and the account to call them from.
    case person(personID: String, accountID: String)
    /// Nobody the phone book found. iOS offers Spiral for every contact with a number, also for those who aren't here.
    case nobody
    /// The phone book can't be asked: access to it was refused, so that only Settings gives it, or the system hasn't asked yet.
    case noAccess(isRefused: Bool)
    /// More than one, and nothing says which; or it can't be read now.
    case unclear
    
    var description: String {
        switch self {
        case .person: "person(…)"
        case .nobody: "nobody"
        case .noAccess: "noAccess"
        case .unclear: "unclear"
        }
    }
}

nonisolated struct PhoneBookCallers {
    /// The phone's own book and the app's own matches.
    static let system = PhoneBookCallers(files: .shared, phoneBook: SystemPhoneBook.shared)
    
    let files: ContactMatchFiles
    let phoneBook: PhoneBookProtocol
    var normalizer: PhoneNumberNormalizerProtocol = PhoneNumberNormalizer()
    /// How long a ring may wait for the phone book: iOS ends an app that doesn't report its ring at once.
    var limit: DispatchTimeInterval = .milliseconds(500)
    
    /// The book's own of `personID`, for a call of `accountID`; `nil` leaves the call as those of anybody else.
    ///
    /// Read from the files, not from a session: a ring comes before its account is restored.
    ///
    /// A number can't say which account a row of Recents is of. So of several accounts that found the same person the first
    /// to call them has the number, and the others' calls keep the handle that names their account.
    func caller(_ personID: String, of accountID: String, amongAccounts accountIDs: [String], calls: MatchedCalls) -> PhoneBookCaller? {
        guard phoneBook.access.canRead else { return nil }
        return withinLimit {
            let called = calls.matchIDs(of: accountID)
            let matches = ((try? files.read(userID: accountID))?.matches ?? []).filter { $0.userID == personID }
            // The number of the calls before, should they have two.
            for match in matches.filter({ called.contains($0.id) }) + matches.filter({ !called.contains($0.id) }) {
                guard let (number, holders) = try? held(match) else { continue }
                let isAnothers = accountIDs.contains { otherID in
                    guard otherID != accountID else { return false }
                    let calledThere = calls.matchIDs(of: otherID)
                    guard !calledThere.isEmpty, let theirs = try? files.read(userID: otherID).matches else { return false }
                    return theirs.contains { $0.number == match.number && calledThere.contains($0.id) }
                }
                guard !isAnothers else { continue }
                // Without the country's code iOS may read the digits as another contact's, and show the call as theirs.
                guard holders.allSatisfy({ $0.id == match.contactID || has(match.number, $0) }) else { continue }
                let holder = holders.count == 1 ? holders.first : nil
                return PhoneBookCaller(matchID: match.id, number: number, contactID: holder?.id, name: holder?.name)
            }
            return nil
        } ?? nil
    }
    
    /// Whom `number` is, as Recents hands it back, or as it is written in the contact whose card was tapped.
    ///
    /// - Parameters:
    ///   - matchID: What a donated call carries (`PhoneBookCaller.matchID`): that very match, while it lasts.
    ///   - contactID: The contact iOS names, if it does.
    ///   - accountIDs: The accounts signed in, the one on screen first: it calls somebody several of them found and none has
    ///     called under this number yet.
    func callBack(number: String, matchID: String?, contactID: String?, accountIDs: [String], calls: MatchedCalls) -> PhoneBookCallBack {
        let access = phoneBook.access
        guard access.canRead else { return .noAccess(isRefused: access == .denied) }
        return withinLimit {
            var isUnread = false
            let all: [(accountID: String, match: ContactMatch)] = accountIDs.flatMap { accountID in
                do {
                    return try files.read(userID: accountID).matches.map { (accountID, $0) }
                } catch {
                    isUnread = true
                    return []
                }
            }
            func form(_ match: ContactMatch) -> String? {
                do {
                    return try held(match)?.number
                } catch {
                    isUnread = true
                    return nil
                }
            }
            if let matchID, let exact = all.first(where: { $0.match.id == matchID }), form(exact.match) != nil {
                return .person(personID: exact.match.userID, accountID: exact.accountID)
            }
            let same = normalizer.numbers(Set(all.map(\.match.number)), writtenAs: number)
            let withForms = all.filter { same.contains($0.match.number) }.compactMap { one in form(one.match).map { (accountID: one.accountID, match: one.match, form: $0) } }
            var found = withForms.map { (accountID: $0.accountID, match: $0.match) }
            // Without a country's code the same digits are somebody in each of several: it is whoever's contact has it so written.
            if withForms.contains(where: { $0.form != number }), normalizer.normalize([number], region: nil) == [nil] {
                guard let holders = try? phoneBook.contacts(withNumber: number) else { return .unclear }
                found = found.filter { one in holders.contains { $0.id == one.match.contactID } }
            }
            guard !found.isEmpty else { return isUnread ? .unclear : .nobody }
            let called = found.filter { calls.matchIDs(of: $0.accountID).contains($0.match.id) }
            if !called.isEmpty {
                found = called
            } else if let first = accountIDs.first(where: { accountID in found.contains { $0.accountID == accountID } }) {
                found = found.filter { $0.accountID == first }
            }
            if Set(found.map(\.match.userID)).count > 1, let contactID {
                found = found.filter { $0.match.contactID == contactID }
            }
            guard Set(found.map(\.match.userID)).count == 1, Set(found.map(\.accountID)).count == 1, let one = found.first else { return .unclear }
            return .person(personID: one.match.userID, accountID: one.accountID)
        } ?? .unclear
    }
    
    /// Whether `handle` is a phone number, not the room or the person every other call of Spiral's hands over.
    static func isNumber(_ handle: INPersonHandle?) -> Bool {
        guard let handle, let value = handle.value, !value.contains("@"), !value.hasPrefix("!") else { return false }
        return handle.type == .phoneNumber || value.first.map { $0 == "+" || $0 == "(" || $0.isNumber } == true
    }
    
    /// The one other person of a call in `room`, who may be in the phone book: `nil` for a group, and in a chat with an assistant alone.
    @MainActor static func personCalled(roomInfo: RoomInfoProxyProtocol, members: [RoomMemberProxyProtocol], ownUserID: String) -> String? {
        guard roomInfo.isDM else { return nil }
        let people = NativeCallConfiguration.otherMemberIDs(members: members,
                                                            ownUserID: ownUserID,
                                                            heroIDs: roomInfo.heroes.map(\.userId),
                                                            joinedMembersCount: roomInfo.joinedMembersCount)
            .filter { !SpiralAgentID.isLocalAgent($0, ownUserID: ownUserID) }
        return people.count == 1 ? people.first : nil
    }
    
    // MARK: - Private
    
    /// The match's number in the form iOS finds its contact by, with every contact it finds. `nil` when the contact doesn't hold it
    /// now: one deleted or changed since the last round counts no more, though the match is still there. Throws when the book can't
    /// be read, which isn't a contact without the number.
    ///
    /// The form kept with the match is asked for first, and is the only question while the book is as the last round read it.
    private func held(_ match: ContactMatch) throws -> (number: String, holders: [PhoneBookContact])? {
        func held(as number: String) throws -> (String, [PhoneBookContact])? {
            let holders = try phoneBook.contacts(withNumber: number)
            return holders.contains { $0.id == match.contactID } ? (number, holders) : nil
        }
        if let foundAs = match.foundAs {
            let holders = try phoneBook.contacts(withNumber: foundAs)
            // Is it still written so? iOS may find the contact by a number of another country with the same digits.
            let isAsKept = holders.first { $0.id == match.contactID }?.numbers.contains { ContactMatch.form(of: match.number, writtenAs: $0) == foundAs }
            if isAsKept == true { return (foundAs, holders) }
        }
        if match.foundAs != match.number, let held = try held(as: match.number) { return held }
        let written = try phoneBook.numbers(ofContact: match.contactID)
        return try written.first { !normalizer.numbers([match.number], writtenAs: $0).isEmpty }.flatMap(held(as:))
    }
    
    private func has(_ number: String, _ contact: PhoneBookContact) -> Bool {
        contact.numbers.contains { !normalizer.numbers([number], writtenAs: $0).isEmpty }
    }
    
    /// `nil` when it took longer than `limit`; its late answer is dropped.
    private func withinLimit<Answer: Sendable>(_ read: @escaping @Sendable () -> Answer) -> Answer? {
        let answer = Late<Answer>()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async {
            answer.give(read())
            done.signal()
        }
        guard done.wait(timeout: .now() + limit) == .success else {
            MXLog.warning("The phone book didn't answer in time for a call")
            return nil
        }
        return answer.value
    }
    
    private final class Late<Answer: Sendable>: Sendable {
        private let state = Mutex<Answer?>(nil)
        
        var value: Answer? {
            state.withLock { $0 }
        }
        
        func give(_ answer: Answer) {
            state.withLock { $0 = answer }
        }
    }
}

/// The calls donated to the system with somebody's number, which are taken back with their match. Each is in the group of its match's ID.
///
/// What iOS keeps by itself it keeps: an app can't change or remove a row of Recents.
enum CallDonations {
    static func interaction(with caller: PhoneBookCaller, displayName: String, isVoiceCall: Bool, direction: INInteractionDirection) -> INInteraction {
        // No picture: the contact's own is the system's to show.
        let person = INPerson(personHandle: INPersonHandle(value: caller.number, type: .phoneNumber),
                              nameComponents: nil,
                              displayName: caller.name ?? displayName,
                              image: nil,
                              contactIdentifier: caller.contactID,
                              customIdentifier: caller.matchID)
        let intent = INStartCallIntent(callRecordFilter: nil,
                                       callRecordToCallBack: nil,
                                       audioRoute: .unknown,
                                       destinationType: .normal,
                                       contacts: [person],
                                       callCapability: isVoiceCall ? .audioCall : .videoCall)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = direction
        interaction.groupIdentifier = caller.matchID
        return interaction
    }
    
    /// Asks the system to forget the calls of every match that ended. One it didn't is asked about again at the next launch.
    static func deleteOwed(in calls: MatchedCalls,
                           delete: @escaping (_ groupID: String) async throws -> Void = { try await INInteraction.delete(with: $0) }) async {
        for matchID in calls.donationsToDelete {
            do {
                try await delete(matchID)
                calls.donationDeleted(matchID)
            } catch {
                MXLog.error("A donated call couldn't be deleted: \(PhoneLookupLog.kind(of: error))")
            }
        }
    }
}

extension PhoneBookCallers {
    /// What a call back to `contact` comes to when the system names them by a number; `nil` when it doesn't.
    @MainActor func callBack(to contact: INPerson?, isVoiceCall: Bool, accountIDs: [String], calls: MatchedCalls) -> AppCoordinator.CallBack? {
        guard let contact, Self.isNumber(contact.personHandle), let number = contact.personHandle?.value else { return nil }
        return switch callBack(number: number, matchID: contact.customIdentifier, contactID: contact.contactIdentifier, accountIDs: accountIDs, calls: calls) {
        case .person(let personID, let accountID): .person(personID: personID, accountID: accountID, isVoiceCall: isVoiceCall)
        case .nobody: .nobodyFound
        case .noAccess(let isRefused): .noContactsAccess(isRefused: isRefused)
        case .unclear: .openTheChat
        }
    }
}
