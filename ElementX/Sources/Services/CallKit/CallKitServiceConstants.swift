//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

// AGENT-PLATFORM (Brief 0067): upstream's `ElementCallServiceNotificationKey`, renamed (ADR-0079).
nonisolated enum CallKitNotificationKey: String {
    case roomID
    case roomDisplayName
    // AGENT-PLATFORM (Brief 0063): native CallKit banner identity (caller, avatar, DM-ness)
    // plus the clock-safe ring duration replacing upstream's absolute `expirationDate`.
    case callerID
    case callerDisplayName
    case callerAvatarData
    /// When an incoming call is set to ring, there will be a `m.rtc.notification`event  (MSC4075).
    /// Keep the notification event id as it is needed to decline calls (MSC4310).
    case rtcNotifyEventID
    /// AGENT-PLATFORM (1.0.5, ring end): the server timestamp of that `m.rtc.notification` event, in milliseconds.
    /// Read against the caller's call membership in the room's state, it tells a call that already ended from one
    /// whose state hasn't synced to this device yet.
    case rtcNotifyTimestamp
    /// How long the incoming call should still ring, in seconds.
    ///
    /// A DURATION, not a deadline, and that is the whole point (audit
    /// W6-5-3). This used to be an absolute `Date` derived from a server
    /// timestamp, which the app then compared against its own wall clock
    /// with no tolerance at all — so a device running even slightly ahead
    /// of the homeserver decided every ring had already expired and
    /// reported it as missed before it could ring once.
    ///
    /// The NSE computes it from two SERVER timestamps (the event's and the
    /// expiry's), so whatever the device thinks the time is cancels out of
    /// the subtraction entirely.
    case remainingRingSeconds
    case isVoiceCall
    /// Whether the ringing room is a DM. Decides the CallKit banner name:
    /// a DM rings as the person, a group as "Group — Person". The room's
    /// display name alone cannot make that call — for a DM it already IS
    /// the caller's name.
    case isDM
    /// AGENT-PLATFORM (1.0.4): the account the call's notification came for,
    /// which a decline sent before its session restored is sent as.
    case receiverID
}

// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the VoIP payload the NSE hands CallKit, built in one place so a test can
// read it. `receiverID` is the account the call's notification matched: its ring is watched, answered and declined there.
nonisolated enum CallKitVoIPPayload {
    // swiftlint:disable:next function_parameter_count
    static func make(roomID: String,
                     roomDisplayName: String,
                     isDM: Bool,
                     callerID: String,
                     callerDisplayName: String?,
                     callerAvatarData: Data?,
                     remainingRingSeconds: Int,
                     rtcNotifyEventID: String,
                     rtcNotifyTimestamp: UInt64,
                     isVoiceCall: Bool,
                     receiverID: String) -> [String: Any] {
        var payload: [String: Any] = [CallKitNotificationKey.isDM.rawValue: isDM,
                                      CallKitNotificationKey.roomID.rawValue: roomID,
                                      CallKitNotificationKey.roomDisplayName.rawValue: roomDisplayName,
                                      CallKitNotificationKey.callerID.rawValue: callerID,
                                      CallKitNotificationKey.callerDisplayName.rawValue: callerDisplayName ?? roomDisplayName,
                                      CallKitNotificationKey.remainingRingSeconds.rawValue: remainingRingSeconds,
                                      CallKitNotificationKey.rtcNotifyEventID.rawValue: rtcNotifyEventID,
                                      CallKitNotificationKey.rtcNotifyTimestamp.rawValue: Int(clamping: rtcNotifyTimestamp),
                                      CallKitNotificationKey.isVoiceCall.rawValue: isVoiceCall,
                                      CallKitNotificationKey.receiverID.rawValue: receiverID]
        payload[CallKitNotificationKey.callerAvatarData.rawValue] = callerAvatarData
        return payload
    }
}

// AGENT-PLATFORM (1.0.4, multi-account iOS-3): what a CallKit call's handle says, which is all a Recents redial hands
// back: the caller (a ring) or the room (a call placed here), and the account the call was for, so the redial opens
// there. Two accounts rung by one person get two entries rather than one that opens in either.
nonisolated struct CallKitRecentsHandle: Equatable {
    /// The caller's Matrix ID for a ring, the room ID for a call placed here.
    let value: String
    /// The account; `nil` in an entry from before 1.0.4.
    let userID: String?

    /// Never in a Matrix user ID, so the last one splits off the account.
    private static let separator: Character = "|"

    init(value: String, userID: String?) {
        self.value = value
        self.userID = userID
    }

    /// Reads a handle back; one without an account (before 1.0.4) is all value.
    init(_ handle: String) {
        guard let index = handle.lastIndex(of: Self.separator),
              MatrixEntityRegex.isMatrixUserIdentifier(String(handle[handle.index(after: index)...])) else {
            self.init(value: handle, userID: nil)
            return
        }
        self.init(value: String(handle[..<index]), userID: String(handle[handle.index(after: index)...]))
    }

    var handle: String {
        userID.map { "\(value)\(Self.separator)\($0)" } ?? value
    }
}

// AGENT-PLATFORM (Brief 0063): CallKit handle -> room routing for Recents redial;
// replaces upstream's `CallKitServiceNotificationDiscardDelta` constant.
// AGENT-PLATFORM (1.0.4, multi-account iOS-2): kept per account, so one account's
// sign-out forgets only its own Recents, in the defaults it is given (tests use their own).
nonisolated struct CallKitRoomRouting {
    /// `[userID: [handle: roomID]]`.
    private static let roomIDsByAccountKey = "callKitRoomIDsByAccount"
    /// The table before 1.0.4, one for every account: `[handle: roomID]`.
    private static let unownedRoomIDsByHandleKey = "callKitRoomIDsByHandle"
    /// The account that wrote the table before 1.0.4, the only one that may adopt it (`assignUnownedEntries`).
    private static let unownedRoomIDsWriterKey = "callKitRoomIDsByHandleWriter"

    /// The app's table, in `UserDefaults.standard` as before 1.0.4.
    static let standard = CallKitRoomRouting(suiteName: nil)

    /// The defaults' suite, `nil` for `.standard`. A name rather than the defaults, which aren't `Sendable`.
    private let suiteName: String?

    init(suiteName: String?) {
        self.suiteName = suiteName
    }

    /// AGENT-PLATFORM (1.0.5): the calls given the phone book's number, in the same defaults and gone with the same account.
    var matchedCalls: MatchedCalls {
        MatchedCalls(suiteName: suiteName)
    }

    private var userDefaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    func store(roomID: String, for handle: String, userID: String) {
        var table = roomIDsByAccount
        table[userID, default: [:]][handle] = roomID
        userDefaults.set(table, forKey: Self.roomIDsByAccountKey)
    }

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the room a Recents handle calls back into, in `userID`'s account
    /// only: nothing for an account signed out, though another account has the handle.
    func roomID(for handle: String, userID: String) -> String? {
        roomIDsByAccount[userID]?[handle]
    }

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): every account's room for a handle that names no account (one
    /// account signed in at the call, or a Recents entry from before 1.0.4). One alone is that account's; two are a
    /// guess the redial never makes.
    func entries(for handle: String) -> [(roomID: String, userID: String)] {
        roomIDsByAccount.compactMap { userID, table in table[handle].map { (roomID: $0, userID: userID) } }
    }

    /// AGENT-PLATFORM (1.0.4): names the account that wrote the table before 1.0.4, the one live in 1.0.3, once, before
    /// any account restores. Without a writer (`nil`) the table is forgotten: another account adopting it would redial
    /// into rooms it may not be in.
    func assignUnownedEntries(toWriter writer: String?) {
        guard userDefaults.object(forKey: Self.unownedRoomIDsByHandleKey) != nil,
              userDefaults.string(forKey: Self.unownedRoomIDsWriterKey) == nil else { return }
        guard let writer else {
            forgetUnownedEntries()
            return
        }
        userDefaults.set(writer, forKey: Self.unownedRoomIDsWriterKey)
    }

    /// The table before 1.0.4 becomes its writer's, once, when that account's session is restored; any other account
    /// adopts nothing. An entry the account has already wins.
    func adoptUnownedEntries(userID: String) {
        guard let unowned = userDefaults.dictionary(forKey: Self.unownedRoomIDsByHandleKey) as? [String: String],
              userDefaults.string(forKey: Self.unownedRoomIDsWriterKey) == userID else { return }
        var table = roomIDsByAccount
        table[userID, default: [:]].merge(unowned) { current, _ in current }
        userDefaults.set(table, forKey: Self.roomIDsByAccountKey)
        forgetUnownedEntries()
    }

    /// Audit W6-5-6: the table survived logout and grew forever — a Recents
    /// redial after switching accounts routed into the PREVIOUS account's
    /// room mapping. An account's entries go when it is removed.
    func clear(userID: String) {
        matchedCalls.end(of: userID) // AGENT-PLATFORM (1.0.5): the calls given a number too.
        // AGENT-PLATFORM (1.0.4): the table before 1.0.4 goes with its writer, adopted or not.
        if userDefaults.string(forKey: Self.unownedRoomIDsWriterKey) == userID {
            forgetUnownedEntries()
        }
        var table = roomIDsByAccount
        guard table.removeValue(forKey: userID) != nil else { return }
        userDefaults.set(table, forKey: Self.roomIDsByAccountKey)
    }

    /// The table before 1.0.4 without adopting it: its writer is gone, or unknown.
    func forgetUnownedEntries() {
        userDefaults.removeObject(forKey: Self.unownedRoomIDsByHandleKey)
        userDefaults.removeObject(forKey: Self.unownedRoomIDsWriterKey)
    }

    func clearAll() {
        matchedCalls.endAll() // AGENT-PLATFORM (1.0.5)
        userDefaults.removeObject(forKey: Self.roomIDsByAccountKey)
        forgetUnownedEntries()
    }

    private var roomIDsByAccount: [String: [String: String]] {
        userDefaults.dictionary(forKey: Self.roomIDsByAccountKey) as? [String: [String: String]] ?? [:]
    }
}
