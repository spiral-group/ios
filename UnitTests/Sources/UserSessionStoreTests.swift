//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct UserSessionStoreTests {
    let keychainController = KeychainControllerMock(.init())
    let clientFactory = ClientFactoryMock(.init())
    let appSettings = AppSettings.volatile()
    let store: UserSessionStore
    
    init() {
        store = UserSessionStore(keychainController: keychainController,
                                 clientFactory: clientFactory,
                                 appSettings: appSettings,
                                 analyticsService: AnalyticsServiceMock(.init()),
                                 appHooks: AppHooks(),
                                 networkMonitor: NetworkMonitorMock(.init()),
                                 targetContext: .mock)
    }
    
    // MARK: - Accessors
    
    @Test("The store has sessions once credentials are stored")
    func hasSessions() {
        #expect(!store.hasSessions)
        
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init())]
        #expect(store.hasSessions)
    }
    
    @Test("The user IDs come from the stored credentials")
    func userIDs() {
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init(), userID: "@alice:matrix.org"),
                                                           makeCredentials(sessionDirectories: .init(), userID: "@bob:matrix.org")]
        #expect(store.userIDs == ["@alice:matrix.org", "@bob:matrix.org"])
    }
    
    // MARK: - Restoration
    
    @Test("Restoring an account without credentials fails")
    func restoreUnknownAccount() async {
        guard case .failure(.unknownAccount) = await store.restoreUserSession(userID: "@alice:matrix.org") else {
            Issue.record("Restoration should fail when there are no credentials.")
            return
        }
    }
    
    @Test("Restoring without the account's data fails and discards its credentials and settings")
    func restoreWithMissingUserData() async {
        // Given credentials whose session data is no longer on disk.
        let credentials = makeCredentials(sessionDirectories: .init())
        keychainController.restorationTokensReturnValue = [credentials]
        appSettings.userSettings(for: credentials.userID).account.seenInvites = ["!room:matrix.org"]
        
        // When restoring the session.
        guard case .failure(.failedRestoringLogin) = await store.restoreUserSession(userID: credentials.userID) else {
            Issue.record("Restoration should fail when the non-transient user data is missing.")
            return
        }
        
        // Then the credentials and settings should have been discarded.
        #expect(keychainController.removeRestorationTokenForUsernameReceivedInvocations == [credentials.userID])
        #expect(appSettings.userSettings(for: credentials.userID).account.seenInvites.isEmpty)
    }
    
    @Test("Restoring fails and discards the credentials when the client can't be created")
    func restoreWhenClientCreationFails() async throws {
        // Given valid session data but a client factory that fails.
        let sessionDirectories = try makeValidSessionDirectories()
        defer { try? sessionDirectories.delete() }
        let credentials = makeCredentials(sessionDirectories: sessionDirectories)
        keychainController.restorationTokensReturnValue = [credentials]
        clientFactory.makeAppClientCredentialsClientSessionDelegateAppSettingsAppHooksThrowableError = TestError.generic
        
        // When restoring the session.
        guard case .failure(.failedRestoringLogin) = await store.restoreUserSession(userID: credentials.userID) else {
            Issue.record("Restoration should fail when the client can't be created.")
            return
        }
        
        // Then the credentials should have been discarded.
        #expect(keychainController.removeRestorationTokenForUsernameReceivedInvocations == [credentials.userID])
    }
    
    // AGENT-PLATFORM (decision 96): a failed restoration whose data won't delete reaches sign-in.
    @Test
    func restoreFailureWithUndeletableDataStillFails() async throws {
        // Given valid session data that can't be deleted, and a client factory that fails.
        let sessionDirectories = try makeValidSessionDirectories()
        let locked = sessionDirectories.dataDirectory.appending(component: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: locked.appending(component: "file"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path(percentEncoded: false))
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path(percentEncoded: false))
            try? sessionDirectories.delete()
        }
        #expect(throws: (any Error).self) { try sessionDirectories.delete() }
        let credentials = makeCredentials(sessionDirectories: sessionDirectories)
        keychainController.restorationTokensReturnValue = [credentials]
        clientFactory.makeAppClientCredentialsClientSessionDelegateAppSettingsAppHooksThrowableError = TestError.generic
        
        // When restoring the session.
        guard case .failure(.failedRestoringLogin) = await store.restoreUserSession(userID: credentials.userID) else {
            Issue.record("Restoration should fail, not crash, when the session data can't be deleted.")
            return
        }
        
        // Then the credentials should still have been discarded.
        #expect(keychainController.removeRestorationTokenForUsernameReceivedInvocations == [credentials.userID])
    }
    
    @Test("Restoring builds a user session for the account's client")
    func restoreSucceeds() async throws {
        // Given valid session data for Alice, stored after another account.
        let sessionDirectories = try makeValidSessionDirectories()
        defer { try? sessionDirectories.delete() }
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init(), userID: "@bob:matrix.org"),
                                                           makeCredentials(sessionDirectories: sessionDirectories)]
        
        // When restoring Alice's session.
        guard case .success(let userSession) = await store.restoreUserSession(userID: "@alice:matrix.org") else {
            Issue.record("Restoration should succeed.")
            return
        }
        
        // Then a user session should be built for Alice's client.
        #expect(userSession.clientProxy.userID == "@alice:matrix.org")
    }
    
    // MARK: - Session creation
    
    @Test("A user session is built for a new client and its credentials are stored")
    func userSessionForClientSucceeds() async {
        // Given a freshly authenticated client from the SDK.
        let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))
        let sessionDirectories = SessionDirectories()
        
        // When creating a user session for it.
        guard case .success(let userSession) = await store.userSession(for: client, sessionDirectories: sessionDirectories, passphrase: RestorationTokenFixtures.passphrase) else {
            Issue.record("Creating the session should succeed.")
            return
        }
        
        // Then the session should be built and its restoration token persisted.
        #expect(userSession.clientProxy.userID == "@alice:matrix.org")
        #expect(keychainController.setRestorationTokenForUsernameReceivedArguments?.forUsername == "@alice:matrix.org")
        #expect(keychainController.setRestorationTokenForUsernameReceivedArguments?.restorationToken.passphrase == RestorationTokenFixtures.passphrase)
    }
    
    /// AGENT-PLATFORM (1.0.3, NSE keychain review finding 3): a refresh while the client proxy is set up isn't saved
    /// (no token is stored yet), so the token stored after it must carry the refreshed pair, not the one from before.
    @Test
    func userSessionForClientStoresTheSessionRefreshedDuringSetup() async throws {
        let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))
        var refreshed = try #require(client.sessionReturnValue)
        refreshed.accessToken = "refreshed-during-setup"
        refreshed.refreshToken = "rotated"
        let notificationSettings = try #require(client.getNotificationSettingsReturnValue)
        client.getNotificationSettingsClosure = { [client] in
            client.sessionReturnValue = refreshed // The SDK refreshes while the proxy is being set up.
            return notificationSettings
        }
        
        guard case .success = await store.userSession(for: client, sessionDirectories: .init(), passphrase: RestorationTokenFixtures.passphrase) else {
            Issue.record("Creating the session should succeed.")
            return
        }
        
        #expect(keychainController.setRestorationTokenForUsernameReceivedArguments?.restorationToken.session == refreshed)
    }
    
    @Test("Nothing is stored when a new client can't provide its session")
    func userSessionForClientFails() async {
        // Given a freshly authenticated client that fails to provide its session.
        let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))
        client.sessionThrowableError = TestError.generic
        
        // When creating a user session for it.
        guard case .failure(.failedSettingUpSession) = await store.userSession(for: client, sessionDirectories: .init(), passphrase: RestorationTokenFixtures.passphrase) else {
            Issue.record("Creating the session should fail.")
            return
        }
        
        // Then nothing should have been persisted.
        #expect(!keychainController.setRestorationTokenForUsernameCalled)
    }
    
    // MARK: - Logout/Reset
    
    @Test("Logging out deletes the account's credentials and settings")
    func logout() {
        // Given a stored session with some account settings.
        let userID = "@alice:matrix.org"
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init(), userID: userID)]
        appSettings.userSettings(for: userID).account.seenInvites = ["!room:matrix.org"]
        
        // When logging out.
        store.logout(userID: userID)
        
        // Then the stored credentials and settings should be removed.
        #expect(keychainController.removeRestorationTokenForUsernameReceivedInvocations == [userID])
        #expect(appSettings.userSettings(for: userID).account.seenInvites.isEmpty)
    }
    
    // AGENT-PLATFORM (1.0.4): sign-out resets an instance of the account's settings made for it; a session's own
    // instance must see it too, or a read answering afterwards writes the signed-out account's values back.
    @Test("Logging out reaches every instance of the account's settings, and only that account's")
    func logoutReachesEveryInstance() {
        let alice = "@alice:matrix.org", bob = "@bob:matrix.org"
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init(), userID: alice),
                                                           makeCredentials(sessionDirectories: .init(), userID: bob)]
        let aliceSession = appSettings.userSettings(for: alice).account
        let bobSession = appSettings.userSettings(for: bob).account
        
        store.logout(userID: alice)
        
        #expect(aliceSession.isReset)
        #expect(!bobSession.isReset)
        #expect(!appSettings.userSettings(for: alice).account.isReset) // the next sign-in's settings
    }
    
    @Test("The feed's answer after logout isn't kept")
    func feedAnswerAfterLogoutIsNotKept() async {
        let alice = "@alice:matrix.org"
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init(), userID: alice)]
        let aliceSession = appSettings.userSettings(for: alice).account
        aliceSession.feedIsOn = false
        let feedService = FeedServiceMock()
        feedService.notificationSettingsClosure = { [store] in
            store.logout(userID: alice) // signed out while the read is on its way
            return .success(FeedNotificationSettings(likes: .everyone, comments: .everyone, replies: .everyone))
        }
        
        let viewModel = FeedNotificationSettingsViewModel(feedService: feedService, accountSettings: aliceSession,
                                                          userIndicatorController: UserIndicatorControllerMock())
        await viewModel.firstRead?.value
        aliceSession.keepFeedIsOn(true) // Latest's first page, answering after it too
        
        #expect(appSettings.userSettings(for: alice).account.feedIsOn == nil)
    }
    
    @Test("Every logout writes a new reset mark")
    func everyLogoutWritesANewMark() {
        let alice = "@alice:matrix.org"
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init(), userID: alice)]
        store.logout(userID: alice)
        
        let nextSignIn = appSettings.userSettings(for: alice).account
        #expect(!nextSignIn.isReset)
        
        store.logout(userID: alice)
        #expect(nextSignIn.isReset)
    }
    
    @Test("Launch removes what signed-out accounts' logouts left, and keeps a signed-in account's mark")
    func launchRemovesSignedOutAccountsMarks() {
        let defaults = VolatileUserDefaults()
        let appSettings = AppSettings(store: defaults)
        let alice = "@alice:matrix.org", bob = "@bob:[::1]:8448"
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init(), userID: alice),
                                                           makeCredentials(sessionDirectories: .init(), userID: bob)]
        let store = makeStore(appSettings: appSettings)
        store.logout(userID: alice)
        store.logout(userID: bob)
        let bobSession = appSettings.userSettings(for: bob).account // bob signed in again
        let bobsMark = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("account[\(bob)]") }
        
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init(), userID: bob)]
        _ = makeStore(appSettings: appSettings) // the next launch
        
        #expect(!defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("account[\(alice)]") })
        #expect(defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("account[\(bob)]") }.keys == bobsMark.keys)
        #expect(!bobSession.isReset)
    }
    
    @Test("Security's sign-in methods after logout aren't kept")
    func signInMethodsAfterLogoutAreNotKept() async throws {
        let alice = "@alice:matrix.org"
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init(), userID: alice)]
        let userSession = UserSessionMock(.init())
        userSession.userSettings = appSettings.userSettings(for: alice)
        let service = AgentPlatformServiceMock()
        service.fetchSignInMethodsClosure = { [store] in
            store.logout(userID: alice) // signed out while the read is on its way
            return .success(SignInMethods(phrase: false, apple: true, appleAvailable: true))
        }
        userSession.agentPlatformService = service
        
        let viewModel = SecuritySettingsScreenViewModel(userSession: userSession, appSettings: appSettings)
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(service.fetchSignInMethodsCallsCount == 1)
        #expect(appSettings.userSettings(for: alice).account.signInMethods == nil)
        #expect(viewModel.context.viewState.signInMethods == .unknown) // also keeps the screen alive meanwhile
    }
    
    @Test("Resetting deletes every account's credentials")
    func reset() {
        store.reset()
        #expect(keychainController.removeAllRestorationTokensCalled)
    }
    
    // MARK: - Helpers
    
    private enum TestError: Error { case generic }
    
    private func makeStore(appSettings: AppSettings) -> UserSessionStore {
        UserSessionStore(keychainController: keychainController,
                         clientFactory: clientFactory,
                         appSettings: appSettings,
                         analyticsService: AnalyticsServiceMock(.init()),
                         appHooks: AppHooks(),
                         networkMonitor: NetworkMonitorMock(.init()),
                         targetContext: .mock)
    }
    
    private func makeCredentials(sessionDirectories: SessionDirectories, userID: String = "@alice:matrix.org") -> KeychainCredentials {
        let session = Session(accessToken: "accessToken",
                              refreshToken: nil,
                              userId: userID,
                              deviceId: "deviceID",
                              homeserverUrl: "https://matrix.org",
                              oauthData: nil,
                              slidingSyncVersion: .native)
        let restorationToken = RestorationToken(session: session,
                                                sessionDirectories: sessionDirectories,
                                                passphrase: RestorationTokenFixtures.passphrase,
                                                pusherNotificationClientIdentifier: nil)
        return KeychainCredentials(userID: userID, restorationToken: restorationToken)
    }
    
    private func makeValidSessionDirectories() throws -> SessionDirectories {
        let sessionDirectories = SessionDirectories()
        try FileManager.default.createDirectory(at: sessionDirectories.dataDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sessionDirectories.cacheDirectory, withIntermediateDirectories: true)
        sessionDirectories.generateMockData()
        return sessionDirectories
    }
}

// AGENT-PLATFORM (1.0.4 R1, review N1): the session the store builds asks the real liveness before it gives the platform
// sync's stream back after a failed sign-out request: the keychain still holds the account, and no sign-out began.
extension UserSessionStoreTests {
    @Test
    func theSessionsPlatformSyncIsGivenBackOnlyWhileTheSessionIsLive() async throws {
        let (userSession, sdkSync) = try await makeSessionWithAPlatformSync()
        let platformSync = try #require(userSession.platformSync)
        platformSync.start()

        platformSync.stopForASignOutRequest()
        platformSync.startAgainAfterAFailedSignOutRequest()
        #expect(sdkSync.startInBackgroundCallsCount == 2, "a live session gets its stream back")

        platformSync.stopForASignOutRequest()
        keychainController.restorationTokensReturnValue = []
        platformSync.startAgainAfterAFailedSignOutRequest()
        #expect(sdkSync.startInBackgroundCallsCount == 2, "not once the keychain entry is gone")
    }

    @Test
    func theSessionsPlatformSyncStaysClosedOnceItsLogoutHasBegun() async throws {
        let (userSession, sdkSync) = try await makeSessionWithAPlatformSync()
        let platformSync = try #require(userSession.platformSync)
        platformSync.start()
        platformSync.stopForASignOutRequest()

        await userSession.clientProxy.logout()
        platformSync.startAgainAfterAFailedSignOutRequest()

        #expect(sdkSync.startInBackgroundCallsCount == 1)
    }

    private func makeSessionWithAPlatformSync() async throws -> (UserSessionProtocol, SpiralPlatformSyncSDKMock) {
        let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))
        let sdkSync = SpiralPlatformSyncSDKMock.overStandaloneCores()
        client.spiralPlatformSyncConfigMeEffectsThrowableError = nil
        client.spiralPlatformSyncConfigMeEffectsReturnValue = sdkSync
        keychainController.restorationTokensReturnValue = [makeCredentials(sessionDirectories: .init())]
        guard case .success(let userSession) = await store.userSession(for: client, sessionDirectories: .init(), passphrase: RestorationTokenFixtures.passphrase) else {
            Issue.record("Creating the session should succeed.")
            throw CancellationError()
        }
        return (userSession, sdkSync)
    }
}
