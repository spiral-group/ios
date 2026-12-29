//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@preconcurrency import Combine
import CryptoKit
import Foundation
import MatrixRustSDK
import OrderedCollections

// swiftlint:disable:next type_body_length
class ClientProxy: ClientProxyProtocol {
    private let client: ClientProtocol
    // AGENT-PLATFORM (1.0.4 R1): the session's platform sync, stopped before a logout or a deactivation request.
    private weak var spiralPlatformSync: SpiralPlatformSyncProtocol?
    /// AGENT-PLATFORM (1.0.4 R1): `logout()` has begun.
    private(set) var isSigningOut = false
    private let networkMonitor: NetworkMonitorProtocol
    private let isOnHold: () -> Bool // AGENT-PLATFORM (1.0.5): see `resumeServices()`.
    private let userSettings: UserSettings
    private let analyticsService: AnalyticsServiceProtocol
    
    let mediaLoader: MediaLoaderProtocol
    let contentScanner: ContentScannerProxyProtocol?
    
    private var roomListService: RoomListService
    // periphery: ignore - only for retain
    private var roomListStateUpdateTaskHandle: TaskHandle?
    // periphery: ignore - only for retain
    private var roomListStateLoadingStateUpdateTaskHandle: TaskHandle?
    
    private var syncService: SyncService
    // periphery: ignore - only for retain
    private var syncServiceStateUpdateTaskHandle: TaskHandle?
    
    private var userProfileListenerTaskHandle: TaskHandle?
    
    // periphery:ignore - required for instance retention in the rust codebase
    private var ignoredUsersListenerTaskHandle: TaskHandle?
    
    // periphery:ignore - required for instance retention in the rust codebase
    private var verificationStateListenerTaskHandle: TaskHandle?
    // AGENT-PLATFORM (1.0.4): handles the listener's updates one at a time, in order. Readable for tests.
    private(set) var verificationStateUpdatesTask: Task<Void, Never>?
    
    // periphery:ignore - required for instance retention in the rust codebase
    private var sendQueueStatusListenerTaskHandle: TaskHandle?
    
    // periphery:ignore - required for instance retention in the rust codebase
    private var sendQueueUpdatesListenerTaskHandle: TaskHandle?
    
    // periphery:ignore - required for instance retention in the rust codebase
    private var mediaPreviewConfigListenerTaskHandle: TaskHandle?
    
    // periphery:ignore - required for instance retention in the rust codebase
    private var liveLocationOwnInfoUpdatesListenerTaskHandle: TaskHandle?
    
    private var delegateHandle: TaskHandle?
    
    private var searchBackfillTaskHandle: TaskHandle?
    
    // These following summary providers both operate on the same allRooms() list but
    // can apply their own filtering and pagination
    private(set) var roomSummaryProvider: RoomSummaryProviderProtocol
    private(set) var alternateRoomSummaryProvider: RoomSummaryProviderProtocol
    private(set) var globalSearchSummaryProvider: RoomSummaryProviderProtocol
    
    private(set) var staticRoomSummaryProvider: StaticRoomSummaryProviderProtocol
    
    let notificationSettings: NotificationSettingsProxyProtocol
    
    let secureBackupController: SecureBackupControllerProtocol
    
    private(set) var sessionVerificationController: SessionVerificationControllerProxyProtocol?
    
    private let spaceServiceProxy: SpaceServiceProxy
    var spaceService: SpaceServiceProxyProtocol {
        spaceServiceProxy
    }
    
    let searchService: SearchServiceProxyProtocol
    
    let capabilities: HomeserverCapabilitiesProxyProtocol
    
    let eventStringBuilder: RoomEventStringBuilder
    
    private var loadCachedAvatarURLTask: Task<Void, Never>?
    private let userProfileSubject: CurrentValueSubject<UserProfile, Never>
    var userProfilePublisher: CurrentValuePublisher<UserProfile, Never> {
        userProfileSubject.asCurrentValuePublisher()
    }
    
    private(set) var hasLoadedUserProfile = false // AGENT-PLATFORM (1.0.5, Q11)
    /// AGENT-PLATFORM (1.0.5, Q11): the own-profile subscription delivered its first value, the store's.
    private var hasReceivedStoredProfile = false
    
    // AGENT-PLATFORM: the SDK's first value is not the account's list after a relaunch.
    private let ignoredUsers = IgnoredUsersList()
    var ignoredUsersPublisher: CurrentValuePublisher<[String]?, Never> {
        ignoredUsers.publisher
    }
    
    private var cancellables = Set<AnyCancellable>()
    
    /// Will be `true` whilst the app cleans up and forces a logout. Prevents the sync service from restarting
    /// before the client is released which ends up running in a loop. This is a workaround until the sync service
    /// can tell us *what* error occurred so we can handle restarts more gracefully.
    private var hasEncounteredAuthError = false
    
    deinit {
        // Stop the sync and cancel the delegate (in that order) before the client is released. No need to pause
        // the client as it's being deallocated, so the SDK tears it down anyway. Capture the sync service strongly
        // as `self` is being deallocated.
        verificationStateUpdatesTask?.cancel() // AGENT-PLATFORM (1.0.4)
        
        Task { [syncService, delegateHandle] in
            await syncService.stop()
            
            // The delegate handle needs to be cancelled always after the sync stops
            delegateHandle?.cancel()
        }
    }
    
    private let actionsSubject = PassthroughSubject<ClientProxyAction, Never>()
    var actionsPublisher: AnyPublisher<ClientProxyAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    private let loadingStateSubject = CurrentValueSubject<ClientProxyLoadingState, Never>(.notLoading)
    var loadingStatePublisher: CurrentValuePublisher<ClientProxyLoadingState, Never> {
        loadingStateSubject.asCurrentValuePublisher()
    }
    
    private let verificationStateSubject = CurrentValueSubject<SessionVerificationState, Never>(.unknown)
    var verificationStatePublisher: CurrentValuePublisher<SessionVerificationState, Never> {
        verificationStateSubject.asCurrentValuePublisher()
    }
    
    private let homeserverReachabilitySubject = CurrentValueSubject<HomeserverReachability, Never>(.reachable)
    var homeserverReachabilityPublisher: CurrentValuePublisher<HomeserverReachability, Never> {
        homeserverReachabilitySubject.asCurrentValuePublisher()
    }
    
    private let timelineMediaVisibilitySubject = CurrentValueSubject<TimelineMediaVisibility, Never>(.always)
    var timelineMediaVisibilityPublisher: CurrentValuePublisher<TimelineMediaVisibility, Never> {
        timelineMediaVisibilitySubject.asCurrentValuePublisher()
    }
    
    private let hideInviteAvatarsSubject = CurrentValueSubject<Bool, Never>(false)
    var hideInviteAvatarsPublisher: CurrentValuePublisher<Bool, Never> {
        hideInviteAvatarsSubject.asCurrentValuePublisher()
    }
    
    var roomsToAwait: Set<String> = []
    
    private let liveLocationOwnInfoUpdatesSubject = PassthroughSubject<LiveLocationOwnInfoUpdate, Never>()
    var liveLocationOwnInfoUpdatesPublisher: AnyPublisher<LiveLocationOwnInfoUpdate, Never> {
        liveLocationOwnInfoUpdatesSubject.eraseToAnyPublisher()
    }
    
    private let sendQueueStatusSubject = CurrentValueSubject<Bool, Never>(false)
    
    init(client: ClientProtocol,
         networkMonitor: NetworkMonitorProtocol,
         userSettings: UserSettings,
         analyticsService: AnalyticsServiceProtocol,
         isOnHold: @escaping () -> Bool = { false }) async throws { // AGENT-PLATFORM (1.0.5)
        self.client = client
        self.isOnHold = isOnHold // AGENT-PLATFORM (1.0.5)
        self.networkMonitor = networkMonitor
        self.userSettings = userSettings
        self.analyticsService = analyticsService
        
        userProfileSubject = .init(UserProfile(userID: (try? client.userId()) ?? ""))
        
        mediaLoader = MediaLoader(client: client)
        
        // Route media downloads through a content scanner when one has been configured for the server,
        // and expose a proxy for the active scanning of content in the timeline.
        if let client = client as? Client, let scanner = await client.contentScanner() {
            contentScanner = ContentScannerProxy(contentScanner: scanner, client: client)
        } else {
            contentScanner = nil
        }
        
        notificationSettings = await NotificationSettingsProxy(notificationSettings: client.getNotificationSettings())
        
        secureBackupController = SecureBackupController(encryption: client.encryption())
        
        spaceServiceProxy = await SpaceServiceProxy(spaceService: client.spaceService())
        
        let searchUserID = try client.userId()
        searchService = SearchServiceProxy(searchService: client.searchService(),
                                           timelineItemFactory: RoomTimelineItemFactory(userID: searchUserID,
                                                                                        attributedStringBuilder: AttributedStringBuilder(cacheKey: "search",
                                                                                                                                         mentionBuilder: PlainMentionBuilder(),
                                                                                                                                         permalinkBuilder: PermalinkBuilder(userSettings: userSettings),
                                                                                                                                         rendersEmoticonsAsImages: false),
                                                                                        stateEventStringBuilder: RoomStateEventStringBuilder(userID: searchUserID)))
        
        capabilities = HomeserverCapabilitiesProxy(underlyingCapabilities: client.homeserverCapabilities())
        
        let configuredAppService = try await ClientProxyServices(client: client,
                                                                 notificationSettings: notificationSettings,
                                                                 userSettings: userSettings)
        
        syncService = configuredAppService.syncService
        roomListService = configuredAppService.roomListService
        roomSummaryProvider = configuredAppService.roomSummaryProvider
        alternateRoomSummaryProvider = configuredAppService.alternateRoomSummaryProvider
        globalSearchSummaryProvider = configuredAppService.globalSearchSummaryProvider
        staticRoomSummaryProvider = configuredAppService.staticRoomSummaryProvider
        eventStringBuilder = configuredAppService.eventStringBuilder
        
        syncServiceStateUpdateTaskHandle = createSyncServiceStateObserver(syncService)
        roomListStateUpdateTaskHandle = createRoomListServiceObserver(roomListService)
        roomListStateLoadingStateUpdateTaskHandle = createRoomListLoadingStateUpdateObserver(roomListService)
        
        delegateHandle = try client.setDelegate(delegate: ClientDelegateWrapper { [weak self] in
            // Called by the SDK from arbitrary threads, hop to the main actor where the proxy lives.
            Task { @MainActor in
                self?.hasEncounteredAuthError = true
                self?.actionsSubject.send(.receivedAuthError)
            }
        } backgroundTaskErrorCallback: { error in
            switch error {
            case .panic(let message, let backtrace):
                MXLog.error("Received background task panic: \(message ?? "Missing message")\nBacktrace:\n\(backtrace ?? "Missing backtrace")")
                fatalError(message ?? "")
            case .error(let error):
                MXLog.error("Received background task error: \(error)")
            case .earlyTermination:
                MXLog.error("Received background task early termination")
            }
        })
        
        try await client.setUtdDelegate(utdDelegate: Self.makeDecryptionErrorDelegate(actionsSubject: actionsSubject))
        
        let canSubscribeToUserProfile = if await (try? client.isProfilesSlidingSyncExtensionSupported()) == true {
            true
        } else {
            false
        }
        
        if !canSubscribeToUserProfile {
            loadUserAvatarURLFromCache()
        }
        
        await setupSubscriptions(canSubscribeToUserProfile: canSubscribeToUserProfile)
        
        Task {
            do {
                try await client.setMediaRetentionPolicy(policy: .init(maxCacheSize: nil,
                                                                       maxFileSize: nil,
                                                                       // 30 days in seconds
                                                                       lastAccessExpiry: 30 * 24 * 60 * 60,
                                                                       // 1 day in seconds
                                                                       cleanupFrequency: 24 * 60 * 60))
            } catch {
                MXLog.error("Failed setting media retention policy with error: \(error)")
            }
        }
        
        Task {
            mediaPreviewConfigListenerTaskHandle = await createMediaPreviewConfigObserver()
        }
        
        // AGENT-PLATFORM (DECISIONS 2026-11-30, «User status on in 1.0.4, without the automatic
        // «in a call»»): `enableAutomaticCallStatus` is never called — MSC4426 publishes
        // "in a call" to others. User Status itself is on; see `isUserStatusSupported`.

        liveLocationOwnInfoUpdatesListenerTaskHandle = createLiveLocationOwnInfoUpdatesObserver()
    }
    
    var userID: String {
        do {
            return try client.userId()
        } catch {
            MXLog.error("Failed retrieving room info with error: \(error)")
            return "Unknown user identifier"
        }
    }
    
    var deviceID: String? {
        do {
            return try client.deviceId()
        } catch {
            MXLog.error("Failed retrieving deviceID with error: \(error)")
            return nil
        }
    }
    
    var homeserver: String {
        client.homeserver()
    }
    
    var canDeactivateAccount: Bool {
        client.canDeactivateAccount()
    }
    
    var totalUnreadNotifications: UInt64 {
        client.totalUnreadNotifications()
    }
    
    var userIDServerName: String? {
        do {
            return try client.userIdServerName()
        } catch {
            MXLog.error("Failed retrieving userID server name with error: \(error)")
            return nil
        }
    }
    
    var isReportRoomSupported: Bool {
        get async {
            do {
                return try await client.isReportRoomApiSupported()
            } catch {
                MXLog.error("Failed checking report room support with error: \(error)")
                return false
            }
        }
    }
    
    var isLiveKitRTCSupported: Bool {
        get async {
            do {
                return try await client.isLivekitRtcSupported()
            } catch {
                MXLog.error("Failed checking LiveKit RTC support with error: \(error)")
                return false
            }
        }
    }
    
    var isLoginWithQRCodeSupported: Bool {
        get async {
            do {
                return try await client.isLoginWithQrCodeSupported()
            } catch {
                MXLog.error("Failed checking QR code support with error: \(error)")
                return false
            }
        }
    }
    
    var maxMediaUploadSize: Result<UInt, ClientProxyError> {
        get async {
            do {
                return try await .success(UInt(client.getMaxMediaUploadSize()))
            } catch {
                MXLog.error("Failed checking the max media upload size with error: \(error)")
                return .failure(.sdkError(error))
            }
        }
    }
    
    private(set) lazy var pusherNotificationClientIdentifier: String? = {
        // NOTE: The result is stored as part of the restoration token. Any changes
        // here would require a migration to correctly match incoming notifications.
        guard let data = userID.data(using: .utf8) else { return nil }
        let digest = SHA256.hash(data: data)
        return digest.compactMap { String(format: "%02x", $0) }.joined()
    }()
    
    func hasDevicesToVerifyAgainst() async -> Result<Bool, ClientProxyError> {
        do {
            let result = try await client.encryption().hasDevicesToVerifyAgainst()
            return .success(result)
        } catch {
            MXLog.error("Failed checking hasDevicesToVerifyAgainst with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func hasEncryptedRooms() async -> Result<Bool, ClientProxyError> {
        do {
            return try await .success(client.hasEncryptedRooms(timeout: 5))
        } catch {
            MXLog.error("Failed checking hasEncryptedRooms with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func resumeServices() async {
        // AGENT-PLATFORM (1.0.5): no sync on hold, whoever asks: the session manager, or the network coming back.
        guard !isOnHold() else { return }
        MXLog.info("Resuming services")
        
        guard !hasEncounteredAuthError else {
            MXLog.warning("Ignoring request, this client has an unknown token.")
            return
        }
        
        let offline = networkMonitor.reachabilityPublisher.value != .reachable
        
        await transitionServices(to: .running(offline: offline)).value
    }
    
    /// A stored task for restarting the sync after a failure. This is stored so that we can cancel
    /// it when `pauseServices` is called (e.g. when signing out) to prevent an otherwise infinite
    /// loop that was triggered by trying to sync a signed out session.
    @CancellableTask private var restartTask: Task<Void, Never>?
    
    private func restartServices() {
        guard restartTask == nil else { return }
        
        restartTask = Task { [weak self] in
            do {
                // Until the SDK can tell us the failure, we add a small
                // delay to avoid generating multi-gigabyte log files.
                try await Task.sleep(for: .milliseconds(250))
                await self?.resumeServices()
            } catch {
                MXLog.error("Restart cancelled.")
            }
            self?.restartTask = nil
        }
    }
    
    func pauseServices() async {
        MXLog.info("Pausing services")
        
        if restartTask != nil {
            restartTask = nil
        }
        
        await transitionServices(to: .suspended).value
    }
    
    func startSearchBackfill(strategy: SearchBackfillStrategy) {
        if strategy == .foreground, isSearchBackfillRunning {
            return
        }
        
        MXLog.info("Starting search backfill with strategy: \(strategy)")
        searchBackfillTaskHandle?.cancel()
        searchBackfillTaskHandle = client.runSearchBackfill(strategy: strategy)
    }
    
    func stopSearchBackfill() {
        searchBackfillTaskHandle?.cancel()
        searchBackfillTaskHandle = nil
    }
    
    var isSearchBackfillRunning: Bool {
        searchBackfillTaskHandle?.isFinished() == false
    }
    
    func expireSyncSessions() async {
        await syncService.expireSessions()
    }
    
    func accountURL(action: AccountManagementAction) async -> URL? {
        try? await client.accountUrl(action: action).flatMap(URL.init(string:))
    }
    
    func directRoomForUserID(_ userID: String) -> Result<String?, ClientProxyError> {
        do {
            let roomID = try client.getDmRoom(userId: userID)?.id()
            return .success(roomID)
        } catch {
            MXLog.error("Failed retrieving direct room for userID: \(userID) with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM (Brief 0073): the SDK looks at joined rooms only, so a pending
    // DM invite from this person was invisible and «Message» made a second room.
    // Opening the invite shows the stock Accept/Decline instead.
    func directRoomOrPendingInviteForUserID(_ userID: String) -> Result<String?, ClientProxyError> {
        switch directRoomForUserID(userID) {
        case .success(.some(let roomID)):
            .success(roomID)
        case .success(.none):
            .success(Self.pendingDirectInvite(from: userID, in: staticRoomSummaryProvider.roomListPublisher.value))
        case .failure(let error):
            .failure(error)
        }
    }
    
    /// A direct room this account is invited to by `userID`, if any.
    nonisolated static func pendingDirectInvite(from userID: String, in summaries: [RoomSummary]) -> String? {
        summaries.first { summary in
            guard summary.isDirect, case .invite(let inviter) = summary.joinRequestType else { return false }
            return inviter?.userID == userID
        }?.id
    }
    
    func createRoom(_ parameters: CreateRoomParameters) async -> Result<String, ClientProxyError> {
        do {
            let roomID = try await client.createRoom(request: parameters.rustValue)
            
            await waitForRoomToSync(roomID: roomID)
            
            return .success(roomID)
        } catch {
            if parameters.isDirect {
                MXLog.error("Failed creating direct room for userID: \(parameters.userIDs.joined(separator: ", ")) with error: \(error)")
            } else if parameters.isSpace {
                MXLog.error("Failed creating space with error: \(error)")
            } else {
                MXLog.error("Failed creating room with error: \(error)")
            }
            return .failure(.sdkError(error))
        }
    }
    
    func joinRoom(_ roomID: String, via: [String]) async -> Result<Void, ClientProxyError> {
        do {
            let _ = try await client.joinRoomByIdOrAlias(roomIdOrAlias: roomID, serverNames: via)
            
            await waitForRoomToSync(roomID: roomID, timeout: .seconds(30))
            
            return .success(())
        } catch ClientError.MatrixApi(.unknown, _, _, _) {
            MXLog.error("Failed joining roomID: \(roomID) invalid invite")
            return .failure(.invalidInvite)
        } catch ClientError.MatrixApi(.forbidden, _, _, _) {
            MXLog.error("Failed joining roomID: \(roomID) forbidden")
            return .failure(.forbiddenAccess)
        } catch {
            MXLog.error("Failed joining roomID: \(roomID) with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func joinRoomAlias(_ roomAlias: String) async -> Result<Void, ClientProxyError> {
        do {
            let room = try await client.joinRoomByIdOrAlias(roomIdOrAlias: roomAlias, serverNames: [])
            
            await waitForRoomToSync(roomID: room.id(), timeout: .seconds(30))
            
            return .success(())
        } catch ClientError.MatrixApi(.unknown, _, _, _) {
            MXLog.error("Failed joining roomAlias: \(roomAlias) invalid invite")
            return .failure(.invalidInvite)
        } catch ClientError.MatrixApi(.forbidden, _, _, _) {
            MXLog.error("Failed joining roomAlias: \(roomAlias) forbidden")
            return .failure(.forbiddenAccess)
        } catch {
            MXLog.error("Failed joining roomAlias: \(roomAlias) with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func knockRoom(_ roomID: String, via: [String], message: String?) async -> Result<Void, ClientProxyError> {
        do {
            let _ = try await client.knock(roomIdOrAlias: roomID, reason: message, serverNames: via)
            await waitForRoomToSync(roomID: roomID, timeout: .seconds(30))
            return .success(())
        } catch {
            MXLog.error("Failed knocking roomID: \(roomID) with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func knockRoomAlias(_ roomAlias: String, message: String?) async -> Result<Void, ClientProxyError> {
        do {
            let room = try await client.knock(roomIdOrAlias: roomAlias, reason: message, serverNames: [])
            await waitForRoomToSync(roomID: room.id(), timeout: .seconds(30))
            return .success(())
        } catch {
            MXLog.error("Failed knocking roomAlias: \(roomAlias) with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func canJoinRoom(with rules: [AllowRule]) -> Bool {
        for rule in rules {
            if case let .roomMembership(roomID) = rule,
               let room = try? client.getRoom(roomId: roomID),
               room.membership() == .joined {
                return true
            }
        }
        return false
    }
    
    func uploadMedia(_ media: MediaInfo) async -> Result<String, ClientProxyError> {
        guard let mimeType = media.mimeType else {
            MXLog.error("Failed uploading media, invalid mime type: \(media)")
            return .failure(ClientProxyError.invalidMedia)
        }
        
        do {
            let data = try Data(contentsOf: media.url)
            let matrixUrl = try await client.uploadMedia(mimeType: mimeType, data: data, progressWatcher: nil)
            return .success(matrixUrl)
        } catch let ClientError.MatrixApi(errorKind, _, _, _) {
            MXLog.error("Failed uploading media with error kind: \(errorKind)")
            return .failure(ClientProxyError.failedUploadingMedia(errorKind))
        } catch {
            MXLog.error("Failed uploading media with error: \(error)")
            return .failure(ClientProxyError.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM (Brief 0066, step 6.1): an Interactive Post's artifact is uploaded encrypted.
    func uploadEncryptedMedia(_ data: Data) async -> Result<EncryptedUpload, ClientProxyError> {
        do {
            return try await .success(client.uploadEncryptedMedia(data: data))
        } catch let ClientError.MatrixApi(errorKind, _, _, _) {
            MXLog.error("Failed uploading encrypted media with error kind: \(errorKind)")
            return .failure(ClientProxyError.failedUploadingMedia(errorKind))
        } catch {
            MXLog.error("Failed uploading encrypted media with error: \(error)")
            return .failure(ClientProxyError.sdkError(error))
        }
    }
    
    func roomForIdentifier(_ identifier: String) async -> RoomProxyType? {
        let shouldAwait = roomsToAwait.remove(identifier) != nil
        
        // Try fetching the room from the cold cache (if available) first
        if let room = await buildRoomForIdentifier(identifier) {
            return room
        }
        
        if !staticRoomSummaryProvider.statePublisher.value.isLoaded {
            var iterator = staticRoomSummaryProvider.statePublisher.values.makeAsyncIterator()
            while let state = await iterator.next(isolation: #isolation), !state.isLoaded { }
        }
        
        if shouldAwait {
            await waitForRoomToSync(roomID: identifier)
        }
        
        return await buildRoomForIdentifier(identifier)
    }
    
    func roomPreviewForIdentifier(_ identifier: String, via: [String]) async -> Result<RoomPreviewProxyProtocol, ClientProxyError> {
        do {
            let roomPreview = try await client.getRoomPreviewFromRoomId(roomId: identifier, viaServers: via)
            return .success(RoomPreviewProxy(roomPreview: roomPreview))
        } catch ClientError.MatrixApi(.forbidden, _, _, _) {
            MXLog.error("Failed retrieving preview for room: \(identifier) is private")
            return .failure(.roomPreviewIsPrivate)
        } catch {
            MXLog.error("Failed retrieving preview for room: \(identifier) with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func hasJoinedRoom(_ roomID: String) -> Bool {
        do {
            return try client.getRoom(roomId: roomID)?.membership() == .joined
        } catch {
            MXLog.error("Failed checking membership of room: \(roomID), with error: \(error)")
            return false
        }
    }
    
    func roomSummaryForIdentifier(_ identifier: String) -> RoomSummary? {
        staticRoomSummaryProvider.roomListPublisher.value.first { $0.id == identifier }
    }
    
    func imagePackProvider(roomID: String) -> ImagePackProviderProtocol? {
        guard let room = try? client.getRoom(roomId: roomID) else { return nil }
        return ImagePackProvider(room: room, spaceService: spaceServiceProxy.spaceService)
    }
    
    func roomSummaryForAlias(_ alias: String) -> RoomSummary? {
        staticRoomSummaryProvider.roomListPublisher.value.first { $0.canonicalAlias == alias || $0.alternativeAliases.contains(alias) }
    }
    
    func reportRoomForIdentifier(_ identifier: String, reason: String) async -> Result<Void, ClientProxyError> {
        do {
            guard let room = try client.getRoom(roomId: identifier) else {
                MXLog.error("Failed reporting room with identifier: \(identifier), room not in local store")
                return .failure(.roomNotInLocalStore)
            }
            try await room.reportRoom(reason: reason)
            return .success(())
        } catch {
            MXLog.error("Failed reporting room with identifier: \(identifier), with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func loadUserProfileIfNeeded() async -> Result<Void, ClientProxyError> {
        // There's no need to load the profile if we're subscribed to it via /sync
        guard userProfileListenerTaskHandle == nil else { return .success(()) }
        
        do {
            async let displayName = client.displayName()
            async let avatarURLString = client.avatarUrl()
            
            let profile = try await UserProfile(userID: userID,
                                                displayName: displayName,
                                                avatarURL: avatarURLString.flatMap(URL.init),
                                                status: userProfileSubject.value.status)
            loadCachedAvatarURLTask?.cancel()
            hasLoadedUserProfile = true // AGENT-PLATFORM (1.0.5, Q11)
            userProfileSubject.send(profile)
            return .success(())
        } catch {
            MXLog.error("Failed loading user profile with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func setUserDisplayName(_ name: String) async -> Result<Void, ClientProxyError> {
        do {
            try await client.setDisplayName(name: name)
            Task { await self.loadUserProfileIfNeeded() }
            return .success(())
        } catch {
            MXLog.error("Failed setting user display name with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func setUserAvatar(media: MediaInfo) async -> Result<Void, ClientProxyError> {
        guard case let .image(imageURL, _, _) = media, let mimeType = media.mimeType else {
            MXLog.error("Failed uploading, invalid media: \(media)")
            return .failure(.invalidMedia)
        }
        
        do {
            let data = try Data(contentsOf: imageURL)
            try await client.uploadAvatar(mimeType: mimeType, data: data)
            Task { await self.loadUserProfileIfNeeded() }
            return .success(())
        } catch {
            MXLog.error("Failed setting user avatar with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func removeUserAvatar() async -> Result<Void, ClientProxyError> {
        do {
            try await client.removeAvatar()
            Task { await self.loadUserProfileIfNeeded() }
            return .success(())
        } catch {
            MXLog.error("Failed removing user avatar with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM (DECISIONS 2026-11-30, reverses decision 253's «off in 1.0.2»): User Status
    // follows the homeserver again (MSC4262 + a settable `m.status`); the automatic call status
    // stays off, see `init`.
    func isUserStatusSupported() async -> Result<Bool, ClientProxyError> {
        do {
            return try await .success(client.isUserStatusSupported())
        } catch {
            MXLog.error("Failed detecting user status support with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func setUserStatus(_ status: UserStatus.Raw) async -> Result<Void, ClientProxyError> {
        do {
            try await client.setUserStatus(status: status.rustValue)
            // No need to refresh the profile, we only support user status with the profiles /sync extension.
            return .success(())
        } catch {
            MXLog.error("Failed setting user status with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func clearUserStatus() async -> Result<Void, ClientProxyError> {
        do {
            try await client.clearUserStatus()
            // No need to refresh the profile, we only support user status with the profiles /sync extension.
            return .success(())
        } catch {
            MXLog.error("Failed removing user status with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM: feed (Brief 0082, decision 284). The bio's text is never logged.
    func canSetUserBio() async -> Bool {
        do {
            return try await client.canSetProfileField(field: FeedBio.fieldName)
        } catch {
            MXLog.error("Failed checking whether the bio can be set, not offering it: \(error)")
            return false
        }
    }
    
    // AGENT-PLATFORM: feed (Brief 0082, decision 284)
    func userBio() async -> Result<String?, ClientProxyError> {
        do {
            return try await .success(client.ownProfileField(field: FeedBio.fieldName))
        } catch {
            MXLog.error("Failed reading the bio: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM: feed (Brief 0082, decision 284)
    func setUserBio(_ bio: String) async -> Result<Void, ClientProxyError> {
        do {
            try await client.setOwnProfileField(field: FeedBio.fieldName, value: bio)
            return .success(())
        } catch {
            MXLog.error("Failed setting the bio (\(bio.count) characters): \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM: feed (Brief 0082, decision 284)
    func removeUserBio() async -> Result<Void, ClientProxyError> {
        do {
            try await client.deleteOwnProfileField(field: FeedBio.fieldName)
            return .success(())
        } catch {
            MXLog.error("Failed removing the bio: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func linkNewDeviceService() -> LinkNewDeviceServiceProtocol {
        LinkNewDeviceService(handler: client.newGrantLoginWithQrCodeHandler())
    }
    
    func deactivateAccount(password: String, eraseData: Bool) async -> Result<Void, ClientProxyError> {
        // AGENT-PLATFORM (1.0.4 R1): the SDK keeps the tokens after the request, so the sync stops first. A refusal
        // (a wrong password) leaves it stopped until the session starts again: this path is Element's, a Spiral
        // account is deleted through the platform (`SpiralAccountDeletion`), and starting the SDK's sync here would
        // go behind `PlatformSync` (review A2).
        spiralPlatformSync?.stop()
        do {
            try await client.deactivateAccount(password: password, eraseData: eraseData)
            return .success(())
        } catch {
            return .failure(.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM (1.0.5): one small request that needs the token, so an expired one is refreshed on the way.
    func canReachServer() async -> Bool {
        do {
            _ = try await client.getUserPresence(userId: userID)
            return true
        } catch ClientError.MatrixApi {
            return true // Refused, so it answered.
        } catch {
            MXLog.error("The server didn't answer before the sign-out: \(error)")
            // A refused refresh fails a request with the same kind of error as no network does. The SDK reports it
            // (`didReceiveAuthError`) just before the request returns, from its own thread, so it gets a moment.
            for _ in 0..<5 where !hasEncounteredAuthError {
                try? await Task.sleep(for: .milliseconds(100))
            }
            return hasEncounteredAuthError
        }
    }
    
    func logout() async {
        // AGENT-PLATFORM (1.0.4 R1): the session ends here: nothing starts its platform sync again
        // (`PlatformSync.startAgainAfterAFailedSignOutRequest`), and the SDK requires the stop before the request.
        isSigningOut = true
        spiralPlatformSync?.stop()
        do {
            try await client.logout()
        } catch {
            MXLog.error("Failed logging out with error: \(error)")
        }
    }
    
    func setPusher(with configuration: PusherConfiguration) async throws {
        try await client.setPusher(identifiers: configuration.identifiers,
                                   kind: configuration.kind,
                                   appDisplayName: configuration.appDisplayName,
                                   deviceDisplayName: configuration.deviceDisplayName,
                                   profileTag: configuration.profileTag,
                                   lang: configuration.lang,
                                   append: configuration.append)
    }
    
    func deletePusher(with identifiers: PusherIdentifiers) async throws {
        try await client.deletePusher(identifiers: identifiers)
    }
    
    func searchUsers(searchTerm: String, limit: UInt) async -> Result<SearchUsersResults, ClientProxyError> {
        do {
            return try await .success(.init(rustResults: client.searchUsers(searchTerm: searchTerm, limit: UInt64(limit))))
        } catch {
            MXLog.error("Failed searching users with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func profile(for userID: String) async -> Result<UserProfile, ClientProxyError> {
        do {
            return try await .success(.init(rustUserProfile: client.getProfile(userId: userID)))
        } catch {
            MXLog.error("Failed retrieving profile for userID: \(userID) with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func roomDirectorySearchProxy() -> RoomDirectorySearchProxyProtocol {
        RoomDirectorySearchProxy(roomDirectorySearch: client.roomDirectorySearch())
    }
    
    func resolveRoomAlias(_ alias: String) async -> Result<ResolvedRoomAlias, ClientProxyError> {
        do {
            guard let resolvedAlias = try await client.resolveRoomAlias(roomAlias: alias) else {
                MXLog.error("Failed resolving room alias, is nil")
                return .failure(.failedResolvingRoomAlias)
            }
            
            // Resolving aliases is done through the directory/room API which returns too many / all known
            // vias, which in turn results in invalid join requests. Trim them to something manageable
            // https://github.com/element-hq/synapse/issues/17298
            let limitedAlias = ResolvedRoomAlias(roomId: resolvedAlias.roomId, servers: Array(resolvedAlias.servers.prefix(50)))
            
            return .success(limitedAlias)
        } catch {
            MXLog.error("Failed resolving room alias: \(alias) with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func isAliasAvailable(_ alias: String) async -> Result<Bool, ClientProxyError> {
        do {
            let result = try await client.isRoomAliasAvailable(alias: alias)
            return .success(result)
        } catch {
            MXLog.error("Failed checking if alias: \(alias) is available with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func urlPreview(for url: URL) async -> Result<URLPreview, ClientProxyError> {
        do {
            guard let json = try await client.getUrlPreview(url: url.absoluteString, ts: nil) else {
                return .failure(.urlPreviewUnavailable)
            }
            return try .success(JSONDecoder().decode(URLPreview.self, from: Data(json.utf8)))
        } catch {
            // The error isn't logged as it can contain the link, which may come from an encrypted room.
            MXLog.info("Failed fetching URL preview")
            return .failure(.sdkError(error))
        }
    }
    
    func clearCaches() async -> Result<Void, ClientProxyError> {
        do {
            return try await .success(client.clearCaches(syncService: syncService))
        } catch {
            MXLog.error("Failed clearing client caches with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func markAllRoomsAsRead() async -> Result<Void, ClientProxyError> {
        do {
            return try await .success(client.markAllRoomsAsRead())
        } catch {
            MXLog.error("Failed marking all rooms as read with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func storeSizes() async -> Result<StoreSizes, ClientProxyError> {
        do {
            return try await .success(client.getStoreSizes())
        } catch {
            MXLog.error("Failed optimizing client stores with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func fetchMediaPreviewConfiguration() async -> Result<MediaPreviewConfig?, ClientProxyError> {
        do {
            let config = try await client.fetchMediaPreviewConfig()
            return .success(config)
        } catch {
            MXLog.error("Failed fetching media preview config with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // MARK: Ignored users
    
    // AGENT-PLATFORM (Brief 0082)
    // AGENT-PLATFORM (1.0.4 R1): the platform's 401 is mended by the SDK, which shares one refresh per session
    // with the platform sync's stream (spiral-platform).
    func spiralNewerAccessToken(rejected: String) async -> String? {
        await client.spiralNewerAccessToken(rejected: rejected)
    }
    
    func makeSpiralPlatformSync(baseURL: URL, language: String?, effects: SpiralPlatformEffects) -> SpiralPlatformSyncProtocol? {
        do {
            let sync = try client.spiralPlatformSync(config: SpiralPlatformConfig(baseUrl: baseURL.absoluteString, language: language, userAgent: nil),
                                                     me: userID,
                                                     effects: effects)
            spiralPlatformSync = sync
            return sync
        } catch {
            MXLog.error("Failed making the platform sync: \(error)")
            return nil
        }
    }
    
    func spiralCallHistory() -> SpiralCallHistoryProtocol? { // AGENT-PLATFORM (1.0.5, the Calls tab)
        isSigningOut ? nil : client.spiralCallHistory()
    }
    
    func spiralContactProfile(for userID: String) async -> SpiralContactProfileAnswer { // AGENT-PLATFORM (1.0.5, Brief 0088)
        do {
            _ = try await client.getProfile(userId: userID)
            return .found
        } catch ClientError.MatrixApi(_, let code, _, _) {
            return .refused(errcode: code)
        } catch {
            return .noAnswer
        }
    }
    
    func ignoreUser(_ userID: String) async -> Result<Void, ClientProxyError> {
        do {
            try await client.ignoreUser(userId: userID)
            return .success(())
        } catch {
            MXLog.error("Failed ignoring user with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func unignoreUser(_ userID: String) async -> Result<Void, ClientProxyError> {
        do {
            try await client.unignoreUser(userId: userID)
            return .success(())
        } catch {
            MXLog.error("Failed unignoring user with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // MARK: Recently visited rooms
    
    func trackRecentlyVisitedRoom(_ roomID: String) async -> Result<Void, ClientProxyError> {
        do {
            try await client.trackRecentlyVisitedRoom(room: roomID)
            return .success(())
        } catch {
            MXLog.error("Failed tracking recently visited room: \(roomID) with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func recentlyVisitedRoomIDs() async -> Result<[String], ClientProxyError> {
        do {
            let result = try await client.getRecentlyVisitedRooms()
            return .success(result)
        } catch {
            MXLog.error("Failed retrieving recently visited rooms with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func recentlyVisitedRooms(filter: @Sendable (JoinedRoomProxyProtocol) async -> Bool) async -> [JoinedRoomProxyProtocol] {
        let maxResultsToReturn = 5
        
        guard case let .success(roomIdentifiers) = await recentlyVisitedRoomIDs() else {
            return []
        }
        
        var rooms: [JoinedRoomProxyProtocol] = []
        
        for roomID in roomIdentifiers {
            guard case let .joined(roomProxy) = await roomForIdentifier(roomID),
                  await filter(roomProxy) else {
                continue
            }
            
            rooms.append(roomProxy)
            
            if rooms.count >= maxResultsToReturn {
                return rooms
            }
        }
        
        return rooms
    }
    
    func recentConversationCounterparts() async -> [UserProfile] {
        let maxResultsToReturn = 5
        
        guard case let .success(roomIdentifiers) = await recentlyVisitedRoomIDs() else {
            return []
        }
        
        var users: OrderedSet<UserProfile> = []
        
        for roomID in roomIdentifiers {
            guard case let .joined(roomProxy) = await roomForIdentifier(roomID),
                  roomProxy.infoPublisher.value.isDirect,
                  // Wait for the members to load given its a fresh room proxy.
                  let members = await roomProxy.members() else {
                continue
            }
            
            for member in members where member.isActive && member.userID != userID {
                users.append(.init(userID: member.userID, displayName: member.displayName, avatarURL: member.avatarURL))
                
                // Return early to avoid unnecessary work
                if users.count >= maxResultsToReturn {
                    return users.elements
                }
            }
        }
        
        return users.elements
    }
    
    // MARK: Moderation & Safety
    
    func setTimelineMediaVisibility(_ value: TimelineMediaVisibility) async -> Result<Void, ClientProxyError> {
        do {
            try await client.setMediaPreviewDisplayPolicy(policy: value.rustValue)
            return .success(())
        } catch {
            MXLog.error("Failed to set timeline media visibility: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func setHideInviteAvatars(_ value: Bool) async -> Result<Void, ClientProxyError> {
        do {
            try await client.setInviteAvatarsDisplayPolicy(policy: value ? .off : .on)
            return .success(())
        } catch {
            MXLog.error("Failed to set hide invite avatars: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // MARK: Retention
    
    func fetchRetentionConfiguration() async -> Result<Void, ClientProxyError> {
        do {
            _ = try await client.fetchRetentionConfiguration()
            return .success(())
        } catch {
            MXLog.error("Failed fetching retention configuration with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // MARK: Presence
    
    func configurePresence(_ presence: ClientProxyPresence, sendImmediately: Bool) async -> Result<Void, ClientProxyError> {
        do {
            try await client.setPresence(presence: presence.rustValue, immediate: sendImmediately)
            return .success(())
        } catch {
            MXLog.error("Failed setting presence with error: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM (Brief 0072, ADR-0084)
    func accountData(eventType: String) async -> Result<String?, ClientProxyError> {
        do {
            return try await .success(client.accountData(eventType: eventType))
        } catch {
            MXLog.error("Failed reading account data \(eventType): \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM (Brief 0072, ADR-0084)
    func setAccountData(eventType: String, content: String) async -> Result<Void, ClientProxyError> {
        do {
            try await client.setAccountData(eventType: eventType, content: content)
            return .success(())
        } catch {
            MXLog.error("Failed writing account data \(eventType): \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // AGENT-PLATFORM (1.0.4): a post's artifact, read with Rust's bound.
    func spiralPostArtifact(source: MediaSource) async -> Result<Data, SpiralArtifactFetchError> {
        do {
            return try await .success(client.spiralPostArtifactFetch(source: source))
        } catch let error as SpiralArtifactFetchError {
            return .failure(error)
        } catch {
            return .failure(.Unavailable(msg: "\(error)"))
        }
    }

    // AGENT-PLATFORM (Brief 0072, ADR-0083)
    func userPresence(for userID: String) async -> Result<UserPresence, ClientProxyError> {
        do {
            let presence = try await client.getUserPresence(userId: userID)
            return .success(UserPresence(rustValue: presence, receivedAt: Date()))
        } catch ClientError.MatrixApi(.forbidden, _, _, _) {
            // Expected: no shared room, or no such user. Not an error worth a log line.
            return .failure(.forbiddenAccess)
        } catch {
            MXLog.error("Failed reading presence for \(userID): \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    // MARK: - Private
    
    private func setupSubscriptions(canSubscribeToUserProfile: Bool) async {
        networkMonitor.reachabilityPublisher
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] reachability in
                if reachability == .reachable {
                    Task {
                        await self?.resumeServices()
                    }
                } else if let self, case .running = desiredServiceState {
                    // AGENT-PLATFORM (operator 2026-12-12): no network is no homeserver, at once, before the sync
                    // service notices: the screens say «Connecting…» from this (`isConnectingPublisher`), in place of
                    // Element's offline toast.
                    homeserverReachabilitySubject.send(.unreachable)
                }
            }
            .store(in: &cancellables)
        
        if canSubscribeToUserProfile {
            userProfileListenerTaskHandle = try? client.subscribeToOwnProfile(listener: SDKListener.onMainActor { [weak self] profile in
                guard let self else { return }
                // AGENT-PLATFORM (1.0.5, Q11): the first value is the store's, an empty default when it holds none yet
                // (offline before the first sync): only a stored profile with something in it was the server's. Every
                // later value is a sync's.
                if hasReceivedStoredProfile || profile.displayName != nil || profile.avatarUrl != nil || profile.status != nil {
                    hasLoadedUserProfile = true
                }
                hasReceivedStoredProfile = true
                userProfileSubject.send(.init(rustUserProfile: profile))
            })
        }
        
        ignoredUsersListenerTaskHandle = client.subscribeToIgnoredUsers(listener: SDKListener.onMainActor { [weak self] ignoredUsers in
            self?.ignoredUsers.subscriptionDelivered(ignoredUsers) // AGENT-PLATFORM
        })
        
        await updateVerificationState(client.encryption().verificationState())
        // AGENT-PLATFORM (1.0.4, docs/project/DECISIONS.md «Verification state updates in order»): one consumer
        // handles the SDK's updates in the order it sent them. A `Task` per update let an older `unverified`,
        // waiting while the verification controller was built, land after `verified` and stay (E2E ID1).
        let (verificationStateUpdates, verificationStateContinuation) = AsyncStream.makeStream(of: VerificationState.self,
                                                                                               bufferingPolicy: .bufferingNewest(1))
        verificationStateUpdatesTask = Task { [weak self] in
            for await verificationState in verificationStateUpdates {
                await self?.updateVerificationState(verificationState)
            }
        }
        verificationStateListenerTaskHandle = client.encryption().verificationStateListener(listener: SDKListener { verificationState in
            verificationStateContinuation.yield(verificationState)
        })
        
        sendQueueStatusListenerTaskHandle = client.subscribeToSendQueueStatus(listener: SDKListener.onMainActor { [weak self] roomID, error in
            MXLog.error("Send queue failed in room: \(roomID) with error: \(error)")
            self?.sendQueueStatusSubject.send(false)
        })
        
        sendQueueUpdatesListenerTaskHandle = try? await client.subscribeToSendQueueUpdates(listener: SDKListener.onMainActor { [analyticsService] _, update in
            switch update {
            case .newLocalEvent(let transactionID):
                analyticsService.signpost.startTransaction(.sendMessage(uuid: transactionID))
            case .sentEvent(let transactionID, _):
                analyticsService.signpost.finishTransaction(.sendMessage(uuid: transactionID))
            default:
                break
            }
        })
        
        sendQueueStatusSubject
            .combineLatest(homeserverReachabilityPublisher)
            .debounce(for: 1.0, scheduler: DispatchQueue.main)
            .sink { [weak self, client] enabled, reachability in
                MXLog.info("Send queue status changed to enabled: \(enabled), homeserver reachability: \(reachability)")
                
                // Don't restart the send queue unless the client is meant to be running; doing so while
                // suspended would generate network activity in the window we paused to keep quiet.
                if enabled == false, reachability == .reachable, case .running = self?.desiredServiceState {
                    MXLog.info("Enabling all send queues")
                    Task {
                        await client.enableAllSendQueues(enable: true)
                    }
                }
            }
            .store(in: &cancellables)
        
        actionsPublisher
            .filter(\.isSyncUpdate)
            .throttle(for: 86400, scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                Task { await self?.capabilities.refresh() }
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Pausing and resuming
    
    private enum ServiceState { case running(offline: Bool), suspended }
    
    /// The state the sync service and client *should* be in, updated by ``resumeServices()`` and ``pauseServices()``.
    private var desiredServiceState: ServiceState = .suspended
    
    /// Serialises service state transitions so that pause and resume never interleave. Each request chains onto
    /// the previous one and the reconcile always drives the SDK to the *latest* desired state, so a late background
    /// pause can no longer strand the client suspended after a foreground resume.
    private var serviceStateTask: Task<Void, Never>?
    
    @discardableResult
    private func transitionServices(to state: ServiceState) -> Task<Void, Never> {
        desiredServiceState = state
        
        let previousTask = serviceStateTask
        let task = Task { [weak self] in
            await previousTask?.value
            await self?.reconcileServiceState()
        }
        serviceStateTask = task
        return task
    }
    
    private func reconcileServiceState() async {
        switch desiredServiceState {
        case .running(let offline):
            if userSettings.app.clientPausingAndResumingEnabled {
                do {
                    MXLog.info("Resuming client")
                    try await client.resume()
                } catch {
                    MXLog.error("Failed resuming client with error: \(error)")
                }
            }
            
            if offline {
                MXLog.warning("Ignoring sync services, network unreachable.")
                // AGENT-PLATFORM (operator 2026-12-12): opened with no network (a cold launch, or back from the
                // background on a plane), the homeserver is unreachable, not the launch's `.reachable` nor the
                // background's `.suspended`: otherwise «Connecting…» never shows over stale data.
                homeserverReachabilitySubject.send(.unreachable)
                return
            }
            
            MXLog.info("Starting sync")
            await syncService.start()
            
            updateHomeserverReachability()
            
            // If we are using OAuth we want to cache the account management URL in volatile memory on the SDK side.
            // To avoid the cache being invalidated while the app is backgrounded, we cache at every sync start.
            // Fire and forget as it might hit the network.
            Task { await cacheAccountURL() }
            
            // Nudge the send queue listener to re-evaluate now that we're running; a resume doesn't otherwise
            // emit, and the SDK only re-enables queues when client.resume() runs (gated behind the flag).
            sendQueueStatusSubject.send(sendQueueStatusSubject.value)
        case .suspended:
            updateHomeserverReachability()
            
            stopSearchBackfill()
            
            MXLog.info("Stopping sync")
            await syncService.stop()
            MXLog.info("Sync stopped")
            
            if userSettings.app.clientPausingAndResumingEnabled {
                do {
                    MXLog.info("Pausing client")
                    try await client.pause()
                } catch {
                    MXLog.error("Failed pausing client with error: \(error)")
                }
            }
        }
    }
    
    // MARK: - Other
    
    private func cacheAccountURL() async {
        // Calling this function for the first time will cache the account URL in volatile memory for 24 hrs on the SDK.
        _ = try? await client.accountUrl(action: nil)
    }
    
    private func updateVerificationState(_ verificationState: VerificationState) async {
        var verificationState = Self.sessionVerificationState(verificationState)
        
        // The session verification controller requires the user's identity which
        // isn't available before a keys query response. Use the verification
        // state updates as an aproximation for when that happens.
        if await buildSessionVerificationControllerProxyIfPossible(verificationState: verificationState) {
            // AGENT-PLATFORM (1.0.4): the build waits, and the SDK may have moved on meanwhile
            // (unverified → verified as a new identity is self-signed), so publish its state now.
            verificationState = Self.sessionVerificationState(client.encryption().verificationState())
        }
        
        // Only update the session verification state after creating a session
        // verification proxy to avoid race conditions
        verificationStateSubject.send(verificationState)
    }
    
    private static func sessionVerificationState(_ verificationState: VerificationState) -> SessionVerificationState {
        switch verificationState {
        case .unknown:
            .unknown
        case .unverified:
            .unverified
        case .verified:
            .verified
        }
    }
    
    /// Returns whether it waited for the SDK to build the controller. // AGENT-PLATFORM (1.0.4)
    private func buildSessionVerificationControllerProxyIfPossible(verificationState: SessionVerificationState) async -> Bool {
        guard sessionVerificationController == nil, verificationState != .unknown else {
            return false
        }
        
        do {
            let sessionVerificationController = try await client.getSessionVerificationController()
            self.sessionVerificationController = SessionVerificationControllerProxy(sessionVerificationController: sessionVerificationController)
        } catch {
            MXLog.error("Failed retrieving session verification controller proxy with error: \(error)")
        }
        return true
    }
    
    private func loadUserAvatarURLFromCache() {
        loadCachedAvatarURLTask = Task {
            do {
                let urlString = try await self.client.cachedAvatarUrl()
                guard !Task.isCancelled else { return }
                let profile = self.userProfileSubject.value
                self.userProfileSubject.value = UserProfile(userID: profile.id,
                                                            displayName: profile.displayName,
                                                            avatarURL: urlString.flatMap(URL.init),
                                                            status: profile.status)
            } catch {
                MXLog.error("Failed to look for the avatar url in the cache: \(error)")
            }
        }
    }
    
    /// The latest state reported by the sync service. Stored so reachability can be recomputed after a
    /// resume, where the store reopens but the service may not emit a fresh state.
    private var syncServiceState: SyncServiceState?
    
    private func createSyncServiceStateObserver(_ syncService: SyncService) -> TaskHandle {
        syncService.state(listener: SDKListener.onMainActor { [weak self] state in
            guard let self else { return }
            
            MXLog.info("Received sync service update: \(state)")
            
            syncServiceState = state
            
            if case .error = state {
                restartServices()
            } else {
                updateHomeserverReachability()
            }
        })
    }
    
    private func updateHomeserverReachability() {
        let reachability: HomeserverReachability = if case .suspended = desiredServiceState {
            .suspended
        } else if syncServiceState == .offline {
            .unreachable
        } else {
            .reachable
        }
        
        homeserverReachabilitySubject.send(reachability)
    }
    
    private func createMediaPreviewConfigObserver() async -> TaskHandle? {
        do {
            return try await client.subscribeToMediaPreviewConfig(listener: SDKListener.onMainActor { [weak self] config in
                guard let self else { return }
                
                if let config {
                    timelineMediaVisibilitySubject.send(config.mediaPreviewVisibility)
                    hideInviteAvatarsSubject.send(config.hideInviteAvatars)
                } else {
                    // return default values
                    timelineMediaVisibilitySubject.send(.always)
                    hideInviteAvatarsSubject.send(false)
                }
            })
        } catch {
            MXLog.error("Failed creating media preview config observer: \(error)")
            return nil
        }
    }
    
    private func createLiveLocationOwnInfoUpdatesObserver() -> TaskHandle? {
        do {
            return try client.subscribeToOwnBeaconInfoUpdates(listener: SDKListener.onMainActor { [weak self] update in
                guard let self else { return }
                let appUpdate = LiveLocationOwnInfoUpdate(roomID: update.roomId,
                                                          eventID: update.eventId,
                                                          isLive: update.live)
                liveLocationOwnInfoUpdatesSubject.send(appUpdate)
            })
        } catch {
            MXLog.error("Failed creating own beacon info updates observer: \(error)")
            return nil
        }
    }
    
    private func createRoomListServiceObserver(_ roomListService: RoomListService) -> TaskHandle {
        roomListService.state(listener: SDKListener.onMainActor { [weak self] state in
            guard let self else { return }
            
            MXLog.info("Received room list update: \(state)")
            
            switch state {
            case .initial, .settingUp, .recovering:
                break // Don't do anything until we're actually running.
            case .running:
                // Hide the sync spinner as soon as we get any update back
                actionsSubject.send(.receivedSyncUpdate)
                
                if !ignoredUsers.isKnown { // AGENT-PLATFORM
                    updateIgnoredUsers()
                }
            case .error, .terminated:
                break // The sync service is responsible for handling error and termination
            }
        })
    }
    
    private func createRoomListLoadingStateUpdateObserver(_ roomListService: RoomListService) -> TaskHandle {
        roomListService.syncIndicator(delayBeforeShowingInMs: 1000, delayBeforeHidingInMs: 0, listener: SDKListener.onMainActor { [weak self] state in
            guard let self else { return }
            
            switch state {
            case .show:
                loadingStateSubject.send(.loading)
            case .hide:
                loadingStateSubject.send(.notLoading)
            }
        })
    }
    
    private func buildRoomForIdentifier(_ roomID: String) async -> RoomProxyType? {
        do {
            guard let room = try client.getRoom(roomId: roomID) else {
                return nil
            }
            
            switch room.membership() {
            case .invited:
                return try await .invited(InvitedRoomProxy(room: room))
            case .knocked:
                return try await .knocked(KnockedRoomProxy(room: room))
            case .joined:
                let roomProxy = try await JoinedRoomProxy(roomListService: roomListService,
                                                          room: room,
                                                          userSettings: userSettings,
                                                          analyticsService: analyticsService,
                                                          eventStringBuilder: eventStringBuilder)
                
                return .joined(roomProxy)
            case .left:
                return .left
            case .banned:
                return try await .banned(BannedRoomProxy(room: room))
            }
        } catch {
            MXLog.error("Failed retrieving room: \(roomID), with error: \(error)")
            return nil
        }
    }
    
    private func waitForRoomToSync(roomID: String, timeout: Duration = .seconds(10)) async {
        MXLog.info("Wait for \(roomID)")
        let runner = ExpiringTaskRunner { [weak self] in
            guard let self else { return }
            
            do {
                _ = try await client.awaitRoomRemoteEcho(roomId: roomID)
                MXLog.info("Wait for \(roomID) got remote echo.")
            } catch {
                MXLog.info("Failed waiting for remote echo in \(roomID): \(error)")
            }
        }
        
        do {
            try await runner.run(timeout: timeout)
        } catch {
            MXLog.info("Wait for \(roomID) failed: \(error)")
        }
    }
    
    private func updateIgnoredUsers() {
        // AGENT-PLATFORM: retried while unknown; weak, so the tries never keep a signed-out proxy alive.
        Task { [weak self] in
            guard let list = self?.ignoredUsers else { return }
            await list.load { [weak self] in
                guard let self else { throw CancellationError() }
                return try await client.ignoredUsers()
            }
        }
    }
    
    // MARK: - Crypto
    
    func ed25519Base64() async -> String? {
        await client.encryption().ed25519Key()
    }
    
    func curve25519Base64() async -> String? {
        await client.encryption().curve25519Key()
    }
    
    func pinUserIdentity(_ userID: String) async -> Result<Void, ClientProxyError> {
        MXLog.info("Pinning current identity for user: \(userID)")
        
        do {
            guard let userIdentity = try await client.encryption().userIdentity(userId: userID, fallbackToServer: true) else {
                MXLog.error("Failed retrieving identity for user: \(userID)")
                return .failure(.failedRetrievingUserIdentity)
            }
            
            return try await .success(userIdentity.pin())
        } catch {
            MXLog.error("Failed pinning current identity for user: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func withdrawUserIdentityVerification(_ userID: String) async -> Result<Void, ClientProxyError> {
        MXLog.info("Withdrawing current identity verification for user: \(userID)")
        
        do {
            guard let userIdentity = try await client.encryption().userIdentity(userId: userID, fallbackToServer: true) else {
                MXLog.error("Failed retrieving identity for user: \(userID)")
                return .failure(.failedRetrievingUserIdentity)
            }
            
            return try await .success(userIdentity.withdrawVerification())
        } catch {
            MXLog.error("Failed withdrawing current identity verification for user: \(error)")
            return .failure(.sdkError(error))
        }
    }
    
    func resetIdentity() async -> Result<IdentityResetHandle?, ClientProxyError> {
        do {
            return try await .success(client.encryption().resetIdentity())
        } catch {
            return .failure(.sdkError(error))
        }
    }
    
    func userIdentity(for userID: String, fallBackToServer: Bool) async -> Result<UserIdentityProxyProtocol?, ClientProxyError> {
        do {
            return try await .success(client.encryption().userIdentity(userId: userID, fallbackToServer: fallBackToServer).map(UserIdentityProxy.init))
        } catch {
            MXLog.error("Failed retrieving user identity: \(error)")
            return .failure(.sdkError(error))
        }
    }
}

private final class ClientDelegateWrapper: ClientDelegate {
    private let authErrorCallback: @Sendable () -> Void
    private let backgroundTaskErrorCallback: @Sendable (MatrixRustSDK.BackgroundTaskFailureReason) -> Void
    
    init(authErrorCallback: @escaping @Sendable () -> Void,
         backgroundTaskErrorCallback: @escaping @Sendable (MatrixRustSDK.BackgroundTaskFailureReason) -> Void) {
        self.authErrorCallback = authErrorCallback
        self.backgroundTaskErrorCallback = backgroundTaskErrorCallback
    }
    
    // MARK: - ClientDelegate
    
    func didReceiveAuthError(isSoftLogout: Bool) {
        MXLog.error("Received authentication error, softlogout=\(isSoftLogout)")
        // Note: soft logout isn't supported by MAS so we don't use it.
        authErrorCallback()
    }
    
    // periphery:ignore - required by the SDK's delegate protocol
    func didRefreshTokens() {
        MXLog.info("Delegating session updates to the ClientSessionDelegate.")
    }
    
    func onBackgroundTaskErrorReport(taskName: String, error: MatrixRustSDK.BackgroundTaskFailureReason) {
        backgroundTaskErrorCallback(error)
    }
}

// AGENT-PLATFORM (decision 157): the SDK reports an undecryptable event from
// its own threads, and `actionsPublisher`'s subscribers are main-actor
// closures that trap when called anywhere else, so the report hops first.
extension ClientProxy {
    static func makeDecryptionErrorDelegate(actionsSubject: PassthroughSubject<ClientProxyAction, Never>) -> UnableToDecryptDelegate {
        SDKListener.onMainActor { info in
            actionsSubject.send(.receivedDecryptionError(info))
        }
    }
}

private struct ClientProxyServices {
    let syncService: SyncService
    let roomListService: RoomListService
    let roomSummaryProvider: RoomSummaryProviderProtocol
    let alternateRoomSummaryProvider: RoomSummaryProviderProtocol
    let globalSearchSummaryProvider: RoomSummaryProviderProtocol
    let staticRoomSummaryProvider: StaticRoomSummaryProviderProtocol
    let eventStringBuilder: RoomEventStringBuilder
    
    init(client: ClientProtocol,
         notificationSettings: NotificationSettingsProxyProtocol,
         userSettings: UserSettings) async throws {
        let syncService = try await client
            .syncService()
            .withOfflineMode()
            .withSharePos(enable: true)
            .finish()
        
        let roomListService = syncService.roomListService()
        
        let roomMessageEventStringBuilder = RoomMessageEventStringBuilder(attributedStringBuilder: AttributedStringBuilder(cacheKey: "roomList",
                                                                                                                           mentionBuilder: PlainMentionBuilder(),
                                                                                                                           permalinkBuilder: PermalinkBuilder(userSettings: userSettings),
                                                                                                                           rendersEmoticonsAsImages: false),
                                                                          style: .senderPrefixed,
                                                                          ownUserID: try client.userId(), // AGENT-PLATFORM (1.0.4)
                                                                          templateTitle: RoomEventStringBuilder.readerLanguageTemplateTitle) // AGENT-PLATFORM
        
        eventStringBuilder = try RoomEventStringBuilder(stateEventStringBuilder: RoomStateEventStringBuilder(userID: client.userId()),
                                                        messageEventStringBuilder: roomMessageEventStringBuilder,
                                                        shouldPrefixSenderName: true)
        
        roomSummaryProvider = RoomSummaryProvider(roomListService: roomListService,
                                                  eventStringBuilder: eventStringBuilder,
                                                  name: "AllRooms",
                                                  shouldUpdateVisibleRange: true,
                                                  includesJoinedSpaces: !userSettings.app.spacesEnabled, // AGENT-PLATFORM (decision 301)
                                                  notificationSettings: notificationSettings,
                                                  userSettings: userSettings)
        try await roomSummaryProvider.setRoomList(roomListService.allRooms())
        
        alternateRoomSummaryProvider = RoomSummaryProvider(roomListService: roomListService,
                                                           eventStringBuilder: eventStringBuilder,
                                                           name: "AlternateAllRooms",
                                                           includesOnlyJoinedRooms: true,
                                                           notificationSettings: notificationSettings,
                                                           userSettings: userSettings)
        
        // Separate from the alternate provider: global search holds its filter all session and would override the pickers' filters.
        globalSearchSummaryProvider = RoomSummaryProvider(roomListService: roomListService,
                                                          eventStringBuilder: eventStringBuilder,
                                                          name: "GlobalSearchAllRooms",
                                                          includesOnlyJoinedRooms: true,
                                                          notificationSettings: notificationSettings,
                                                          userSettings: userSettings)
        
        staticRoomSummaryProvider = RoomSummaryProvider(roomListService: roomListService,
                                                        eventStringBuilder: eventStringBuilder,
                                                        name: "StaticAllRooms",
                                                        roomListPageSize: .max,
                                                        notificationSettings: notificationSettings,
                                                        userSettings: userSettings)
        
        // Setting a provider's room list will create summaries for every room so
        // wait until the app is fully running for the alternate, search and static providers.
        Task { [roomSummaryProvider, alternateRoomSummaryProvider, globalSearchSummaryProvider, staticRoomSummaryProvider] in
            // Wait for actual content (or a loaded-but-empty account) as the loading state
            // doesn't take into account the app having build and published any summaries.
            await roomSummaryProvider.waitForRoomsOrNone() // AGENT-PLATFORM (1.0.5): also when the state comes last.
            
            do {
                try await alternateRoomSummaryProvider.setRoomList(roomListService.allRooms())
                try await globalSearchSummaryProvider.setRoomList(roomListService.allRooms())
                try await staticRoomSummaryProvider.setRoomList(roomListService.allRooms())
            } catch {
                fatalError("Failed setting up the deferred room summary providers: \(error)")
            }
        }
        
        self.syncService = syncService
        self.roomListService = roomListService
    }
}

private extension MediaPreviewConfig {
    var mediaPreviewVisibility: TimelineMediaVisibility {
        switch mediaPreviews {
        case .on:
            .always
        case .private:
            .privateOnly
        case .off:
            .never
        case .none:
            .always
        }
    }
    
    var hideInviteAvatars: Bool {
        switch inviteAvatars {
        case .off:
            true
        case .on:
            false
        case .none:
            true
        }
    }
}

private extension TimelineMediaVisibility {
    var rustValue: MediaPreviews {
        switch self {
        case .always:
            .on
        case .never:
            .off
        case .privateOnly:
            .private
        }
    }
}

// AGENT-PLATFORM (Brief 0072, ADR-0083)
private extension UserPresence {
    init(rustValue: MatrixRustSDK.UserPresence, receivedAt: Date) {
        self.init(userID: rustValue.userId,
                  state: .init(rustValue: rustValue.presence),
                  lastActiveAgo: rustValue.lastActiveAgoMs.map { TimeInterval($0) / 1000 },
                  currentlyActive: rustValue.currentlyActive ?? false,
                  lastSeenBucket: rustValue.lastSeen.map(UserPresence.LastSeenBucket.init(rustValue:)),
                  receivedAt: receivedAt)
    }
}

// AGENT-PLATFORM (Brief 0072, ADR-0084)
private extension UserPresence.LastSeenBucket {
    init(rustValue: PresenceLastSeen) {
        switch rustValue {
        case .recently: self = .recently
        case .withinWeek: self = .withinWeek
        case .withinMonth: self = .withinMonth
        case .longAgo: self = .longAgo
        }
    }
}

private extension UserPresence.State {
    init(rustValue: PresenceState) {
        switch rustValue {
        case .online: self = .online
        case .unavailable: self = .unavailable
        case .offline: self = .offline
        }
    }
}

private extension ClientProxyPresence {
    var rustValue: PresenceState {
        switch self {
        case .online:
            .online
        case .unavailable:
            .unavailable
        case .offline:
            .offline
        }
    }
}
