//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AgentPlatformClient
import Foundation
import MatrixRustSDK

class UserSessionStore: UserSessionStoreProtocol {
    private let keychainController: KeychainControllerProtocol
    private let clientFactory: ClientFactoryProtocol
    private let appSettings: AppSettings
    private let analyticsService: AnalyticsServiceProtocol
    private let appHooks: AppHooks
    private let networkMonitor: NetworkMonitorProtocol
    private let isOnHold: () -> Bool // AGENT-PLATFORM (1.0.5)
    private let targetContext: Target.Context
    
    /// All the user IDs managed by the store.
    var userIDs: [String] {
        keychainController.restorationTokens().map(\.userID)
    }
    
    var clientSessionDelegate: ClientSessionDelegate {
        keychainController
    }
    
    init(keychainController: KeychainControllerProtocol,
         clientFactory: ClientFactoryProtocol = ClientFactory(),
         appSettings: AppSettings,
         analyticsService: AnalyticsServiceProtocol,
         appHooks: AppHooks,
         networkMonitor: NetworkMonitorProtocol,
         targetContext: Target.Context,
         isOnHold: @escaping () -> Bool = { false }) { // AGENT-PLATFORM (1.0.5): while it is, no account syncs or is on the pushes.
        self.keychainController = keychainController
        self.clientFactory = clientFactory
        self.appSettings = appSettings
        self.analyticsService = analyticsService
        self.appHooks = appHooks
        self.networkMonitor = networkMonitor
        self.targetContext = targetContext
        self.isOnHold = isOnHold // AGENT-PLATFORM (1.0.5)
        // AGENT-PLATFORM (1.0.4): built once at launch, before any session is restored or account settings are made.
        appSettings.removeResetMarks(keepingSignedIn: keychainController.restorationTokens().map(\.userID))
    }
    
    /// Deletes all data stored in the shared container and keychain
    func reset() {
        MXLog.warning("Resetting the UserSessionStore. All accounts will be affected.")
        try? FileManager.default.removeItem(at: .sessionsBaseDirectory)
        keychainController.removeAllRestorationTokens()
        keychainController.removeAllSpiralPushSecrets() // AGENT-PLATFORM (1.0.4)
    }
    
    func restoreUserSession(userID: String) async -> Result<UserSessionProtocol, UserSessionStoreError> {
        guard let credentials = keychainController.restorationTokens().first(where: { $0.userID == userID }) else {
            return .failure(.unknownAccount)
        }
        
        let userSettings = configuredUserSettings(for: credentials)
        
        switch await restorePreviousLogin(credentials, userSettings: userSettings) {
        case .success(let clientProxy):
            return await .success(buildUserSessionWithClient(clientProxy, userSettings: userSettings))
        case .failure(let error):
            MXLog.error("Failed restoring login with error: \(error)")
            
            // On any restoration failure reset the token and restart
            userSettings.account.reset()
            keychainController.removeRestorationTokenForUsername(credentials.userID)
            keychainController.removeSpiralPushSecret(forUserID: credentials.userID) // AGENT-PLATFORM (1.0.4)
            // AGENT-PLATFORM (decision 96): a directory that won't delete must not crash the launch;
            // `delete()` logs the error and the user reaches sign-in, as `logout(userSession:)` does.
            try? credentials.restorationToken.sessionDirectories.delete()
            
            return .failure(error)
        }
    }
    
    func userSession(for client: ClientProtocol, sessionDirectories: SessionDirectories, passphrase: Data) async -> Result<UserSessionProtocol, UserSessionStoreError> {
        do {
            let userID = try client.userId()
            let userSettings = appHooks.userSessionHook.configure(appSettings.userSettings(for: userID), forHomeserver: client.homeserver())
            let clientProxy = try await setupProxyForClient(client, userSettings: userSettings)
            // AGENT-PLATFORM (1.0.3): read after the setup, not before it. A refresh while the proxy is set up finds no
            // stored token and isn't saved (`KeychainController.saveSessionInKeychain`), so a pair read earlier would be
            // the rotated-out one, and the next refresh would sign the person out.
            let session = try client.session()
            
            keychainController.setRestorationToken(RestorationToken(session: session,
                                                                    sessionDirectories: sessionDirectories,
                                                                    passphrase: passphrase,
                                                                    pusherNotificationClientIdentifier: clientProxy.pusherNotificationClientIdentifier),
                                                   forUsername: userID)
            
            MXLog.info("Set up session for user \(userID) at: \(sessionDirectories)")
            
            return await .success(buildUserSessionWithClient(clientProxy, userSettings: userSettings))
        } catch {
            MXLog.error("Failed creating user session with error: \(error)")
            return .failure(.failedSettingUpSession)
        }
    }
    
    func logout(userID: String) {
        let credentials = keychainController.restorationTokens().first { $0.userID == userID }
        keychainController.removeRestorationTokenForUsername(userID)
        // AGENT-PLATFORM (1.0.4): its pushes still on their way no longer match it, and are dropped by the extension.
        keychainController.removeSpiralPushSecret(forUserID: userID)
        
        if let credentials {
            configuredUserSettings(for: credentials).account.reset()
            try? credentials.restorationToken.sessionDirectories.delete()
        }
    }
    
    // MARK: - Private
    
    /// The account's settings, with the hooks for its homeserver applied.
    private func configuredUserSettings(for credentials: KeychainCredentials) -> UserSettings {
        appHooks.userSessionHook.configure(appSettings.userSettings(for: credentials.userID),
                                           forHomeserver: credentials.restorationToken.session.homeserverUrl)
    }
    
    private func buildUserSessionWithClient(_ clientProxy: ClientProxyProtocol, userSettings: UserSettings) async -> UserSessionProtocol {
        let mediaProvider = MediaProvider(mediaLoader: clientProxy.mediaLoader,
                                          imageCache: .onlyInMemory,
                                          homeserverReachabilityPublisher: clientProxy.homeserverReachabilityPublisher)
        
        let voiceMessageMediaManager = VoiceMessageMediaManager(mediaProvider: mediaProvider)
        
        let liveLocationService = LiveLocationService(clientProxy: clientProxy, userSettings: userSettings)
        
        // AGENT-PLATFORM: build the typed REST client + service for
        // `/api/v1/*`. Failure here is non-blocking — login still
        // succeeds, the `agentPlatformService` field on UserSession
        // is just nil and dependent UI degrades gracefully.
        let agentPlatformService = await buildAgentPlatformService(clientProxy: clientProxy, accountSettings: userSettings.account)

        // AGENT-PLATFORM (Brief 0043): the Spiral push registry rides on the pusher; 1.0.4: with the account's secret,
        // read at each registration. A read that fails registers nothing that time and counts as a failure the
        // manager retries; the next account on the platform takes the key meanwhile.
        let notificationService = NotificationService(clientProxy: clientProxy,
                                                      userSettings: userSettings,
                                                      agentPlatformService: agentPlatformService,
                                                      spiralPushSecret: { [keychainController, userID = clientProxy.userID] in
                                                          keychainController.spiralPushSecret(forUserID: userID)
                                                      },
                                                      isOnHold: isOnHold) // AGENT-PLATFORM (1.0.5)
        
        return UserSession(clientProxy: clientProxy,
                           userSettings: userSettings,
                           userHooks: appHooks.userSessionHook.makeUserHooks(for: clientProxy),
                           mediaProvider: mediaProvider,
                           voiceMessageMediaManager: voiceMessageMediaManager,
                           liveLocationService: liveLocationService,
                           notificationService: notificationService,
                           agentPlatformService: agentPlatformService,
                           agentPlatformBaseURL: appSettings.agentPlatformBaseURL(forUserID: clientProxy.userID),
                           isSessionRegistered: { [keychainController, userID = clientProxy.userID] in
                               keychainController.restorationTokens().contains { $0.userID == userID }
                           },
                           // AGENT-PLATFORM (Brief 0072, ADR-0083, ADR-0084)
                           presenceObserverService: PresenceObserverService(clientProxy: clientProxy),
                           sharePresenceSettingSync: SharePresenceSettingSync(clientProxy: clientProxy,
                                                                              accountSettings: userSettings.account),
                           // AGENT-PLATFORM (decision 98)
                           ownerBlocksSync: agentPlatformService.map { OwnerBlocksSync(clientProxy: clientProxy, agentPlatformService: $0) })
    }

    // AGENT-PLATFORM: glue between MatrixRustSDK session storage
    // (the keychain we already own) and the typed REST client from
    // `libraries/agentplatform-client/`. Runs on `@MainActor` because
    // `AgentPlatformService` is `@MainActor`-isolated to keep
    // ViewModel call sites lock-free.
    @MainActor
    private func buildAgentPlatformService(clientProxy: ClientProxyProtocol, accountSettings: AccountSettings) -> AgentPlatformServiceProtocol? {
        do {
            let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy,
                                             keychainController: keychainController)
            // AGENT-PLATFORM (1.0.4): the account's own platform, as the extension reads it.
            let serverURL = appSettings.agentPlatformBaseURL(forUserID: clientProxy.userID)
            let client = try AgentPlatformClient(serverURL: serverURL,
                                                 authProvider: bridge)
            MXLog.info("AgentPlatform: REST client constructed against \(serverURL)")
            // AGENT-PLATFORM: feed (Brief 0082) — the feed keeps its first page in the session's cache directory, deleted at sign-out.
            let feedCacheDirectory = keychainController.restorationTokens().first { $0.userID == clientProxy.userID }?.restorationToken.sessionDirectories.cacheDirectory
            // AGENT-PLATFORM (1.0.4): the feed keeps whether it is on in the account's settings, for Notifications' first frame.
            return AgentPlatformService(client: client, feedCacheDirectory: feedCacheDirectory, feedAccountSettings: accountSettings)
        } catch {
            MXLog.error("AgentPlatform: failed to build REST client: \(error)")
            return nil
        }
    }

    private func restorePreviousLogin(_ credentials: KeychainCredentials, userSettings: UserSettings) async -> Result<ClientProxyProtocol, UserSessionStoreError> {
        guard credentials.restorationToken.sessionDirectories.isNonTransientUserDataValid() else {
            MXLog.error("Failed restoring login, missing non-transient user data")
            return .failure(.failedRestoringLogin)
        }
        
        // AGENT-PLATFORM (Brief 0083 L1b): no remoteSettingsHook cache to load or update.
        do {
            let client = try await clientFactory.makeAppClient(credentials: credentials,
                                                               clientSessionDelegate: keychainController,
                                                               appSettings: appSettings,
                                                               appHooks: appHooks)
            
            MXLog.info("Set up session for user \(credentials.userID) at: \(credentials.restorationToken.sessionDirectories)")
            
            // AGENT-PLATFORM (Brief 0083 L1b): no remoteSettingsHook cache to update, only the target's context.
            targetContext.update()
            
            return try await .success(setupProxyForClient(client, userSettings: userSettings))
        } catch UserSessionStoreError.failedSettingUpClientProxy(let error) {
            // If this has failed, there is likely something wrong with the creation of the sync service
            // There is nothing we can do, but at the same time we don't want the user to the get logged out
            // So it's better to crash here and let the app restart
            fatalError("Failed setting up the client proxy with error: \(error)")
        } catch {
            MXLog.error("Failed restoring login with error: \(error)")
            return .failure(.failedRestoringLogin)
        }
    }
    
    private func setupProxyForClient(_ client: ClientProtocol, userSettings: UserSettings) async throws -> ClientProxyProtocol {
        do {
            return try await ClientProxy(client: client,
                                         networkMonitor: networkMonitor,
                                         userSettings: userSettings,
                                         analyticsService: analyticsService,
                                         isOnHold: isOnHold) // AGENT-PLATFORM (1.0.5)
        } catch {
            throw UserSessionStoreError.failedSettingUpClientProxy(error)
        }
    }
}
