//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK
import OrderedCollections

/// Owns the live session of every account signed in on this device, most recently active first.
///
/// Accounts only change here: coordinators call its lifecycle methods for the user's actions and react
/// to its callbacks, rather than changing accounts themselves. Flows only receive the `UserSessionDetails` of its sessions.
final class UserSessionManager: UserSessionManagerProtocol {
    private let userSessionStore: UserSessionStoreProtocol
    private let appSettings: AppSettings // AGENT-PLATFORM (Brief 0073): the pending invitation goes with a logout.
    private let notificationManager: NotificationManagerProtocol
    private let liveLocationManager: LiveLocationManagerProtocol
    // AGENT-PLATFORM (Brief 0067): no ElementCallManager, calls are CallKit + native MatrixRTC (ADR-0079).
    private let userSessionMigrator: UserSessionMigratorProtocol
    private let signposter: Signposter
    /// AGENT-PLATFORM (1.0.4): runs after the account's flow stopped and before its token is revoked; the call
    /// declines its stop sent go out with that token. Not for a remote logout: its token is already dead.
    private let beforeRevokingToken: () async -> Void
    /// AGENT-PLATFORM (1.0.4): the posts' private objects, a file per account, deleted with the account.
    private let spiralAppPrivateStore: SpiralAppPrivateStore
    /// AGENT-PLATFORM (1.0.5, Brief 0088): who of the phone book is on Spiral, a sealed file per account, deleted with it.
    private let contactMatchFiles: ContactMatchFiles
    /// AGENT-PLATFORM (1.0.4): the CallKit Recents routing, kept per account and removed with it.
    private let callKitRoomRouting: CallKitRoomRouting
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-6): how long a sign-out waits for its offline, and a hidden account's
    /// first sync for its away, before going on without them.
    private let presenceSendTimeout: Duration
    /// AGENT-PLATFORM (1.0.5): whether the first account restored is shown once its cached rooms are in (`LaunchRestorePolicy`).
    private let waitsForCachedRooms: () -> Bool
    /// AGENT-PLATFORM (1.0.5): a page slower than this comes after the tabs, as before 1.0.5.
    private let cachedRoomsTimeout: Duration
    /// AGENT-PLATFORM (1.0.5): how long a sign-out the person asked for waits for the server before asking them.
    private let signOutAnswerTimeout: Duration
    
    private let sessionsSubject = CurrentValueSubject<[UserSessionProtocol], Never>([])
    private let callbacksSubject = PassthroughSubject<UserSessionManagerCallback, Never>()
    private var authErrorsCancellable: AnyCancellable?
    /// Each account's subscription that republishes the sessions when its profile or unread count changes.
    private var sessionChangeCancellables: [String: AnyCancellable] = [:]
    /// Whether the services are running, so that the sessions restored meanwhile are resumed too.
    private var areServicesRunning = false
    /// Accounts whose caches were cleared. Their old session stays live until restoring replaces it.
    private var clearedUserIDs: Set<String> = []
    /// The teardown of each account that's logging out, so that it only runs once.
    private var logoutTasks: [String: Task<Void, Never>] = [:]
    /// Restores the signed in accounts.
    private var restorationTask: Task<Void, Never>?
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-6): each account restored behind the shown one, until its sync starts:
    /// the away it queued, which goes out first.
    private var awaysBeforeFirstSync: [String: Task<Void, Never>] = [:]
    /// AGENT-PLATFORM (1.0.4, lane U): the accounts whose sign-in passed the already-signed-in check and isn't
    /// registered yet (`reserveSignIn`).
    private var signInsInProgress: Set<String> = []
    /// AGENT-PLATFORM (1.0.5, Q9 review): the accounts whose removal the person asked for and is on its way
    /// (`setRemovalExpected`, an asked-for `logout`): an auth error meanwhile isn't a remote logout.
    private var expectedRemovals: Set<String> = []
    /// AGENT-PLATFORM (1.0.5): the accounts in `signOut`, the server or the person still being asked.
    private var signOutsBeingAsked: Set<String> = []
    /// Finishes the `upToDateRoomList` transaction once the active session's room list is up to date.
    private var loadingStateCancellable: AnyCancellable?
    
    /// Every signed in account, most recently selected first, with its session once it's live.
    /// Assigning `nil` removes an account rather than clearing its session.
    private var accounts: OrderedDictionary<String, UserSessionProtocol?> = [:] {
        didSet {
            sessionsSubject.send(accounts.values.compactMap { $0 })
            if accounts.isEmpty {
                loadingStateCancellable = nil
            }
        }
    }
    
    var userIDs: [String] {
        Array(accounts.keys)
    }
    
    var sessionsPublisher: CurrentValuePublisher<[UserSessionProtocol], Never> {
        sessionsSubject.asCurrentValuePublisher()
    }
    
    var activeSession: UserSessionProtocol? {
        accounts.values.first ?? nil
    }
    
    var callbacksPublisher: AnyPublisher<UserSessionManagerCallback, Never> {
        callbacksSubject.eraseToAnyPublisher()
    }
    
    var clientSessionDelegate: ClientSessionDelegate {
        userSessionStore.clientSessionDelegate
    }
    
    init(userSessionStore: UserSessionStoreProtocol,
         appSettings: AppSettings,
         notificationManager: NotificationManagerProtocol,
         liveLocationManager: LiveLocationManagerProtocol,
         userSessionMigrator: UserSessionMigratorProtocol,
         signposter: Signposter,
         spiralAppPrivateStore: SpiralAppPrivateStore = .shared, // AGENT-PLATFORM (1.0.4)
         contactMatchFiles: ContactMatchFiles = .shared, // AGENT-PLATFORM (1.0.5, Brief 0088)
         beforeRevokingToken: @escaping () async -> Void = { }, // AGENT-PLATFORM (1.0.4)
         callKitRoomRouting: CallKitRoomRouting = .standard, // AGENT-PLATFORM (1.0.4)
         presenceSendTimeout: Duration = .seconds(2), // AGENT-PLATFORM (1.0.4, multi-account iOS-6)
         waitsForCachedRooms: @escaping () -> Bool = { false }, // AGENT-PLATFORM (1.0.5)
         cachedRoomsTimeout: Duration = .milliseconds(250), // AGENT-PLATFORM (1.0.5)
         signOutAnswerTimeout: Duration = .seconds(10)) { // AGENT-PLATFORM (1.0.5)
        self.userSessionStore = userSessionStore
        self.appSettings = appSettings
        self.notificationManager = notificationManager
        self.liveLocationManager = liveLocationManager
        self.userSessionMigrator = userSessionMigrator
        self.signposter = signposter
        self.beforeRevokingToken = beforeRevokingToken
        self.spiralAppPrivateStore = spiralAppPrivateStore
        self.contactMatchFiles = contactMatchFiles // AGENT-PLATFORM (1.0.5, Brief 0088)
        self.callKitRoomRouting = callKitRoomRouting
        self.presenceSendTimeout = presenceSendTimeout
        self.waitsForCachedRooms = waitsForCachedRooms // AGENT-PLATFORM (1.0.5)
        self.cachedRoomsTimeout = cachedRoomsTimeout // AGENT-PLATFORM (1.0.5)
        self.signOutAnswerTimeout = signOutAnswerTimeout // AGENT-PLATFORM (1.0.5)
        
        #warning("We shouldn't call appSettings.userSettings(for:), they must only come from a user session.")
        let datedUserIDs = userSessionStore.userIDs
            .map { (userID: $0, lastSelectedDate: appSettings.userSettings(for: $0).account.lastSelectedDate) }
        let userIDs = datedUserIDs
            .sorted { lhs, rhs in
                switch (lhs.lastSelectedDate, rhs.lastSelectedDate) {
                case let (lhsDate?, rhsDate?) where lhsDate != rhsDate: lhsDate > rhsDate
                case (.some, .none): true
                case (.none, .some): false
                default: lhs.userID < rhs.userID
                }
            }
            .map(\.userID)
        accounts = OrderedDictionary(uniqueKeysWithValues: userIDs.map { ($0, UserSessionProtocol?.none) })
        // AGENT-PLATFORM (1.0.4): before any restore, the Recents table 1.0.3 kept is given to the account that wrote it.
        callKitRoomRouting.assignUnownedEntries(toWriter: Self.accountLiveBeforeAccounts(datedUserIDs))
        contactMatchFiles.retainOnly(userIDs: userIDs) // AGENT-PLATFORM (1.0.5, Brief 0088): what a sign-out cut short left.
        
        authErrorsCancellable = sessionsSubject
            .map { userSessions in
                Publishers.MergeMany(userSessions.map { userSession in
                    userSession.callbacks.map { callback in
                        switch callback {
                        case .didReceiveAuthError: userSession
                        }
                    }
                })
            }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] userSession in
                guard let self else { return }
                
                Task {
                    let userID = userSession.clientProxy.userID
                    // Load the account details before deleting the cache.
                    let details = await UserSessionDetails(remoteLogoutClientProxy: userSession.clientProxy)
                    // AGENT-PLATFORM (1.0.5, Q9 review): the person's own deletion or sign-out ends the session on the
                    // server before the app removes the account; its auth error is that removal, not a remote logout.
                    let isExpected = self.expectedRemovals.contains(userID)
                    if isExpected {
                        MXLog.info("Auth error during an asked-for removal of \(userID).")
                    }
                    await self.logout(userID: userID, error: isExpected ? nil : .remoteLogout(details))
                }
            }
    }
    
    func session(for userID: String) -> UserSessionProtocol? {
        accounts[userID] ?? nil
    }
    
    // MARK: - Lifecycle
    
    func restoreSessions() async {
        let previousRestorationTask = restorationTask
        let restorationTask = Task {
            // A previous restoration may still be building a client, which mustn't share a store with a new one.
            await previousRestorationTask?.value
            await restoreAccounts()
        }
        self.restorationTask = restorationTask
        
        await restorationTask.value
    }
    
    func clearCaches(userID: String) async {
        guard let userSession = session(for: userID) else { return }
        
        // AGENT-PLATFORM (Brief 0067): upstream hangs up its Element Call here; Spiral's CallKit call has no per-account service.
        // AGENT-PLATFORM (1.0.4): restoring replaces the session.
        userSession.presenceObserverService?.stop()
        userSession.presenceLane.close()
        userSession.contacts?.clearCache() // AGENT-PLATFORM (1.0.5, Brief 0088)
        userSession.callHistory?.end() // AGENT-PLATFORM (1.0.5)
        userSession.owedAssistantRemovals?.close() // AGENT-PLATFORM (1.0.5): the new session carries on.
        await userSession.clientProxy.pauseServices()
        clearedUserIDs.insert(userID) // Marked before clearing, so it is ready to restore after clearing is done.
        await userSession.clientProxy.clearCaches()
        await restoreSessions()
    }
    
    private func restoreAccounts() async {
        // AGENT-PLATFORM (1.0.4, multi-account Q9): no one-live-account guard (upstream's, behind its developer flag):
        // multi-account is the only path, so every stored account is restored.
        for userID in accounts.keys where session(for: userID) == nil || clearedUserIDs.contains(userID) {
            // Skip any account that was removed while restoring those before it.
            guard accounts.keys.contains(userID), let userSession = await restoreUserSession(userID: userID) else { continue }
            
            await userSessionMigrator.migrate(userSession)
            if activeSession == nil, waitsForCachedRooms() { // AGENT-PLATFORM (1.0.5)
                await waitForCachedRooms(of: userSession)
            }
            // The account may have been removed while it was restoring.
            guard accounts.keys.contains(userID) else { continue }
            
            add(userSession)
            reportAwayIfNotShown(userSession) // AGENT-PLATFORM (1.0.4, multi-account iOS-6)
            callbacksSubject.send(.didRestoreSession(userID: userID))
            
            if areServicesRunning {
                await resumeServices(of: userSession) // AGENT-PLATFORM (1.0.4, multi-account iOS-6): after its away.
            }
            
            // Lets the work queued for this session (e.g. its first sync) start before the next account's restore.
            await Task.yield()
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): the chats' first page from the store comes some 60 ms after the session. An account shown
    /// before it draws its tabs without rooms, and the main thread is busy with that for longer than the page takes, so
    /// the rooms came only with a second drawing. The launch logo covers the wait. Nothing to wait for without a cache;
    /// a reading that finds no room to show (only spaces, say) ends the wait too.
    private func waitForCachedRooms(of userSession: UserSessionProtocol) async {
        let roomSummaryProvider = userSession.clientProxy.roomSummaryProvider
        guard let count = roomSummaryProvider.statePublisher.value.totalNumberOfRooms, count > 0 else { return }
        _ = await roomSummaryProvider.waitForFirstReading(atMost: cachedRoomsTimeout)
    }
    
    func userSession(for client: ClientProtocol, sessionDirectories: SessionDirectories, passphrase: Data) async -> Result<UserSessionProtocol, UserSessionStoreError> {
        await userSessionStore.userSession(for: client, sessionDirectories: sessionDirectories, passphrase: passphrase)
    }
    
    func addNewSession(_ userSession: UserSessionProtocol) {
        add(userSession)
        
        if areServicesRunning {
            if userSession.clientProxy.userID == activeSession?.clientProxy.userID {
                signposter.startTransaction(.upToDateRoomList)
                setupLoadingStateSubscription() // Ensure the signpost's transaction can be finished.
            }
            Task { await userSession.clientProxy.resumeServices() }
        }
    }
    
    func addSessionBehind(_ userSession: UserSessionProtocol, keepingInFront userIDInFront: String?) {
        let userID = userSession.clientProxy.userID
        // Behind the account in front, it isn't stamped as selected, so it stays behind it at the next launch too.
        add(userSession, isSelected: userIDInFront == nil)
        if let userIDInFront, userIDInFront != userID, let sessionInFront = session(for: userIDInFront) {
            if sessionInFront.userSettings.account.lastSelectedDate == nil {
                sessionInFront.userSettings.account.lastSelectedDate = .now // Ahead of the undated one at the next launch.
            }
            // Back in front, as it was: not a selection, so its date and `didSelectAccount` are left alone.
            var accounts = accounts
            accounts.removeValue(forKey: userIDInFront)
            accounts.updateValue(sessionInFront, forKey: userIDInFront, insertingAt: 0)
            self.accounts = accounts
            Task { await userSession.clientProxy.loadUserProfileIfNeeded() } // As `add` does for an account not shown.
        }
        // Not shown yet: away (offline when not sharing) through its lane before its first sync, as a restored account.
        let lane = userSession.presenceLane
        lane.sendAway(PresenceService.awayPresence(sharePresence: userSession.userSettings.account.sharePresence))
        awaysBeforeFirstSync[userID] = Task { await lane.waitForQueuedSends() }
        if areServicesRunning {
            Task { await resumeServices(of: userSession) }
        }
    }
    
    func reserveSignIn(userID: String) -> Bool {
        guard !accounts.keys.contains(userID), !signInsInProgress.contains(userID) else { return false }
        signInsInProgress.insert(userID)
        return true
    }
    
    func releaseSignIn(userID: String) {
        signInsInProgress.remove(userID)
    }
    
    func discardSignIn(_ userSession: UserSessionProtocol) async {
        let userID = userSession.clientProxy.userID
        // Held until its credentials are gone, so a new sign-in of the account can't store its own meanwhile.
        defer { signInsInProgress.remove(userID) }
        guard !accounts.keys.contains(userID) else { return } // Registered after all: it is the account's session.
        MXLog.warning("Discarding a sign-in of \(userID) that nothing registered.")
        // Out of the server first, while its stores are still there: the store's logout deletes the client's open
        // stores, which its logout may still use (a token refresh, the store lock). Killed in between, the stored token
        // is a revoked one, which the next launch's restore drops.
        await userSession.clientProxy.logout()
        guard !accounts.keys.contains(userID) else { return } // Registered meanwhile: its credentials are the account's.
        userSessionStore.logout(userID: userID)
    }
    
    func selectAccount(userID: String, animated: Bool) {
        guard let userSession = session(for: userID) else {
            fatalError("Tried to select \(userID), which doesn't have a live session.")
        }
        
        userSession.userSettings.account.lastSelectedDate = .now
        
        guard userID != activeSession?.clientProxy.userID else { return }
        
        // Reordered on a copy so the sessions are only published once.
        var accounts = accounts
        accounts.removeValue(forKey: userID)
        accounts.updateValue(userSession, forKey: userID, insertingAt: 0)
        self.accounts = accounts
        
        callbacksSubject.send(.didSelectAccount(userID: userID, animated: animated))
    }
    
    func logout(userID: String) async {
        expectedRemovals.insert(userID) // AGENT-PLATFORM (1.0.5, Q9 review)
        await logout(userID: userID, error: nil)
        expectedRemovals.remove(userID) // Also when there was no live session to log out.
    }
    
    func signOut(userID: String, leavesAnyway: @escaping @MainActor @Sendable () async -> Bool) async {
        guard let userSession = session(for: userID), signOutsBeingAsked.insert(userID).inserted else {
            MXLog.error("Not signing out \(userID): it has no live session, or its sign-out is being asked about.")
            return
        }
        defer { signOutsBeingAsked.remove(userID) }
        
        // Before anything stops, so a person who stays loses nothing. It also refreshes an expired token, which the
        // server's sign-out needs. A session the server ends meanwhile goes as asked for.
        expectedRemovals.insert(userID)
        let isServerReachable = await userSession.clientProxy.canReachServer(atMost: signOutAnswerTimeout)
        // Nothing to ask once something else removes it, or has.
        if !isServerReachable, logoutTasks[userID] == nil, session(for: userID) != nil {
            MXLog.info("The server can't be told that \(userID) signs out, asking.")
            expectedRemovals.remove(userID) // Not decided: a session the server ends now is told as any.
            guard await leavesAnyway() else { return }
        }
        await logout(userID: userID)
    }
    
    func setRemovalExpected(_ expected: Bool, userID: String) {
        if expected {
            expectedRemovals.insert(userID)
        } else {
            expectedRemovals.remove(userID)
        }
    }
    
    private func logout(userID: String, error: UserSessionManagerError?) async {
        guard let userSession = session(for: userID) else {
            MXLog.error("Tried to log out \(userID), which doesn't have a live session.")
            return
        }
        
        // Wait for a teardown that's already in progress, so callers only continue once the account is gone.
        if let logoutTask = logoutTasks[userID] {
            await logoutTask.value
            return
        }
        
        let logoutTask = Task {
            // AGENT-PLATFORM (1.0.3): the flow showing the account stops first (its call, platform sync and presence),
            // before the token is revoked and the data removed, as the app coordinator did. A logout the user asked for
            // has already stopped it; a remote or forced one hasn't. Sent inside the task, so a caller that reacts by
            // logging out too waits for this teardown instead of starting another.
            // AGENT-PLATFORM (1.0.4 R1, review N2): the platform sync ends from the teardown's first step, so a failed
            // request's restart (the Spiral account's deletion) arriving before the logout opens no stream.
            userSession.platformSync?.end()
            // AGENT-PLATFORM (1.0.5, Brief 0088): before anything is waited for, a refused token's sign-out included.
            userSession.contacts?.signOut()
            userSession.callHistory?.end() // AGENT-PLATFORM (1.0.5): who called whom goes at once too.
            userSession.owedAssistantRemovals?.signOut() // AGENT-PLATFORM (1.0.5): nothing is owed past a sign-out.
            // AGENT-PLATFORM (1.0.4, spiral.25): a post's writes on the way, and their resends, end with the session.
            SpiralAppPostWriteOwners.shared.signedOut(userID: userID)
            callbacksSubject.send(.willRemoveAccount(userID: userID))
            // AGENT-PLATFORM (1.0.4): its flow only paused the presence poll, shown or not; the session ends here, and
            // an away still waiting would go out with a token about to be revoked, or already.
            userSession.presenceObserverService?.stop()
            // AGENT-PLATFORM (1.0.4): a logout the user or a forgotten PIN asked for still has a live token.
            if !(error?.isRemoteLogout ?? false) {
                // AGENT-PLATFORM (1.0.4, multi-account iOS-6): others saw the account online until Synapse timed it
                // out, about 50 s, as the next account took over.
                await reportOffline(userSession)
                userSession.presenceLane.close()
                await beforeRevokingToken()
            } else {
                userSession.presenceLane.close()
            }
            // AGENT-PLATFORM (Brief 0067): upstream hangs up its Element Call here; Spiral's calls are CallKit + native
            // MatrixRTC, whose call the user session flow's stop tears down.
            await userSession.clientProxy.pauseServices()
            // AGENT-PLATFORM (Brief 0073): an invitation never outlives the session it was accepted into.
            appSettings.pendingInvite = nil
            
            // Delete the pusher and stop the live location shares while the session can still reach the server.
            await userSession.notificationService.tearDown()
            await userSession.liveLocationService.stopAllLiveLocations()
            
            await userSession.clientProxy.logout()
            
            // Remove the user, clearing user data.
            remove(userID: userID)
            
            callbacksSubject.send(.didRemoveAccount(userID: userID, error: error))
        }
        
        logoutTasks[userID] = logoutTask
        await logoutTask.value
        logoutTasks[userID] = nil
    }
    
    func logoutAll() async {
        await restorationTask?.value // Wait for all accounts to finish restoration first.
        
        // Reversed so the active session's flow remains as the main window's content
        // during the process, only being replaced by authentication at the very end.
        for userID in userIDs.reversed() {
            if session(for: userID) != nil {
                await logout(userID: userID)
            } else {
                // Very unlikely to happen in practice.
                remove(userID: userID) // Without a live session just make sure the account's local data is deleted.
                callbacksSubject.send(.didRemoveAccount(userID: userID, error: nil))
            }
        }
    }
    
    /// Deletes an account's credentials and data, and forgets its session.
    /// AGENT-PLATFORM (1.0.4): internal, for `UserSessionManagerTests`.
    func remove(userID: String) {
        guard accounts.keys.contains(userID) else {
            MXLog.error("Tried to remove \(userID), which isn't signed in.")
            return
        }
        
        userSessionStore.logout(userID: userID)
        clearedUserIDs.remove(userID)
        expectedRemovals.remove(userID) // AGENT-PLATFORM (1.0.5, Q9 review)
        awaysBeforeFirstSync[userID] = nil // AGENT-PLATFORM (1.0.4, multi-account iOS-6)
        sessionChangeCancellables[userID] = nil
        accounts.removeValue(forKey: userID)
        notificationManager.remove(userID: userID)
        liveLocationManager.remove(userID: userID)
        // AGENT-PLATFORM (Brief 0067; 1.0.4): the account's CallKit Recents routing goes with it (audit W6-5-6), other
        // accounts keep theirs.
        callKitRoomRouting.clear(userID: userID)
        spiralAppPrivateStore.removeState(of: userID) // AGENT-PLATFORM (1.0.4)
        contactMatchFiles.remove(userID: userID) // AGENT-PLATFORM (1.0.5, Brief 0088): also of an account without a live session.
    }
    
    func reset() {
        let removedUserIDs = userIDs
        for userID in removedUserIDs {
            notificationManager.remove(userID: userID)
            liveLocationManager.remove(userID: userID)
        }
        sessionsSubject.value.forEach { $0.contacts?.signOut() } // AGENT-PLATFORM (1.0.5, Brief 0088)
        sessionsSubject.value.forEach { $0.callHistory?.end() } // AGENT-PLATFORM (1.0.5)
        sessionsSubject.value.forEach { $0.owedAssistantRemovals?.signOut() } // AGENT-PLATFORM (1.0.5)
        contactMatchFiles.removeAll()
        spiralAppPrivateStore.removeAllState(of: removedUserIDs) // AGENT-PLATFORM (1.0.4): also of accounts no longer listed.
        userSessionStore.reset()
        callKitRoomRouting.clearAll() // AGENT-PLATFORM (1.0.4): every account's Recents routing goes with them.
        clearedUserIDs.removeAll()
        sessionChangeCancellables.removeAll()
        awaysBeforeFirstSync.removeAll() // AGENT-PLATFORM (1.0.4, multi-account iOS-6)
        accounts.removeAll()
    }
    
    // MARK: - Services
    
    var isSearchBackfillRunning: Bool {
        sessionsSubject.value.contains { $0.clientProxy.isSearchBackfillRunning }
    }
    
    func resumeServices() async {
        areServicesRunning = true
        
        guard activeSession != nil else { return }
        
        signposter.startTransaction(.upToDateRoomList)
        for userSession in sessionsSubject.value {
            await resumeServices(of: userSession) // AGENT-PLATFORM (1.0.4, multi-account iOS-6)
        }
        
        setupLoadingStateSubscription()
    }
    
    func pauseServices() async {
        areServicesRunning = false
        loadingStateCancellable = nil
        for userSession in sessionsSubject.value {
            await userSession.clientProxy.pauseServices()
        }
    }
    
    func configurePresence(_ presence: ClientProxyPresence, sendImmediately: Bool) async {
        for userSession in sessionsSubject.value {
            _ = await userSession.clientProxy.configurePresence(presence, sendImmediately: sendImmediately)
        }
    }
    
    func startSearchBackfill(strategy: SearchBackfillStrategy) {
        sessionsSubject.value.forEach { $0.clientProxy.startSearchBackfill(strategy: strategy) }
    }
    
    func stopSearchBackfill() {
        sessionsSubject.value.forEach { $0.clientProxy.stopSearchBackfill() }
    }
    
    // MARK: - Private
    
    private func setupLoadingStateSubscription() {
        guard loadingStateCancellable == nil else { return }
        
        // Follows the active session, so swapping accounts or clearing the cache observes the new client.
        // TODO: Cancel the in-flight transaction when the active account changes, rather than letting the new account finish it.
        loadingStateCancellable = sessionsSubject
            .compactMap { $0.first?.clientProxy }
            .removeDuplicates { $0 === $1 }
            .map { $0.loadingStatePublisher.dropFirst().removeDuplicates() }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard case .notLoading = state else { return }
                self?.signposter.finishTransaction(.upToDateRoomList)
            }
    }
    
    /// AGENT-PLATFORM (1.0.4): the account 1.0.3 had live, which wrote its one Recents table. 1.0.3 restored accounts
    /// most recently selected first and made only the first live, so it is the only account, or the one with the latest
    /// `lastSelectedDate` when no other shares it. `nil` when that can't be told: no dates, a tie, or no account.
    static func accountLiveBeforeAccounts(_ accounts: [(userID: String, lastSelectedDate: Date?)]) -> String? {
        if accounts.count == 1 { return accounts[0].userID }
        let dated = accounts.compactMap { account in account.lastSelectedDate.map { (userID: account.userID, date: $0) } }
        guard let latest = dated.max(by: { $0.date < $1.date }),
              dated.count(where: { $0.date == latest.date }) == 1 else { return nil }
        return latest.userID
    }
    
    /// Restores an account's session, removing the account when that fails (the store deletes its data).
    private func restoreUserSession(userID: String) async -> UserSessionProtocol? {
        switch await userSessionStore.restoreUserSession(userID: userID) {
        case .success(let userSession):
            return userSession
        case .failure(let error):
            MXLog.error("Failed restoring \(userID): \(error)")
            clearedUserIDs.remove(userID)
            sessionChangeCancellables[userID] = nil
            accounts.removeValue(forKey: userID)
            notificationManager.remove(userID: userID)
            liveLocationManager.remove(userID: userID)
            // AGENT-PLATFORM (1.0.4): its Recents routing goes with it, and the table 1.0.3 kept when it wrote it: the
            // store deleted its token, so it never restores to adopt it, and no other account may.
            callKitRoomRouting.clear(userID: userID)
            spiralAppPrivateStore.removeState(of: userID) // AGENT-PLATFORM (1.0.4): the store deleted the rest of its data.
            contactMatchFiles.remove(userID: userID) // AGENT-PLATFORM (1.0.5, Brief 0088)
            callbacksSubject.send(.didRemoveAccount(userID: userID, error: .failedRestoringSession))
            return nil
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-6): an account restored behind the shown one has no flow, so nothing has
    /// set its presence, and every sync of the SDK says online (its default) for as long as the account syncs: others
    /// saw it online while the person looked at another account. It reports what an account switched away from
    /// reports (away, or offline when not sharing), through its own lane, before its restore is announced: if it's
    /// shown next, its flow's online drops the away or follows it, never the other way round. Its sync starts once the
    /// away went out (`resumeServices(of:)`), so the first sync doesn't say online either. The shown account's flow
    /// reports for it.
    private func reportAwayIfNotShown(_ userSession: UserSessionProtocol) {
        let userID = userSession.clientProxy.userID
        guard userID != activeSession?.clientProxy.userID else { return }
        let lane = userSession.presenceLane
        lane.sendAway(PresenceService.awayPresence(sharePresence: userSession.userSettings.account.sharePresence))
        awaysBeforeFirstSync[userID] = Task { await lane.waitForQueuedSends() }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-6): resumes an account's services, after the away it was restored with
    /// went out, or `presenceSendTimeout` passed. `restoreAccounts` awaits this in its loop, so on a slow or dead network
    /// each hidden account restored with services running holds back the accounts after it by up to `presenceSendTimeout`.
    private func resumeServices(of userSession: UserSessionProtocol) async {
        let userID = userSession.clientProxy.userID
        if let away = awaysBeforeFirstSync.removeValue(forKey: userID), await !Self.wait(for: away, atMost: presenceSendTimeout) {
            MXLog.error("The away of \(userID) is taking too long, syncing without waiting for it.")
        }
        await userSession.clientProxy.resumeServices()
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-6): a sign-out reports the account offline through its lane, after what
    /// is queued and in place of an away still waiting, for at most `presenceSendTimeout`: never a hung sign-out.
    private func reportOffline(_ userSession: UserSessionProtocol) async {
        let lane = userSession.presenceLane
        if await !Self.wait(for: Task { await lane.send(.offline) }, atMost: presenceSendTimeout) {
            MXLog.error("Reporting \(userSession.clientProxy.userID) offline is taking too long, signing out without waiting.")
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-6): waits for `task` for at most `timeout`, returning whether it finished.
    /// The task carries on.
    static func wait(for task: Task<Void, Never>, atMost timeout: Duration) async -> Bool {
        let (outcomes, continuation) = AsyncStream<Bool>.makeStream()
        Task {
            await task.value
            continuation.yield(true)
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            continuation.yield(false)
        }
        var didFinish = false
        for await outcome in outcomes {
            didFinish = outcome
            break
        }
        continuation.finish()
        timer.cancel()
        return didFinish
    }
    
    /// Registers a session that's ready to be used, replacing any previous session for its account.
    /// A new account becomes the active one, a known account keeps its place.
    /// AGENT-PLATFORM (1.0.4, lane U): `isSelected` false for an account added behind the shown one (`addSessionBehind`).
    private func add(_ userSession: UserSessionProtocol, isSelected: Bool = true) {
        let userID = userSession.clientProxy.userID
        signInsInProgress.remove(userID) // AGENT-PLATFORM (1.0.4, lane U): registered, so its reservation ends.
        clearedUserIDs.remove(userID)
        spiralAppPrivateStore.allowState(of: userID) // AGENT-PLATFORM (1.0.4): signed in again after a sign-out.
        
        if accounts.keys.contains(userID) {
            accounts[userID] = userSession
        } else {
            if isSelected { // AGENT-PLATFORM (1.0.4, lane U)
                userSession.userSettings.account.lastSelectedDate = .now
            }
            userSessionMigrator.markAsMigrated(userSession)
            accounts.updateValue(userSession, forKey: userID, insertingAt: 0)
        }
        
        notificationManager.add(userSession.notificationService)
        liveLocationManager.add(userSession.liveLocationService)
        
        sessionChangeCancellables[userID] = userSession.clientProxy.userProfilePublisher.removeDuplicates()
            .combineLatest(userSession.notificationService.badgeCountPublisher.removeDuplicates())
            .dropFirst()
            .sink { [sessionsSubject] _ in sessionsSubject.send(sessionsSubject.value) }
        
        // The home screen loads the active account's profile once its room list has loaded. Other accounts
        // only get their names from servers that sync profiles, so theirs are loaded here.
        if userID != activeSession?.clientProxy.userID {
            // TODO: Retry when this fails (e.g. offline at launch), otherwise the account only shows its ID until relaunch.
            Task { await userSession.clientProxy.loadUserProfileIfNeeded() }
        }
    }
}
