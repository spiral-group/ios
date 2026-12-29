//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): which matches of the phone book had a call under their number, and what of it the system is still to
// forget. Only the matches' random IDs: the numbers and the people stay in the account's sealed file (`ContactMatchFiles`).
//
// In the notification extension too, which has the Recents table's file for the call's push and touches neither.
//

import Foundation

/// The calls given the phone book's number, account by account, beside the Recents table (`CallKitRoomRouting.matchedCalls`).
nonisolated struct MatchedCalls {
    /// `[userID: [matchID]]`.
    private static let callsByAccountKey = "callKitMatchedCallsByAccount"
    private static let donationsToDeleteKey = "callKitDonationsToDelete"
    private static let takesPhoneNumbersKey = "callKitTakesPhoneNumbers"
    
    /// `nil` for `.standard`.
    let suiteName: String?
    
    private var userDefaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }
    
    private var callsByAccount: [String: [String]] {
        userDefaults.dictionary(forKey: Self.callsByAccountKey) as? [String: [String]] ?? [:]
    }
    
    /// Whether the system was last told that Spiral calls numbers, which offers it on every contact's card.
    var takesPhoneNumbers: Bool {
        get { userDefaults.bool(forKey: Self.takesPhoneNumbersKey) }
        nonmutating set { userDefaults.set(newValue, forKey: Self.takesPhoneNumbersKey) }
    }
    
    /// The matches `userID`'s account had a call with under their number: its rows in Recents, and its donated calls.
    func matchIDs(of userID: String) -> Set<String> {
        Set(callsByAccount[userID] ?? [])
    }
    
    func note(_ matchID: String, userID: String) {
        var table = callsByAccount
        guard table[userID]?.contains(matchID) != true else { return }
        table[userID, default: []].append(matchID)
        userDefaults.set(table, forKey: Self.callsByAccountKey)
    }
    
    /// The account's matches are only these now, none for an account that goes. What was donated for the others is to be deleted.
    func end(of userID: String, except matchIDs: Set<String> = []) {
        var table = callsByAccount
        guard let called = table[userID] else { return }
        let ended = called.filter { !matchIDs.contains($0) }
        guard !ended.isEmpty else { return }
        table[userID] = called.count == ended.count ? nil : called.filter(matchIDs.contains)
        userDefaults.set(table, forKey: Self.callsByAccountKey)
        oweDonations(of: ended)
    }
    
    /// Every account goes.
    func endAll() {
        callsByAccount.keys.forEach { end(of: $0) }
    }
    
    /// The groups of donated calls the system is still to forget.
    var donationsToDelete: [String] {
        userDefaults.stringArray(forKey: Self.donationsToDeleteKey) ?? []
    }
    
    func oweDonations(of matchIDs: [String]) {
        let owed = donationsToDelete
        userDefaults.set(owed + matchIDs.filter { !owed.contains($0) }, forKey: Self.donationsToDeleteKey)
    }
    
    func donationDeleted(_ matchID: String) {
        userDefaults.set(donationsToDelete.filter { $0 != matchID }, forKey: Self.donationsToDeleteKey)
    }
}
