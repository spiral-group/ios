//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): whom CallKit is told a call is with. A call with somebody the phone book found is reported with their
// number, so that iOS shows it, and their row of Recents, as the contact. Everybody else's keeps the handle it had: a group's, an
// assistant's, an unknown person's.
//
// The person is found once, at a call's first report, and carried: everything said of the call after that has the same handle, or
// its row in Recents would split in two.
//

import CallKit
import Combine
import Foundation
import Intents

/// Whom one call is with. Every report of the call and of its ring holds this very object, so a number taken back is taken from all.
final class CallKitPerson: Equatable {
    fileprivate let accountID: String?
    /// `nil` for anybody the phone book doesn't have, or whose match ended.
    fileprivate(set) var caller: PhoneBookCaller?
    
    fileprivate init(accountID: String?, caller: PhoneBookCaller? = nil) {
        self.accountID = accountID
        self.caller = caller
    }
    
    /// `nil` leaves the call the handle of anybody else's.
    var handle: CXHandle? {
        caller.map { CXHandle(type: .phoneNumber, value: $0.number) }
    }
    
    static func == (lhs: CallKitPerson, rhs: CallKitPerson) -> Bool {
        lhs === rhs
    }
}

final class CallKitPeople {
    /// More rings than come in the time a push takes to be delivered again, and than `CallKitService` itself knows.
    private static let maxRings = 40
    
    private let callers: PhoneBookCallers
    private let matchedCalls: MatchedCalls
    private let provider: CXProviderProtocol
    
    private var sessionsPublisher: CurrentValuePublisher<[UserSessionProtocol], Never>?
    private var signedInUserIDs: (() -> [String])?
    private var sessionsCancellable: AnyCancellable?
    private var matchesCancellables = [String: AnyCancellable]()
    
    /// By the ring's event, the newest last.
    private var rings = [(ringID: String, person: CallKitPerson)]()
    /// Those given a number, while anything holds them.
    private let withNumber = NSHashTable<CallKitPerson>.weakObjects()
    
    /// The number went with its match: the calls that hold the person go on as anybody's, and CallKit is to be told.
    var numberTakenBack: ((CallKitPerson) -> Void)?
    
    /// The accounts signed in, one still being restored included.
    private var accountIDs: [String] {
        signedInUserIDs?() ?? sessionsPublisher?.value.map(\.clientProxy.userID) ?? []
    }
    
    init(callers: PhoneBookCallers, matchedCalls: MatchedCalls, provider: CXProviderProtocol) {
        self.callers = callers
        self.matchedCalls = matchedCalls
        self.provider = provider
    }
    
    /// Follows who was found for each live account.
    func observeSessions(_ sessionsPublisher: CurrentValuePublisher<[UserSessionProtocol], Never>, signedInUserIDs: (() -> [String])?) {
        self.sessionsPublisher = sessionsPublisher
        self.signedInUserIDs = signedInUserIDs
        sessionsCancellable = sessionsPublisher.sink { [weak self] in self?.follow($0) }
    }
    
    // MARK: - Whom a call is with
    
    /// The person of the ring `ringID`, the same for each of its pushes.
    ///
    /// - Parameters:
    ///   - callerID: Who rings in a direct chat; `nil` for a group, whose row is the group's.
    ///   - callHere: Whom a call of the same chat that is here already is with: a ring into it stays in its row.
    func person(ofRing ringID: String, by callerID: String?, callHere: CallKitPerson?, accountID: String) -> CallKitPerson {
        if let known = rings.first(where: { $0.ringID == ringID }) { return known.person }
        let person = callHere ?? person(callerID, of: accountID)
        rings = rings.suffix(Self.maxRings - 1) + [(ringID, person)]
        return person
    }
    
    /// The person of a call placed here; `nil` for a group's and an assistant's.
    func person(_ personID: String?, of accountID: String?) -> CallKitPerson {
        guard let personID, let accountID,
              let caller = callers.caller(personID, of: accountID, amongAccounts: accountIDs, calls: matchedCalls) else {
            return CallKitPerson(accountID: accountID)
        }
        matchedCalls.note(caller.matchID, userID: accountID)
        // CallKit takes only the kinds of handle it was told of.
        setTakesPhoneNumbers(true)
        let person = CallKitPerson(accountID: accountID, caller: caller)
        withNumber.add(person)
        return person
    }
    
    /// Tells the system of a call with a contact, by their number, for its suggestions and Siri. It goes with the match. `false` for
    /// anybody else, whose call is donated as before.
    func donate(_ person: CallKitPerson, displayName: String, isVoiceCall: Bool, direction: INInteractionDirection) async -> Bool {
        guard let caller = person.caller, let accountID = person.accountID else { return false }
        do {
            try await CallDonations.interaction(with: caller, displayName: displayName, isVoiceCall: isVoiceCall, direction: direction).donate()
        } catch {
            MXLog.error("Failed donating a call with a contact: \(PhoneLookupLog.kind(of: error))")
        }
        // The match may have ended while the system took it.
        if !matchedCalls.matchIDs(of: accountID).contains(caller.matchID) {
            matchedCalls.oweDonations(of: [caller.matchID])
            deleteOwedDonations()
        }
        return true
    }
    
    /// CallKit refuses the ring of somebody blocked in the iPhone, whom it knows by their number.
    static func isCallerBlocked(_ refusal: Error?) -> Bool {
        (refusal as? CXErrorCodeIncomingCallError)?.code == .filteredByBlockList
    }
    
    // MARK: - Private
    
    private func follow(_ sessions: [UserSessionProtocol]) {
        matchesCancellables = Dictionary(sessions.compactMap { session in
            guard let lookup = session.contacts?.lookup else { return nil }
            let userID = session.clientProxy.userID
            let cancellable = lookup.statePublisher.map { Set($0.matches.map(\.id)) }.removeDuplicates().sink { [weak self] matchIDs in
                self?.matchesChanged(matchIDs, of: userID)
            }
            return (userID, cancellable)
        }) { _, last in last }
        updateTakesPhoneNumbers()
        deleteOwedDonations()
    }
    
    /// A match that ends takes its number from the calls that still run, and what was donated with it. The rows of Recents stay,
    /// since an app can't touch them; a tap on one finds nobody then.
    private func matchesChanged(_ matchIDs: Set<String>, of userID: String) {
        matchedCalls.end(of: userID, except: matchIDs)
        for person in withNumber.allObjects where person.accountID == userID {
            guard let caller = person.caller, !matchIDs.contains(caller.matchID) else { continue }
            person.caller = nil
            withNumber.remove(person)
            numberTakenBack?(person)
        }
        updateTakesPhoneNumbers()
        deleteOwedDonations()
    }
    
    /// Also what the last launch couldn't have deleted. A moment later: an account's sessions go first at its sign-out, then its calls.
    private func deleteOwedDonations() {
        guard !ProcessInfo.isRunningTests else { return }
        Task { [matchedCalls] in await CallDonations.deleteOwed(in: matchedCalls) }
    }
    
    private func updateTakesPhoneNumbers() {
        let sessions = sessionsPublisher?.value ?? []
        let hasMatches = sessions.contains { $0.contacts?.lookup.statePublisher.value.matches.isEmpty == false }
        // An account still being restored may have some: until it says, it stays as it was.
        let isRestoring = !Set(accountIDs).subtracting(sessions.map(\.clientProxy.userID)).isEmpty
        setTakesPhoneNumbers(hasMatches || (isRestoring && matchedCalls.takesPhoneNumbers))
    }
    
    private func setTakesPhoneNumbers(_ takesPhoneNumbers: Bool) {
        guard takesPhoneNumbers != matchedCalls.takesPhoneNumbers else { return }
        matchedCalls.takesPhoneNumbers = takesPhoneNumbers
        provider.configuration = CallKitService.makeProviderConfiguration(takesPhoneNumbers: takesPhoneNumbers)
    }
}
