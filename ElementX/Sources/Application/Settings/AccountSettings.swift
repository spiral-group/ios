//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import Macros

final nonisolated class AccountSettings: @unchecked Sendable {
    /// UserDefaults to be used on reads and writes.
    private let store: AccountUserDefaults
    private let userID: String
    
    // MARK: Session Activity
    
    /// When this account was last selected, used to order the accounts most recently selected first.
    @UserPreference
    var lastSelectedDate: Date?
    
    /// The last version of the app that this account's session has been migrated to.
    @UserPreference
    var lastVersionMigrated: String?
    
    @UserPreference(defaultValue: false)
    var hasRunIdentityConfirmationOnboarding: Bool
    
    /// AGENT-PLATFORM (1.0.3): the platform's answer about the invite welcome is settled for this account — nothing
    /// was owed, or it was shown and the platform recorded it. Until then each session start asks again.
    @UserPreference(defaultValue: false)
    var hasSettledInviteWelcome: Bool
    
    /// AGENT-PLATFORM (1.0.3): the welcome was shown on this device but the platform hasn't recorded it yet: the next
    /// session start retries the record instead of showing it again.
    @UserPreference(defaultValue: false)
    var hasShownInviteWelcome: Bool
    
    /// The queries the user searched for and the rooms they opened from the results, most recent first.
    @UserPreference(defaultValue: [SearchBreadcrumb]())
    var searchBreadcrumbs: [SearchBreadcrumb]
    
    /// The Set of room identifiers of invites that the user already saw in the invites list.
    /// This Set is being used to implement badges for unread invites.
    @UserPreference(defaultValue: Set<String>())
    var seenInvites: Set<String>
    
    /// A snapshot of the rooms this account has joined, which tells the notification extension when another account shares a notification's room.
    @UserPreference(defaultValue: Set<String>())
    var nseJoinedRoomIDsSnapshot: Set<String>
    
    /// AGENT-PLATFORM (1.0.5, Q11): the account's display name as last loaded, for the extension's two-account prefix,
    /// «(Olena)», without a profile request that would slow the notification. Cleared with the account.
    @UserPreference(key: "spiralNSEDisplayNameSnapshot")
    var nseDisplayNameSnapshot: String?
    
    /// The rooms this account is sharing its live location in.
    @UserPreference(key: "liveLocationSharingTimeoutDatesByRoomID", defaultValue: [String: LiveLocationSession]())
    var liveLocationSharingSessionsByRoomID: [String: LiveLocationSession]
    
    /// AGENT-PLATFORM (1.0.3): the Element X release whose per-account migrations this account ran, see `UpstreamMigrationBaseline`.
    @UserPreference(key: "spiralUpstreamMigrationsVersion")
    var upstreamMigrationsVersion: String?
    
    /// AGENT-PLATFORM (1.0.3): the sign-in methods the platform last reported, so Security draws its
    /// rows on the first frame instead of moving them when the answer arrives. Cleared with the account.
    @UserPreference(key: "spiralSignInMethods")
    var signInMethods: SignInMethods?
    
    /// AGENT-PLATFORM (1.0.4): the APNs pushkey last sent to the platform's push registry for this account, so turning
    /// notifications off or signing out removes it even in a launch that got no token. Cleared once a removal succeeds.
    @UserPreference(key: "spiralRegisteredPushkey")
    var spiralRegisteredPushkey: String?

    /// AGENT-PLATFORM (1.0.4): whether the feed answered as on (`true`) or off (`false`, `FEED_MODE=off`) last time, so
    /// Notifications decides on the first frame whether its feed section is there. Cleared with the account.
    @UserPreference(key: "spiralFeedIsOn")
    var feedIsOn: Bool?

    /// AGENT-PLATFORM (1.0.5): the version of the AI consent's text the person said «Not now» to over a chat's call
    /// translation, which records nothing on the server: it isn't asked there again until the text changes. Cleared with
    /// the account.
    @UserPreference(key: "spiralCallTranslationNotNowVersion")
    var callTranslationNotNowVersion: String?
    
    /// AGENT-PLATFORM (1.0.5): the Matrix IDs of the person's own agents, as the platform's list last had them; `nil` until it was
    /// read. A call has to know whom it is with before the list is read again (`OwnAgentIDs`). Cleared with the account.
    @UserPreference(key: "spiralOwnAgentIDs")
    var ownAgentIDs: [String]?
    
    /// AGENT-PLATFORM (1.0.5): the removals of the person's own assistants from calls that the server never answered, as Rust
    /// keeps them (`OwedAssistantRemovals`): session IDs and times. Cleared with the account.
    @UserPreference(key: "spiralOwedAssistantRemovals")
    var owedAssistantRemovals: String?
    
    // AGENT-PLATFORM (1.0.5): what this account's calls remember about languages (`NativeCallMyLanguageStore`), cleared with the
    // account. One's own language stays the device's.
    
    /// The language of the person beside this one, for the pocket interpreter.
    @UserPreference(key: "spiralCallNeighbourLanguage")
    var callNeighbourLanguage: String?
    
    /// The language each chat's calls are heard in, by the room's ID.
    @UserPreference(key: "spiralCallListenLanguages", defaultValue: [String: String]())
    var callListenLanguages: [String: String]
    
    /// The person's own assistant picked for each chat's calls, by the room's ID.
    @UserPreference(key: "spiralCallAssistants", defaultValue: [String: String]())
    var callAssistants: [String: String]
    
    // MARK: Visible Preferences
    
    @UserPreference(defaultValue: true)
    var showAllRoomListActivity: Bool
    
    /// Whether this account's notifications are on. When off, its pusher is deleted from the homeserver.
    @UserPreference(defaultValue: true)
    var enableNotifications: Bool
    
    /// The sound played when delivering noisy notifications. If nil, use ``defaultNotificationTone``.
    @UserPreference
    var selectedNotificationTone: NotificationTone?
    
    @UserPreference(defaultValue: true)
    var sharePresence: Bool
    
    /// AGENT-PLATFORM (1.0.3, 1.0.4): whether the account was reset (signed out) since this instance was made, so a read
    /// that answers afterwards (Security's sign-in methods, the feed's answer) doesn't write the account's values back.
    /// Sign-out resets another instance (`UserSessionStore.logout(userID:)`), so the mark is in the shared store.
    var isReset: Bool {
        store.object(forKey: Self.resetMarkKey) as? String != resetMarkAtInit
    }
    
    /// AGENT-PLATFORM (1.0.4): a fresh mark written by each `reset()`; the one this instance saw when it was made.
    /// A signed-out account's mark is removed at the next launch (`removeResetMarks(in:keeping:)`).
    private static let resetMarkKey = "spiralResetMark"
    private let resetMarkAtInit: String?
    
    // MARK: Configuration
    
    /// The tone played when the user hasn't selected one, which the homeserver can configure remotely.
    let defaultNotificationTone: RemotePreference<NotificationTone> = .init(.default)
    
    /// The MapTiler configuration used to build map URLs, which the homeserver can configure remotely.
    let mapTilerConfiguration: RemotePreference<MapTilerConfiguration>
    
    /// Where this account's bug reports are sent, which the homeserver can configure remotely.
    let bugReportRageshakeConfiguration: RemotePreference<RageshakeConfiguration>
    
    init(userID: String,
         store: UserDefaultsProtocol,
         bundledMapTilerConfiguration: MapTilerConfiguration,
         bundledBugReportRageshakeConfiguration: RageshakeConfiguration) {
        self.store = .init(userID: userID, store: store)
        self.userID = userID
        resetMarkAtInit = self.store.object(forKey: Self.resetMarkKey) as? String // AGENT-PLATFORM (1.0.4)
        mapTilerConfiguration = .init(bundledMapTilerConfiguration)
        bugReportRageshakeConfiguration = .init(bundledBugReportRageshakeConfiguration)
    }
    
    func migrateAppSettingsValue(_ keyPath: KeyPath<AccountSettings, UserPreferenceKey>) {
        let storeKey = self[keyPath: keyPath].rawValue
        store.migrateAppSettingsValue(forKey: storeKey)
    }
    
    // AGENT-PLATFORM (Spiral 1.0.1 → 1.0.2): 1.0.1 stored the room list's activity as the
    // app-wide enum `roomListActivityVisibility` (current, show, hide); upstream 26.10 made
    // it this account's `showAllRoomListActivity`. 1.0.1 read `hide` and `show` alike (the
    // restricted dot, `needsAttention`), as upstream's own replacement does; only `current` meant all.
    func migrateRoomListActivityVisibility() {
        store.migrateAppSettingsValue(forKey: "roomListActivityVisibility",
                                      toKey: showAllRoomListActivityKey.rawValue) { (visibility: LegacyRoomListActivityVisibility) in
            visibility == .current
        }
    }
    
    /// Spiral 1.0.1's stored shape, JSON-encoded like every non-plist preference.
    private enum LegacyRoomListActivityVisibility: String, Codable {
        case current, show, hide
    }
    
    /// AGENT-PLATFORM (1.0.4): removes the reset mark of every account not in `signedInUserIDs`, the one key `reset()`
    /// leaves, which names the signed-out account. Only at launch, before any session or instance is made: a signed-in
    /// account's mark stays, or its live instances would read as reset.
    static func removeResetMarks(in store: UserDefaultsProtocol, keeping signedInUserIDs: Set<String>) {
        let prefix = "account[", suffix = "]." + resetMarkKey
        for key in store.dictionaryRepresentation().keys where key.hasPrefix(prefix) && key.hasSuffix(suffix) {
            let userID = String(key.dropFirst(prefix.count).dropLast(suffix.count))
            if !signedInUserIDs.contains(userID) {
                store.removeObject(forKey: key)
            }
        }
    }
    
    func reset() {
        MXLog.warning("Resetting AccountSettings for \(userID).")
        store.reset()
        store.set(UUID().uuidString, forKey: Self.resetMarkKey) // AGENT-PLATFORM (1.0.4): every instance sees `isReset`.
    }
}
