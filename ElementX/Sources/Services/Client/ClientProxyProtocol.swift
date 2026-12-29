//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK

enum ClientProxyAction {
    case receivedSyncUpdate
    case receivedAuthError
    case receivedDecryptionError(UnableToDecryptInfo)
    
    var isSyncUpdate: Bool {
        if case .receivedSyncUpdate = self {
            return true
        } else {
            return false
        }
    }
}

enum ClientProxyLoadingState {
    case loading
    case notLoading
}

enum ClientProxyPresence: Equatable, Sendable {
    case online
    case unavailable
    case offline
}

enum ClientProxyError: Error {
    case sdkError(Error)
    case forbiddenAccess
    
    case invalidMedia
    case invalidServerName
    case invalidHomeserverURL
    case failedUploadingMedia(ErrorKind)
    case roomPreviewIsPrivate
    case failedRetrievingUserIdentity
    case failedResolvingRoomAlias
    case roomNotInLocalStore
    case invalidInvite
    case urlPreviewUnavailable
}

enum SlidingSyncConstants {
    static let maximumVisibleRangeSize = 30
}

enum CreateRoomAccessType: Equatable {
    case `public`
    case spaceMembers(spaceID: String)
    case askToJoinWithSpaceMembers(spaceID: String)
    case askToJoin
    case `private`
    
    var isVisibilityPrivate: Bool {
        switch self {
        case .private, .spaceMembers, .askToJoinWithSpaceMembers:
            true
        case .public, .askToJoin:
            false
        }
    }
}

/// This struct represents the configuration that we are using to register the application through Pusher to Sygnal
/// using the Matrix Rust SDK, more info here:
/// https://github.com/matrix-org/sygnal
struct PusherConfiguration: Equatable {
    let identifiers: PusherIdentifiers
    let kind: PusherKind
    let appDisplayName: String
    let deviceDisplayName: String
    let profileTag: String?
    let lang: String
    /// Whether to keep the pushers of the other accounts using the same pushkey on this device.
    let append: Bool
}

enum SessionVerificationState {
    case unknown
    case verified
    case unverified
}

/// The `Decodable` conformance is just for the purpose of migration
enum TimelineMediaVisibility: Decodable {
    case always
    case privateOnly
    case never
}

/// Represents a server-echoed update about the current user's own beacon info state in a room.
struct LiveLocationOwnInfoUpdate: Equatable {
    /// The room where the beacon info event was sent.
    let roomID: String
    /// The event ID of the beacon info state event.
    let eventID: String
    /// Whether the beacon is currently active (live) or has been stopped.
    let isLive: Bool
}

// sourcery: AutoMockable
protocol ClientProxyProtocol: AnyObject {
    /// AGENT-PLATFORM (decision 157): delivers on the main actor.
    var actionsPublisher: AnyPublisher<ClientProxyAction, Never> { get }
    
    var loadingStatePublisher: CurrentValuePublisher<ClientProxyLoadingState, Never> { get }
    
    var verificationStatePublisher: CurrentValuePublisher<SessionVerificationState, Never> { get }
    
    var homeserverReachabilityPublisher: CurrentValuePublisher<HomeserverReachability, Never> { get }
    
    var userID: String { get }
    
    var deviceID: String? { get }
    
    var homeserver: String { get }
    
    var canDeactivateAccount: Bool { get }
    
    var userIDServerName: String? { get }
    
    var userProfilePublisher: CurrentValuePublisher<UserProfile, Never> { get }
    
    /// AGENT-PLATFORM (1.0.5, Q11): the published profile was read, not the placeholder before the read, so a missing
    /// display name is the account's own and not one still unknown. Set before the read profile is published.
    var hasLoadedUserProfile: Bool { get }
    
    /// We delay fetching this until after the first sync. Nil until then
    var ignoredUsersPublisher: CurrentValuePublisher<[String]?, Never> { get }
    
    var timelineMediaVisibilityPublisher: CurrentValuePublisher<TimelineMediaVisibility, Never> { get }
    
    var hideInviteAvatarsPublisher: CurrentValuePublisher<Bool, Never> { get }
    
    var pusherNotificationClientIdentifier: String? { get }
    
    /// The total number of unread notifications across all joined, non-muted rooms, as computed by the SDK.
    var totalUnreadNotifications: UInt64 { get }
    
    var mediaLoader: MediaLoaderProtocol { get }
    
    var contentScanner: ContentScannerProxyProtocol? { get }
    
    var roomSummaryProvider: RoomSummaryProviderProtocol { get }
    
    /// Used for listing rooms that shouldn't be affected by the main `roomSummaryProvider` filtering
    /// But can still be filtered by queries, since this may be shared across multiple views, remember to reset
    /// The filtering state when you are done with it. Only lists joined rooms.
    var alternateRoomSummaryProvider: RoomSummaryProviderProtocol { get }
    
    /// Lists the rooms matching the global search query. Only lists joined rooms.
    var globalSearchSummaryProvider: RoomSummaryProviderProtocol { get }
    
    /// Used for listing rooms, can't be filtered nor its state observed
    var staticRoomSummaryProvider: StaticRoomSummaryProviderProtocol { get }
    
    var roomsToAwait: Set<String> { get set }
    
    var notificationSettings: NotificationSettingsProxyProtocol { get }
    
    var secureBackupController: SecureBackupControllerProtocol { get }
    
    var sessionVerificationController: SessionVerificationControllerProxyProtocol? { get }
    
    var spaceService: SpaceServiceProxyProtocol { get }
    
    var searchService: SearchServiceProxyProtocol { get }
    
    var capabilities: HomeserverCapabilitiesProxyProtocol { get }
    
    var isReportRoomSupported: Bool { get async }
    var isLiveKitRTCSupported: Bool { get async }
    
    // AGENT-PLATFORM (Brief 0067): no `makeNativeCallTransport` — upstream's ElementCall package is not linked.
    
    var isLoginWithQRCodeSupported: Bool { get async }
    
    var maxMediaUploadSize: Result<UInt, ClientProxyError> { get async }
    
    func hasDevicesToVerifyAgainst() async -> Result<Bool, ClientProxyError>
    
    /// Whether the user has joined any encrypted rooms (spaces excluded). Fails when the homeserver doesn't answer in time.
    func hasEncryptedRooms() async -> Result<Bool, ClientProxyError>
    
    func resumeServices() async
    
    func pauseServices() async
    
    func startSearchBackfill(strategy: SearchBackfillStrategy)
    
    func stopSearchBackfill()
    
    var isSearchBackfillRunning: Bool { get }
    
    func expireSyncSessions() async
    
    func accountURL(action: AccountManagementAction) async -> URL?
    
    func directRoomForUserID(_ userID: String) -> Result<String?, ClientProxyError>
    
    /// AGENT-PLATFORM (Brief 0073): for «Message» only — a joined DM, else a
    /// pending DM invite from `userID`, so both people tapping «Message» get
    /// one room. Calls and member state keep using ``directRoomForUserID(_:)``.
    func directRoomOrPendingInviteForUserID(_ userID: String) -> Result<String?, ClientProxyError>
    
    func createRoom(_ parameters: CreateRoomParameters) async -> Result<String, ClientProxyError>
    
    func joinRoom(_ roomID: String, via: [String]) async -> Result<Void, ClientProxyError>
    
    func joinRoomAlias(_ roomAlias: String) async -> Result<Void, ClientProxyError>
    
    func knockRoom(_ roomID: String, via: [String], message: String?) async -> Result<Void, ClientProxyError>
    
    func knockRoomAlias(_ roomAlias: String, message: String?) async -> Result<Void, ClientProxyError>
    
    func canJoinRoom(with rules: [AllowRule]) -> Bool
    
    func uploadMedia(_ media: MediaInfo) async -> Result<String, ClientProxyError>
    
    // AGENT-PLATFORM (Brief 0066 step 6): encrypt-and-upload for an
    // Interactive Post's artifact. Returns the `mxc` and the `EncryptedFile`
    // JSON the post's `file` carries.
    func uploadEncryptedMedia(_ data: Data) async -> Result<EncryptedUpload, ClientProxyError>
    
    func roomForIdentifier(_ identifier: String) async -> RoomProxyType?
    
    /// Whether the user has joined the given room, read from the store without waiting for the room list to load.
    func hasJoinedRoom(_ roomID: String) -> Bool
    
    func roomPreviewForIdentifier(_ identifier: String, via: [String]) async -> Result<RoomPreviewProxyProtocol, ClientProxyError>
    
    func roomSummaryForIdentifier(_ identifier: String) -> RoomSummary?
    
    /// Provides the image packs (custom emoticons and stickers) that can be used in the given room.
    func imagePackProvider(roomID: String) -> ImagePackProviderProtocol?
    
    func roomSummaryForAlias(_ alias: String) -> RoomSummary?
    
    /// Will only work for rooms that are in our room list/local store
    func reportRoomForIdentifier(_ identifier: String, reason: String) async -> Result<Void, ClientProxyError>
    
    /// Loads the user's own profile when the server doesn't support MSC4262 and both returns the profile
    /// as well as publishing it via ``userProfilePublisher``.
    ///
    /// When the server does support the MSC, then the client automatically publishes profile and keeps it up to date.
    @discardableResult func loadUserProfileIfNeeded() async -> Result<Void, ClientProxyError>
    func setUserDisplayName(_ name: String) async -> Result<Void, ClientProxyError>
    func setUserAvatar(media: MediaInfo) async -> Result<Void, ClientProxyError>
    func removeUserAvatar() async -> Result<Void, ClientProxyError>
    func isUserStatusSupported() async -> Result<Bool, ClientProxyError>
    func setUserStatus(_ status: UserStatus.Raw) async -> Result<Void, ClientProxyError>
    /// Removes both the `m.status` and `m.call` fields from the user's profile.
    func clearUserStatus() async -> Result<Void, ClientProxyError>
    
    // AGENT-PLATFORM: feed (Brief 0082, decision 284): the own bio, the MSC4133 profile field
    // `FeedBio.fieldName`. `false` when the server doesn't allow the field or the check fails.
    func canSetUserBio() async -> Bool
    /// `nil` only when no bio is set; a failed read is a failure, never `nil`.
    func userBio() async -> Result<String?, ClientProxyError>
    func setUserBio(_ bio: String) async -> Result<Void, ClientProxyError>
    func removeUserBio() async -> Result<Void, ClientProxyError>
    
    func linkNewDeviceService() -> LinkNewDeviceServiceProtocol
    
    func deactivateAccount(password: String, eraseData: Bool) async -> Result<Void, ClientProxyError>
    
    /// AGENT-PLATFORM (1.0.5): whether the server answers this session, asked before a sign-out takes anything apart. A
    /// refusal is an answer, a refused token too; `false` only when nothing came back.
    func canReachServer() async -> Bool
    
    func logout() async
    
    func setPusher(with configuration: PusherConfiguration) async throws
    
    func deletePusher(with identifiers: PusherIdentifiers) async throws
    
    func searchUsers(searchTerm: String, limit: UInt) async -> Result<SearchUsersResults, ClientProxyError>
    
    func profile(for userID: String) async -> Result<UserProfile, ClientProxyError>
    
    func roomDirectorySearchProxy() -> RoomDirectorySearchProxyProtocol
    
    func resolveRoomAlias(_ alias: String) async -> Result<ResolvedRoomAlias, ClientProxyError>
    
    func isAliasAvailable(_ alias: String) async -> Result<Bool, ClientProxyError>
    
    func urlPreview(for url: URL) async -> Result<URLPreview, ClientProxyError>
    
    @discardableResult func clearCaches() async -> Result<Void, ClientProxyError>
    
    @discardableResult func markAllRoomsAsRead() async -> Result<Void, ClientProxyError>
    
    func storeSizes() async -> Result<StoreSizes, ClientProxyError>
    
    func fetchMediaPreviewConfiguration() async -> Result<MediaPreviewConfig?, ClientProxyError>
    
    // AGENT-PLATFORM (Brief 0082; 1.0.4 R1): the platform refused the access token.
    /// A token that differs from `rejected`, through the SDK's own refresh (`spiral_newer_access_token`), one at a
    /// time with every other caller of this session, the platform sync's stream included. `nil`: no newer token.
    func spiralNewerAccessToken(rejected: String) async -> String?
    
    // AGENT-PLATFORM (1.0.4 R1): the session's platform sync (`spiral-platform`). One per session; the proxy keeps
    // a weak reference so `logout()` and `deactivateAccount` stop it before their request. `nil`: not a URL.
    func makeSpiralPlatformSync(baseURL: URL, language: String?, effects: SpiralPlatformEffects) -> SpiralPlatformSyncProtocol?
    
    // AGENT-PLATFORM (1.0.5, Brief 0088): whether somebody found by phone number still has a profile. Not `profile(for:)`,
    // which keeps no code of a refusal.
    func spiralContactProfile(for userID: String) async -> SpiralContactProfileAnswer
    
    // AGENT-PLATFORM (1.0.5, the Calls tab): Rust's history of the account's calls. For `CallHistoryService` alone, which holds
    // it for the session: Rust ends it with its last holder. `nil` once the account is being signed out.
    func spiralCallHistory() -> SpiralCallHistoryProtocol?
    
    // AGENT-PLATFORM (1.0.4 R1): `logout()` has begun; nothing starts the session's platform sync again.
    var isSigningOut: Bool { get }
    
    // MARK: - Ignored users
    
    func ignoreUser(_ userID: String) async -> Result<Void, ClientProxyError>
    
    func unignoreUser(_ userID: String) async -> Result<Void, ClientProxyError>
    
    // MARK: - Recently visited rooms
    
    func trackRecentlyVisitedRoom(_ roomID: String) async -> Result<Void, ClientProxyError>
    
    /// The identifiers of the rooms the user visited most recently, newest first.
    func recentlyVisitedRoomIDs() async -> Result<[String], ClientProxyError>
    func recentlyVisitedRooms(filter: @Sendable (JoinedRoomProxyProtocol) async -> Bool) async -> [JoinedRoomProxyProtocol]
    func recentConversationCounterparts() async -> [UserProfile]
    
    // MARK: - Crypto
    
    func ed25519Base64() async -> String?
    func curve25519Base64() async -> String?
    
    func pinUserIdentity(_ userID: String) async -> Result<Void, ClientProxyError>
    func withdrawUserIdentityVerification(_ userID: String) async -> Result<Void, ClientProxyError>
    func resetIdentity() async -> Result<IdentityResetHandle?, ClientProxyError>
    
    func userIdentity(for userID: String, fallBackToServer: Bool) async -> Result<UserIdentityProxyProtocol?, ClientProxyError>
    
    // MARK: - Live Location
    
    /// Publishes updates about the current user's own live location beacon info state changes (start/stop) as echoed by the server.
    var liveLocationOwnInfoUpdatesPublisher: AnyPublisher<LiveLocationOwnInfoUpdate, Never> { get }
    
    // MARK: - Moderation & Safety
    
    func setTimelineMediaVisibility(_ value: TimelineMediaVisibility) async -> Result<Void, ClientProxyError>
    func setHideInviteAvatars(_ value: Bool) async -> Result<Void, ClientProxyError>
    
    // MARK: - Retention
    
    func fetchRetentionConfiguration() async -> Result<Void, ClientProxyError>
    
    // MARK: - Presence
    
    /// Configures the client-owned presence used by future sync requests and shared with clones and notification children.
    /// When `sendImmediately` is `true` this also asks the SDK to send a direct presence update.
    func configurePresence(_ presence: ClientProxyPresence, sendImmediately: Bool) async -> Result<Void, ClientProxyError>
    
    // AGENT-PLATFORM (Brief 0072, ADR-0083): another user's presence, read once
    // (`GET /presence/{userId}/status`). `.forbiddenAccess` when the server
    // refuses: no shared room, or no such user.
    func userPresence(for userID: String) async -> Result<UserPresence, ClientProxyError>
    
    // AGENT-PLATFORM (Brief 0072, ADR-0084): global account data as raw JSON,
    // for the few types the platform defines (`com.spiral.presence`). The read
    // is the synced copy — the whole event — or nil when never synced.
    func accountData(eventType: String) async -> Result<String?, ClientProxyError>
    func setAccountData(eventType: String, content: String) async -> Result<Void, ClientProxyError>

    // AGENT-PLATFORM (1.0.4): a post's artifact, downloaded with Rust's bound (`spiral_post_artifact_max_bytes`,
    // the ciphertext counted before decryption) and never through the SDK media cache.
    func spiralPostArtifact(source: MediaSource) async -> Result<Data, SpiralArtifactFetchError>
}

// AGENT-PLATFORM (operator 2026-12-12): «Connecting…» where a screen names itself (a room's header, the chats' title),
// as in Telegram, in place of Element's toasts over the bar. True while sync isn't live: the SDK's sync indicator (shown
// after 1 s of not running: launch, recovery, an error) or the sync service offline for 1 s, so a short blip doesn't
// flash. Already offline when a screen opens, it says so at once. It goes as soon as sync is live again.
extension ClientProxyProtocol {
    var isConnectingPublisher: AnyPublisher<Bool, Never> {
        let isUnreachable = homeserverReachabilityPublisher
            .map { $0 == .unreachable }
            .removeDuplicates()
        let isOffline = isUnreachable
            .prefix(1)
            .merge(with: isUnreachable
                .dropFirst()
                .map { isOffline in
                    isOffline
                        ? Just(true).delay(for: .seconds(1), scheduler: DispatchQueue.main).eraseToAnyPublisher()
                        : Just(false).eraseToAnyPublisher()
                }
                .switchToLatest())
        return loadingStatePublisher
            .map { $0 == .loading }
            .combineLatest(isOffline)
            .map { $0 || $1 }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}

/// The OpenGraph preview of a URL, generated by the homeserver.
nonisolated struct URLPreview: Decodable {
    let siteName: String?
    let title: String?
    let description: String?
    /// An `mxc://` URL for the preview image.
    let imageURL: URL?
    
    enum CodingKeys: String, CodingKey {
        case siteName = "og:site_name"
        case title = "og:title"
        case description = "og:description"
        case imageURL = "og:image"
    }
}

nonisolated extension URLPreview {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        siteName = try container.decodeIfPresent(String.self, forKey: .siteName)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        // An invalid image shouldn't discard the rest of the preview.
        imageURL = try? container.decodeIfPresent(URL.self, forKey: .imageURL)
    }
}
