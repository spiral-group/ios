//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDKMocks
@testable import Spiral
import Synchronization
import Testing
import UIKit

struct UserSessionManagerTests {
    let userSessionStore = UserSessionStoreMock()
    let userSessionMigrator = UserSessionMigratorMock(.init())
    let appSettings = AppSettings.volatile()
    let notificationManager = NotificationManagerMock()
    let liveLocationManager = LiveLocationManagerMock()
    let recents = IsolatedRecents() // AGENT-PLATFORM (1.0.4)
    var callKitRoomRouting: CallKitRoomRouting {
        recents.routing
    }
    
    @Test("Accounts are ordered by when they were last selected")
    func accountOrder() {
        appSettings.userSettings(for: "@alice:matrix.org").account.lastSelectedDate = .now.addingTimeInterval(-60)
        appSettings.userSettings(for: "@bob:matrix.org").account.lastSelectedDate = .now
        
        // Accounts that were never selected (e.g. after upgrading from a single account) come last.
        let manager = makeManager(userIDs: ["@dave:matrix.org", "@alice:matrix.org", "@carol:matrix.org", "@bob:matrix.org"])
        
        #expect(manager.userIDs == ["@bob:matrix.org", "@alice:matrix.org", "@carol:matrix.org", "@dave:matrix.org"])
    }
    
    @Test("Restoring falls back to the next account when one fails")
    func restoreFallback() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let bob = makeUserSession(userID: "@bob:matrix.org")
        userSessionStore.restoreUserSessionUserIDClosure = { userID in
            userID == "@bob:matrix.org" ? .success(bob) : .failure(.failedRestoringLogin)
        }
        userSessionMigrator.migrateClosure = { _ in
            // Migrations run before the session can be used.
            #expect(manager.session(for: "@bob:matrix.org") == nil)
        }
        let recorder = RestorationRecorder(manager)
        
        await manager.restoreSessions()
        
        #expect(userSessionStore.restoreUserSessionUserIDReceivedInvocations == ["@alice:matrix.org", "@bob:matrix.org"])
        #expect(userSessionMigrator.migrateCallsCount == 1)
        #expect((userSessionMigrator.migrateReceivedUserSession as? UserSessionMock) === bob)
        #expect(recorder.restoredUserIDs == ["@bob:matrix.org"])
        // The store deletes an account that fails to restore.
        #expect(manager.userIDs == ["@bob:matrix.org"])
        #expect((manager.activeSession as? UserSessionMock) === bob)
    }
    
    @Test("Restoring removes every account that fails")
    func restoreFailures() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        userSessionStore.restoreUserSessionUserIDReturnValue = .failure(.failedRestoringLogin)
        let recorder = RestorationRecorder(manager)
        
        await manager.restoreSessions()
        
        #expect(userSessionStore.restoreUserSessionUserIDReceivedInvocations == ["@alice:matrix.org", "@bob:matrix.org"])
        #expect(manager.userIDs.isEmpty)
        #expect(manager.activeSession == nil)
        #expect(!userSessionMigrator.migrateCalled)
        #expect(recorder.restoredUserIDs.isEmpty)
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account Q9): multi-account is the only path, so no account waits behind a live one.
    @Test("Restoring makes every account live, not only the first")
    func restoreEveryAccount() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let sessions = ["@alice:matrix.org": makeUserSession(userID: "@alice:matrix.org"), "@bob:matrix.org": makeUserSession(userID: "@bob:matrix.org")]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        
        await manager.restoreSessions()
        
        #expect(userSessionStore.restoreUserSessionUserIDReceivedInvocations == ["@alice:matrix.org", "@bob:matrix.org"])
        #expect(manager.userIDs == ["@alice:matrix.org", "@bob:matrix.org"])
        #expect(manager.sessionsPublisher.value.map(\.clientProxy.userID) == ["@alice:matrix.org", "@bob:matrix.org"])
    }
    
    @Test("Restoring makes every account live and resumes each one")
    func restoreMultiAccount() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        let sessions = ["@alice:matrix.org": UserSessionMock(.init(clientProxy: aliceClientProxy)), "@bob:matrix.org": UserSessionMock(.init(clientProxy: bobClientProxy))]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        await manager.resumeServices()
        let recorder = RestorationRecorder(manager)
        
        await manager.restoreSessions()
        
        #expect(userSessionStore.restoreUserSessionUserIDReceivedInvocations == ["@alice:matrix.org", "@bob:matrix.org"])
        #expect(recorder.restoredUserIDs == ["@alice:matrix.org", "@bob:matrix.org"])
        #expect(aliceClientProxy.resumeServicesCalled)
        #expect(bobClientProxy.resumeServicesCalled)
        #expect(manager.activeSession?.clientProxy.userID == "@alice:matrix.org")
    }
    
    // MARK: - AGENT-PLATFORM (1.0.4, multi-account iOS-6): the accounts behind the shown one
    
    @Test("An account restored behind the shown one reports away at once; the shown one is left to its flow")
    func restoredHiddenAccountReportsAway() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let alice = makeUserSession(userID: "@alice:matrix.org")
        let bob = makeUserSession(userID: "@bob:matrix.org")
        let sessions = ["@alice:matrix.org": alice, "@bob:matrix.org": bob]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        
        await manager.restoreSessions()
        await alice.presenceLane.waitForQueuedSends()
        await bob.presenceLane.waitForQueuedSends()
        
        #expect(manager.activeSession?.clientProxy.userID == "@alice:matrix.org")
        let bobSends = (bob.clientProxy as? ClientProxyMock)?.configurePresenceSendImmediatelyReceivedInvocations ?? []
        #expect(bobSends.map(\.presence) == [.unavailable], "the SDK's syncs would otherwise say online")
        #expect(bobSends.map(\.sendImmediately) == [true])
        #expect((alice.clientProxy as? ClientProxyMock)?.configurePresenceSendImmediatelyCalled == false)
    }
    
    @Test("A background refresh makes every sync say offline; in the foreground the hidden account's says away again")
    func hiddenAccountSyncsAsAwayAfterABackgroundRefresh() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let alice = makeUserSession(userID: "@alice:matrix.org")
        let bob = makeUserSession(userID: "@bob:matrix.org")
        let sessions = ["@alice:matrix.org": alice, "@bob:matrix.org": bob]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        await manager.restoreSessions()
        await bob.presenceLane.waitForQueuedSends()
        
        await manager.configurePresence(.offline, sendImmediately: false) // The refresh.
        manager.restoreHiddenAccountsSyncPresence()
        await alice.presenceLane.waitForQueuedSends()
        await bob.presenceLane.waitForQueuedSends()
        
        let bobSends = (bob.clientProxy as? ClientProxyMock)?.configurePresenceSendImmediatelyReceivedInvocations ?? []
        #expect(bobSends.map(\.presence) == [.unavailable, .offline, .unavailable])
        #expect(bobSends.map(\.sendImmediately) == [true, false, false], "no second PUT")
        #expect((alice.clientProxy as? ClientProxyMock)?.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.offline],
                "the shown account's own service says online")
    }
    
    @Test("An account restored behind the shown one that doesn't share presence reports offline")
    func restoredHiddenAccountNotSharingReportsOffline() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let bob = makeUserSession(userID: "@bob:matrix.org")
        bob.userSettings.account.sharePresence = false
        let sessions = ["@alice:matrix.org": makeUserSession(userID: "@alice:matrix.org"), "@bob:matrix.org": bob]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        
        await manager.restoreSessions()
        await bob.presenceLane.waitForQueuedSends()
        
        #expect((bob.clientProxy as? ClientProxyMock)?.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.offline])
    }
    
    @Test("An account restored behind the shown one and shown next goes online, never away after it")
    func restoredHiddenAccountShownNextEndsOnline() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let bob = makeUserSession(userID: "@bob:matrix.org")
        let puts = PresencePUTs()
        puts.attach(to: try #require(bob.clientProxy as? ClientProxyMock))
        let sessions = ["@alice:matrix.org": makeUserSession(userID: "@alice:matrix.org"), "@bob:matrix.org": bob]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        
        await manager.restoreSessions()
        manager.selectAccount(userID: "@bob:matrix.org", animated: false)
        // The presence service of the flow shown for Bob, on his lane, as `UserSessionFlowCoordinator` makes it.
        let presenceService = PresenceService(presenceLane: bob.presenceLane, userSettings: bob.userSettings,
                                              notificationCenter: NotificationCenter(), initialApplicationState: .active)
        try await puts.waitForCalls(2)
        await bob.presenceLane.waitForQueuedSends()
        
        #expect(puts.presences == [.unavailable, .online])
        withExtendedLifetime(presenceService) { }
    }
    
    @Test("When the first account fails to restore, the next one is shown and doesn't report away")
    func restoredAccountShownAfterAFailureDoesntReportAway() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let bob = makeUserSession(userID: "@bob:matrix.org")
        userSessionStore.restoreUserSessionUserIDClosure = { userID in
            userID == "@bob:matrix.org" ? .success(bob) : .failure(.failedRestoringLogin)
        }
        
        await manager.restoreSessions()
        await bob.presenceLane.waitForQueuedSends()
        
        #expect(manager.activeSession?.clientProxy.userID == "@bob:matrix.org")
        #expect((bob.clientProxy as? ClientProxyMock)?.configurePresenceSendImmediatelyCalled == false, "Bob is shown, his flow reports")
    }
    
    @Test("Clearing the caches of an account behind the shown one reports away again, on its new session's lane")
    func clearCachesOfAHiddenAccountReportsAwayAgain() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let oldBobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        oldBobClientProxy.clearCachesReturnValue = .success(())
        let oldBob = UserSessionMock(.init(clientProxy: oldBobClientProxy))
        let newBob = makeUserSession(userID: "@bob:matrix.org")
        var sessions: [String: UserSessionProtocol] = ["@alice:matrix.org": makeUserSession(userID: "@alice:matrix.org"), "@bob:matrix.org": oldBob]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        await manager.restoreSessions()
        await oldBob.presenceLane.waitForQueuedSends()
        sessions["@bob:matrix.org"] = newBob
        
        await manager.clearCaches(userID: "@bob:matrix.org")
        await newBob.presenceLane.waitForQueuedSends()
        
        #expect((manager.session(for: "@bob:matrix.org") as? UserSessionMock) === newBob)
        #expect(oldBobClientProxy.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.unavailable])
        #expect((newBob.clientProxy as? ClientProxyMock)?.configurePresenceSendImmediatelyReceivedInvocations.map(\.presence) == [.unavailable])
    }
    
    @Test("An account restored behind the shown one starts syncing only once its away went out")
    func restoredHiddenAccountSyncsAfterItsAway() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        await manager.resumeServices() // The app is in the foreground while the accounts restore.
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: bobClientProxy)
        var awaysSentAtSync: [ClientProxyPresence]?
        bobClientProxy.resumeServicesClosure = { awaysSentAtSync = puts.presences }
        let sessions = ["@alice:matrix.org": makeUserSession(userID: "@alice:matrix.org"),
                        "@bob:matrix.org": UserSessionMock(.init(clientProxy: bobClientProxy))]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        
        await manager.restoreSessions()
        
        #expect(awaysSentAtSync == [.unavailable], "its first sync would say online")
    }
    
    @Test("An account restored behind the shown one syncs anyway when its away takes too long, and the restore goes on")
    func restoredHiddenAccountSyncsWhenItsAwayHangs() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org", "@carol:matrix.org"], presenceSendTimeout: .milliseconds(100))
        await manager.resumeServices()
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: bobClientProxy)
        puts.hold(call: 0)
        let sessions = ["@alice:matrix.org": makeUserSession(userID: "@alice:matrix.org"),
                        "@bob:matrix.org": UserSessionMock(.init(clientProxy: bobClientProxy)),
                        "@carol:matrix.org": makeUserSession(userID: "@carol:matrix.org")]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        
        await manager.restoreSessions()
        
        #expect(bobClientProxy.resumeServicesCallsCount == 1)
        #expect(manager.sessionsPublisher.value.map(\.clientProxy.userID) == ["@alice:matrix.org", "@bob:matrix.org", "@carol:matrix.org"])
        puts.release()
    }
    
    @Test("An account restored behind the shown one while the app is in the background syncs after its away too")
    func restoredHiddenAccountResumedLaterSyncsAfterItsAway() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: bobClientProxy)
        puts.hold(call: 0)
        var awaysSentAtSync: [ClientProxyPresence]?
        bobClientProxy.resumeServicesClosure = { awaysSentAtSync = puts.presences }
        let sessions = ["@alice:matrix.org": makeUserSession(userID: "@alice:matrix.org"),
                        "@bob:matrix.org": UserSessionMock(.init(clientProxy: bobClientProxy))]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        await manager.restoreSessions()
        try await puts.waitForCalls(1)
        
        let resumed = Task { await manager.resumeServices() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!bobClientProxy.resumeServicesCalled, "its sync waits for the away on its way")
        puts.release()
        await resumed.value
        
        #expect(awaysSentAtSync == [.unavailable])
    }
    
    @Test("Restoring skips accounts that are already live")
    func restoreSkipsLiveAccounts() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(makeUserSession(userID: "@bob:matrix.org"))
        
        await manager.restoreSessions()
        #expect(userSessionStore.restoreUserSessionUserIDReceivedInvocations == ["@bob:matrix.org"])
        
        // Once every account is live, there's nothing left to restore.
        await manager.restoreSessions()
        #expect(userSessionStore.restoreUserSessionUserIDCallsCount == 1)
    }
    
    @Test("Restoring doesn't resume sessions while the services are paused")
    func restoreWhilePaused() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        
        // E.g. a background launch, which pauses the sessions when its task completes.
        await manager.restoreSessions()
        
        #expect(manager.activeSession != nil)
        #expect(!aliceClientProxy.resumeServicesCalled)
    }
    
    @Test("Signing in while the services are running resumes the new session")
    func signInWhileRunning() async {
        let manager = makeManager(userIDs: [])
        await manager.resumeServices()
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        
        await waitForConfirmation("Wait for the new session to resume", timeout: .seconds(1)) { confirmation in
            aliceClientProxy.resumeServicesClosure = { confirmation() }
            manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        }
    }
    
    @Test("Signing in while the services are paused doesn't resume the new session")
    func signInWhilePaused() async {
        let manager = makeManager(userIDs: [])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        
        await waitForConfirmation("The new session shouldn't resume", expectedCount: 0, timeout: .seconds(1)) { confirmation in
            aliceClientProxy.resumeServicesClosure = { confirmation() }
            manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        }
    }
    
    @Test("Clearing the caches pauses the account's session and replaces it by restoring the account")
    func clearCachesReplacesSession() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        aliceClientProxy.clearCachesReturnValue = .success(())
        let oldAlice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        let bob = UserSessionMock(.init(clientProxy: bobClientProxy))
        manager.addNewSession(oldAlice)
        manager.addNewSession(bob)
        
        let newAlice = makeUserSession(userID: "@alice:matrix.org")
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(newAlice)
        userSessionMigrator.migrateClosure = { _ in
            // The cleared session stays live until the new one replaces it.
            #expect((manager.session(for: "@alice:matrix.org") as? UserSessionMock) === oldAlice)
        }
        
        await manager.clearCaches(userID: "@alice:matrix.org")
        #expect(aliceClientProxy.pauseServicesCalled)
        #expect(!bobClientProxy.pauseServicesCalled)
        #expect(aliceClientProxy.clearCachesCalled)
        #expect(userSessionStore.restoreUserSessionUserIDReceivedInvocations == ["@alice:matrix.org"])
        #expect((manager.activeSession as? UserSessionMock) === newAlice)
        #expect((manager.session(for: "@bob:matrix.org") as? UserSessionMock) === bob)
        
        await manager.restoreSessions()
        #expect(userSessionStore.restoreUserSessionUserIDCallsCount == 1)
    }
    
    @Test("Restoring after clearing the caches falls back to a live account")
    func restoreAfterClearingCaches() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        aliceClientProxy.clearCachesReturnValue = .success(())
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        let bob = makeUserSession(userID: "@bob:matrix.org")
        manager.addNewSession(bob)
        userSessionStore.restoreUserSessionUserIDReturnValue = .failure(.failedRestoringLogin)
        
        await manager.clearCaches(userID: "@alice:matrix.org")
        
        #expect(userSessionStore.restoreUserSessionUserIDReceivedInvocations == ["@alice:matrix.org"])
        #expect(manager.userIDs == ["@bob:matrix.org"])
        #expect((manager.activeSession as? UserSessionMock) === bob)
    }
    
    @Test("Logging out an account mid-restore doesn't stop the other accounts restoring")
    func logoutDuringRestore() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org", "@carol:matrix.org"])
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        let sessions = ["@bob:matrix.org": makeUserSession(userID: "@bob:matrix.org"), "@carol:matrix.org": makeUserSession(userID: "@carol:matrix.org")]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        userSessionMigrator.migrateClosure = { userSession in
            guard userSession as? UserSessionMock === sessions["@bob:matrix.org"] else { return }
            await manager.logout(userID: "@alice:matrix.org")
        }
        let recorder = RestorationRecorder(manager)
        
        await manager.restoreSessions()
        
        #expect(recorder.restoredUserIDs == ["@bob:matrix.org", "@carol:matrix.org"])
        #expect(manager.userIDs == ["@bob:matrix.org", "@carol:matrix.org"])
    }
    
    @Test("An account removed while it's restoring isn't added back")
    func removalDuringRestore() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        aliceClientProxy.clearCachesReturnValue = .success(())
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(makeUserSession(userID: "@alice:matrix.org"))
        // The cleared session is still live, so it can be logged out while its replacement restores.
        userSessionMigrator.migrateClosure = { _ in await manager.logout(userID: "@alice:matrix.org") }
        let recorder = RestorationRecorder(manager)
        
        await manager.clearCaches(userID: "@alice:matrix.org")
        
        #expect(recorder.restoredUserIDs.isEmpty)
        #expect(manager.userIDs.isEmpty)
        #expect(manager.activeSession == nil)
    }
    
    @Test("Adding a new session registers it as the active account, with nothing to migrate")
    func addNewSession() {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let carol = makeUserSession(userID: "@carol:matrix.org")
        
        manager.addNewSession(carol)
        
        #expect(manager.userIDs == ["@carol:matrix.org", "@alice:matrix.org", "@bob:matrix.org"])
        #expect(carol.userSettings.account.lastSelectedDate != nil)
        #expect((userSessionMigrator.markAsMigratedReceivedUserSession as? UserSessionMock) === carol)
        #expect((manager.activeSession as? UserSessionMock) === carol)
        #expect(manager.sessionsPublisher.value.map(\.clientProxy.userID) == ["@carol:matrix.org"])
    }
    
    @Test("Selecting an account makes it the active one")
    func selectAccount() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let alice = makeUserSession(userID: "@alice:matrix.org")
        let bob = makeUserSession(userID: "@bob:matrix.org")
        manager.addNewSession(alice)
        manager.addNewSession(bob)
        #expect(manager.userIDs == ["@alice:matrix.org", "@bob:matrix.org"])
        #expect((manager.activeSession as? UserSessionMock) === alice)
        #expect(bob.userSettings.account.lastSelectedDate == nil)
        
        let deferred = deferFulfillment(manager.callbacksPublisher) { $0 == .didSelectAccount(userID: "@bob:matrix.org", animated: true) }
        manager.selectAccount(userID: "@bob:matrix.org", animated: true)
        try await deferred.fulfill()
        
        #expect(manager.userIDs == ["@bob:matrix.org", "@alice:matrix.org"])
        #expect((manager.activeSession as? UserSessionMock) === bob)
        #expect(bob.userSettings.account.lastSelectedDate != nil)
        #expect(manager.sessionsPublisher.value.map(\.clientProxy.userID) == ["@bob:matrix.org", "@alice:matrix.org"])
    }
    
    @Test("Selecting the active account only updates when it was last selected")
    func selectActiveAccount() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let alice = makeUserSession(userID: "@alice:matrix.org")
        manager.addNewSession(alice)
        #expect((manager.activeSession as? UserSessionMock) === alice)
        #expect(alice.userSettings.account.lastSelectedDate == nil)
        
        let deferred = deferFailure(manager.callbacksPublisher, timeout: .seconds(1)) { _ in true }
        manager.selectAccount(userID: "@alice:matrix.org", animated: true)
        try await deferred.fulfill()
        
        #expect(alice.userSettings.account.lastSelectedDate != nil)
        #expect(manager.userIDs == ["@alice:matrix.org", "@bob:matrix.org"])
    }
    
    @Test("Logging out the only account leaves no accounts and no active session")
    func logoutLastAccount() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        #expect(manager.userIDs == ["@alice:matrix.org"])
        #expect(manager.activeSession != nil)
        
        await manager.logout(userID: "@alice:matrix.org")
        
        #expect(userSessionStore.logoutUserIDReceivedUserID == "@alice:matrix.org")
        #expect(manager.userIDs.isEmpty)
        #expect(manager.activeSession == nil)
    }
    
    @Test("Logging out tears down, disconnects and removes only the given account")
    func logoutOneAccount() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let aliceNotificationService = NotificationServiceMock(.init())
        let aliceLiveLocationService = LiveLocationServiceMock(.init())
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy,
                                          liveLocationService: aliceLiveLocationService,
                                          notificationService: aliceNotificationService))
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        let bobNotificationService = NotificationServiceMock(.init())
        let bobLiveLocationService = LiveLocationServiceMock(.init())
        let bob = UserSessionMock(.init(clientProxy: bobClientProxy,
                                        liveLocationService: bobLiveLocationService,
                                        notificationService: bobNotificationService))
        manager.addNewSession(alice)
        manager.addNewSession(bob)
        
        let deferred = deferFulfillment(manager.callbacksPublisher) { $0 == .didRemoveAccount(userID: "@alice:matrix.org", error: nil) }
        await manager.logout(userID: "@alice:matrix.org")
        try await deferred.fulfill()
        
        #expect(aliceClientProxy.pauseServicesCalled)
        #expect(aliceNotificationService.tearDownCalled)
        #expect(aliceLiveLocationService.stopAllLiveLocationsCalled)
        #expect(aliceClientProxy.logoutCalled)
        #expect(userSessionStore.logoutUserIDReceivedUserID == "@alice:matrix.org")
        #expect(manager.userIDs == ["@bob:matrix.org"])
        #expect(notificationManager.removeUserIDReceivedInvocations == ["@alice:matrix.org"])
        #expect(liveLocationManager.removeUserIDReceivedInvocations == ["@alice:matrix.org"])
        
        #expect(!bobClientProxy.pauseServicesCalled)
        #expect(!bobNotificationService.tearDownCalled)
        #expect(!bobLiveLocationService.stopAllLiveLocationsCalled)
        #expect(!bobClientProxy.logoutCalled)
        #expect((manager.activeSession as? UserSessionMock) === bob)
    }
    
    // AGENT-PLATFORM (Brief 0067): no test that logging out hangs up the account's call first, Spiral's calls
    // aren't upstream's per-account ElementCallService.
    
    @Test("Logging out an account that's already logging out waits for the existing logout call to complete")
    func duplicateLogout() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        
        // Simulate the SDK reporting an auth error while the server logout is in flight, which logs out from its own task.
        var duplicateLogout: Task<Void, Never>?
        aliceClientProxy.logoutClosure = { duplicateLogout = Task { await manager.logout(userID: "@alice:matrix.org") } }
        
        await manager.logout(userID: "@alice:matrix.org")
        await duplicateLogout?.value
        
        #expect(aliceClientProxy.logoutCallsCount == 1)
        #expect(userSessionStore.logoutUserIDCallsCount == 1)
        #expect(manager.userIDs.isEmpty)
    }
    
    @Test("Logging out every account waits for a logout of the same account that's already in progress")
    func logoutAllDuringLogout() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        let (serverLogoutReleased, serverLogoutReleasedContinuation) = AsyncStream<Void>.makeStream()
        
        // Given a logout that's waiting on the server, as on a stalled network.
        let logout = await waitForConfirmation(timeout: .seconds(1)) { confirmation in
            aliceClientProxy.logoutClosure = {
                confirmation()
                for await _ in serverLogoutReleased {
                    break
                }
            }
            return Task { await manager.logout(userID: "@alice:matrix.org") }
        }
        
        // When every account is logged out meanwhile (e.g. Forgot PIN on the lock screen).
        let logoutAll = await waitForConfirmation(timeout: .seconds(1)) { confirmation in
            Task {
                confirmation()
                await manager.logoutAll() // Holds the main actor until it reaches the logout in progress.
                return manager.userIDs
            }
        }
        serverLogoutReleasedContinuation.yield()
        let userIDsAfterLogoutAll = await logoutAll.value
        await logout.value
        
        // Then it only returns once the account is gone, as App Lock is disabled straight after it returns.
        #expect(userIDsAfterLogoutAll.isEmpty)
    }
    
    // AGENT-PLATFORM (1.0.3): what Spiral's logout clears beside upstream's teardown, which the app coordinator did.
    @Test("Logging out forgets the pending invitation and the CallKit Recents routing")
    func logoutClearsSpiralState() async {
        let manager = makeManager(userIDs: [])
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        appSettings.pendingInvite = PendingInvite(token: "logout-test-token")
        let handle = "@user-session-manager-logout-test:matrix.org"
        callKitRoomRouting.store(roomID: "!room:matrix.org", for: handle, userID: "@alice:matrix.org")
        
        await manager.logout(userID: "@alice:matrix.org")
        
        #expect(appSettings.pendingInvite == nil)
        #expect(callKitRoomRouting.entries(for: handle).isEmpty)
    }
    
    // AGENT-PLATFORM (1.0.3): a remote or forced logout has to stop the account's flow (its call, platform sync and
    // presence) before the token is revoked, as a logout from Settings does.
    @Test("A logout is announced before the session is paused, logged out or removed")
    func logoutIsAnnouncedFirst() async throws {
        let manager = makeManager(userIDs: [])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        manager.addNewSession(alice)
        var callbacks: [UserSessionManagerCallback] = []
        let cancellable = manager.callbacksPublisher.sink { callbacks.append($0) }
        var callbacksWhenPaused: [UserSessionManagerCallback]?
        aliceClientProxy.pauseServicesClosure = { callbacksWhenPaused = callbacks }
        
        // The server logs Alice out.
        let deferred = deferFulfillment(manager.callbacksPublisher) { $0.isRemoteLogout(of: "@alice:matrix.org") }
        alice.callbacks.send(.didReceiveAuthError)
        try await deferred.fulfill()
        
        #expect(callbacksWhenPaused == [.willRemoveAccount(userID: "@alice:matrix.org")])
        #expect(callbacks.count == 2)
        #expect(callbacks.first == .willRemoveAccount(userID: "@alice:matrix.org"))
        #expect(callbacks.last?.isRemoteLogout(of: "@alice:matrix.org") == true)
        cancellable.cancel()
    }
    
    // AGENT-PLATFORM (1.0.4, ios-defects-verified-2026-11-25 § 7): the notification service takes the phone off the
    // Matrix pusher and Spiral's push registry with the session's token, so it has to finish before the token goes.
    @Test("Logging out takes the phone off the pushes before the token is revoked")
    func logoutTearsDownNotificationsBeforeTheToken() async {
        let manager = makeManager(userIDs: [])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let aliceNotificationService = NotificationServiceMock(.init())
        var wasLoggedOutAtTearDown: Bool?
        aliceNotificationService.tearDownClosure = { wasLoggedOutAtTearDown = aliceClientProxy.logoutCalled }
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy, notificationService: aliceNotificationService)))
        
        await manager.logout(userID: "@alice:matrix.org")
        
        #expect(wasLoggedOutAtTearDown == false)
        #expect(aliceClientProxy.logoutCalled)
    }
    
    // AGENT-PLATFORM (1.0.4): the call declines the account's stopped flow sent go out with its token (review, third
    // round of the call rings lane: the forgotten PIN's logout of every account didn't wait).
    @Test("Logging out waits for the call declines before the token is revoked, also for every account")
    func logoutWaitsBeforeRevokingTheToken() async {
        var loggedOutAtWait = [[Bool]]()
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        let manager = makeManager(userIDs: []) {
            loggedOutAtWait.append([aliceClientProxy.logoutCalled, bobClientProxy.logoutCalled])
        }
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        
        await manager.logout(userID: "@alice:matrix.org")
        #expect(loggedOutAtWait == [[false, false]])
        
        manager.addNewSession(UserSessionMock(.init(clientProxy: bobClientProxy)))
        await manager.logoutAll()
        #expect(loggedOutAtWait == [[false, false], [true, false]], "the forgotten PIN's logout waits too")
        #expect(bobClientProxy.logoutCalled)
    }
    
    @Test("A remote logout doesn't wait for call declines: its token is already dead")
    func remoteLogoutDoesntWait() async throws {
        var waits = 0
        let manager = makeManager(userIDs: []) { waits += 1 }
        let alice = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@alice:matrix.org"))))
        manager.addNewSession(alice)
        
        let deferred = deferFulfillment(manager.callbacksPublisher) { $0.isRemoteLogout(of: "@alice:matrix.org") }
        alice.callbacks.send(.didReceiveAuthError)
        try await deferred.fulfill()
        
        #expect(waits == 0)
    }
    
    // AGENT-PLATFORM (1.0.5, Q9 review): the server ends the session of an account being deleted before it answers
    // `DELETE /me`, and the Matrix sync keeps running meanwhile: its auth error is the deletion, not «Device removed».
    @Test("An auth error while the account's deletion is out removes it as asked for, with no remote logout")
    func authErrorDuringADeletionIsNotARemoteLogout() async throws {
        let manager = makeManager(userIDs: [])
        let alice = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@alice:matrix.org"))))
        manager.addNewSession(alice)
        
        manager.setRemovalExpected(true, userID: "@alice:matrix.org") // The deletion's request goes out.
        let deferred = deferFulfillment(manager.callbacksPublisher) {
            if case .didRemoveAccount(userID: "@alice:matrix.org", _) = $0 { true } else { false }
        }
        alice.callbacks.send(.didReceiveAuthError)
        let removal = try await deferred.fulfill()
        
        #expect(removal == .didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        #expect(manager.userIDs.isEmpty)
    }
    
    @Test("A failed deletion clears the mark: a later auth error is a remote logout again")
    func failedDeletionClearsTheMark() async throws {
        let manager = makeManager(userIDs: [])
        let alice = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@alice:matrix.org"))))
        manager.addNewSession(alice)
        
        manager.setRemovalExpected(true, userID: "@alice:matrix.org")
        manager.setRemovalExpected(false, userID: "@alice:matrix.org") // The request failed.
        let deferred = deferFulfillment(manager.callbacksPublisher) { $0.isRemoteLogout(of: "@alice:matrix.org") }
        alice.callbacks.send(.didReceiveAuthError)
        try await deferred.fulfill()
    }
    
    /// The teardown already running takes the auth error's logout in (`logoutTasks`); kept so it stays so.
    @Test("An auth error during a sign-out the person asked for removes the account once, with no remote logout")
    func authErrorDuringAnAskedForLogoutIsNotARemoteLogout() async throws {
        let manager = makeManager(userIDs: [])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        manager.addNewSession(alice)
        var removals: [UserSessionManagerCallback] = []
        let cancellable = manager.callbacksPublisher.sink { if case .didRemoveAccount = $0 { removals.append($0) } }
        // The token goes while the sign-out is out, and the sync reports it.
        aliceClientProxy.pauseServicesClosure = { alice.callbacks.send(.didReceiveAuthError) }
        
        await manager.logout(userID: "@alice:matrix.org")
        try await Task.sleep(for: .milliseconds(300)) // The auth error's own logout, had it gone on.
        
        #expect(removals == [.didRemoveAccount(userID: "@alice:matrix.org", error: nil)])
        cancellable.cancel()
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account row 9): the flow only pauses the presence poll, since the session outlives
    // it on a switch; the poll ends with the session, whichever account is shown, and nothing starts it again.
    @Test("Logging out stops the account's presence poll for good, also when it isn't the shown account")
    func logoutStopsThePresencePoll() async throws {
        let manager = makeManager(userIDs: [])
        let notificationCenter = NotificationCenter()
        let asked = PresenceRequestCounter()
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        aliceClientProxy.userPresenceForClosure = { userID in
            asked.value.withLock { $0 += 1 }
            return .success(UserPresence(userID: userID, state: .online, lastActiveAgo: 5, currentlyActive: true, receivedAt: Date()))
        }
        let presence = PresenceObserverService(clientProxy: aliceClientProxy,
                                               notificationCenter: notificationCenter,
                                               initialApplicationState: .active,
                                               tickInterval: 0.05,
                                               focusedInterval: 0.1,
                                               listInterval: 0.1)
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        alice.presenceObserverService = presence
        manager.addNewSession(alice)
        manager.addNewSession(makeUserSession(userID: "@bob:matrix.org")) // Bob is shown, Alice's poll is paused.
        presence.pause()
        
        await manager.logout(userID: "@alice:matrix.org")
        presence.resume()
        presence.observe("@carol:matrix.org", by: ObjectIdentifier(alice))
        notificationCenter.post(name: UIApplication.willResignActiveNotification, object: nil)
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(for: .milliseconds(400))
        
        #expect(asked.value.withLock { $0 } == 0, "the signed out account polled presence")
    }
    
    // AGENT-PLATFORM (1.0.4, review): the away the hidden account's flow left would go out with a revoked token.
    @Test("Logging out drops the account's away still waiting to go out")
    func logoutDropsTheWaitingAway() async throws {
        let manager = makeManager(userIDs: [], presenceSendTimeout: .milliseconds(100))
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: aliceClientProxy)
        puts.hold(call: 0)
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        manager.addNewSession(alice)
        let online = Task { await alice.presenceLane.send(.online) }
        try await puts.waitForCalls(1)
        alice.presenceLane.sendAway(.unavailable)
        
        await manager.logout(userID: "@alice:matrix.org")
        puts.release()
        await online.value
        await alice.presenceLane.waitForQueuedSends()
        
        #expect(puts.presences == [.online], "nor does the offline go out once the lane is closed")
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account iOS-6): Synapse would show the signed-out account online for about 50 s.
    @Test("Signing out reports the account offline before its token is revoked")
    func logoutReportsOffline() async throws {
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: aliceClientProxy)
        var sentAtRevoke: [ClientProxyPresence]?
        aliceClientProxy.logoutClosure = { sentAtRevoke = puts.presences }
        let manager = makeManager(userIDs: [])
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        manager.addNewSession(alice)
        await alice.presenceLane.send(.online)
        
        await manager.logout(userID: "@alice:matrix.org")
        
        #expect(sentAtRevoke == [.online, .offline])
        #expect(puts.presences == [.online, .offline])
    }
    
    @Test("Signing out an account behind the shown one reports offline in place of its away still waiting")
    func logoutReportsOfflineInPlaceOfTheAway() async throws {
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: aliceClientProxy)
        puts.hold(call: 0)
        let manager = makeManager(userIDs: [])
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        manager.addNewSession(alice)
        let online = Task { await alice.presenceLane.send(.online) }
        try await puts.waitForCalls(1)
        alice.presenceLane.sendAway(.unavailable)
        
        let logout = Task { await manager.logout(userID: "@alice:matrix.org") }
        try await Task.sleep(for: .milliseconds(50))
        puts.release()
        await logout.value
        await online.value
        
        #expect(puts.presences == [.online, .offline])
    }
    
    @Test("A sign-out doesn't hang on its offline")
    func logoutDoesntHangOnTheOffline() async throws {
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: aliceClientProxy)
        puts.hold(call: 0)
        let manager = makeManager(userIDs: [], presenceSendTimeout: .milliseconds(100))
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        manager.addNewSession(alice)
        
        await manager.logout(userID: "@alice:matrix.org")
        
        #expect(aliceClientProxy.logoutCalled)
        #expect(manager.userIDs.isEmpty)
        #expect(puts.presences == [.offline])
        puts.release()
        await alice.presenceLane.send(.online)
        #expect(puts.presences == [.offline], "the lane is closed")
    }
    
    @Test("A remote logout reports nothing: its token is already dead")
    func remoteLogoutReportsNoOffline() async throws {
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let manager = makeManager(userIDs: [])
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        manager.addNewSession(alice)
        
        let deferred = deferFulfillment(manager.callbacksPublisher) { $0.isRemoteLogout(of: "@alice:matrix.org") }
        alice.callbacks.send(.didReceiveAuthError)
        try await deferred.fulfill()
        
        #expect(!aliceClientProxy.configurePresenceSendImmediatelyCalled)
    }
    
    @Test("Clearing the caches stops the replaced session's presence poll and its presence sends")
    func clearCachesEndsThePresenceOfTheReplacedSession() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        aliceClientProxy.clearCachesReturnValue = .success(())
        let oldAlice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        let presence = PresenceObserverServiceMock()
        oldAlice.presenceObserverService = presence
        manager.addNewSession(oldAlice)
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(makeUserSession(userID: "@alice:matrix.org"))
        
        await manager.clearCaches(userID: "@alice:matrix.org")
        await oldAlice.presenceLane.send(.online)
        
        #expect(presence.stopCalled)
        #expect(!aliceClientProxy.configurePresenceSendImmediatelyCalled)
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account row 21): a post's sealed moves are the account's, and go with it.
    @Test("Signing out deletes that account's private post state, and only that account's")
    func logoutDeletesThePrivatePostState() async {
        let directory = Self.privateStoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = makeManager(userIDs: [], spiralAppPrivateStore: SpiralAppPrivateStore(directory: directory))
        let written = SpiralAppPrivateStore(directory: directory)
        written.replace(userID: "@alice:matrix.org", postID: "$post", with: ["sealed": "rock"])
        written.replace(userID: "@bob:matrix.org", postID: "$post", with: ["sealed": "paper"])
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        manager.addNewSession(makeUserSession(userID: "@bob:matrix.org"))
        
        await manager.logout(userID: "@alice:matrix.org")
        
        let reopened = SpiralAppPrivateStore(directory: directory)
        #expect(reopened.state(userID: "@alice:matrix.org", postID: "$post").isEmpty)
        #expect(reopened.state(userID: "@bob:matrix.org", postID: "$post")["sealed"] as? String == "paper")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path())) ?? []
        #expect(files.count == 1, "only Bob's file is left")
    }
    
    @Test("A sign-out deletes the private post state the store already read, not just its file")
    func logoutForgetsThePrivatePostStateInMemory() async {
        let directory = Self.privateStoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SpiralAppPrivateStore(directory: directory)
        store.replace(userID: "@alice:matrix.org", postID: "$post", with: ["sealed": "rock"])
        let manager = makeManager(userIDs: [], spiralAppPrivateStore: store)
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        
        await manager.logout(userID: "@alice:matrix.org")
        
        #expect(store.state(userID: "@alice:matrix.org", postID: "$post").isEmpty)
    }
    
    // AGENT-PLATFORM (1.0.4, review): a post still open for the account, or a leaked one, would write the file back.
    @Test("After a sign-out the account keeps no private post state until it signs in again")
    func aSignedOutAccountKeepsNoPrivatePostState() async throws {
        let directory = Self.privateStoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SpiralAppPrivateStore(directory: directory)
        let manager = makeManager(userIDs: [], spiralAppPrivateStore: store)
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        await manager.logout(userID: "@alice:matrix.org")
        
        store.replace(userID: "@alice:matrix.org", postID: "$post", with: ["sealed": "rock"])
        #expect(store.state(userID: "@alice:matrix.org", postID: "$post").isEmpty)
        #expect(SpiralAppPrivateStore(directory: directory).state(userID: "@alice:matrix.org", postID: "$post").isEmpty)
        
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        store.replace(userID: "@alice:matrix.org", postID: "$post", with: ["sealed": "rock"])
        #expect(SpiralAppPrivateStore(directory: directory).state(userID: "@alice:matrix.org", postID: "$post")["sealed"] as? String == "rock")
    }
    
    // AGENT-PLATFORM (1.0.4, review round 2): clearing the cache replaces the session; the account stays signed in.
    @Test("Clearing the caches keeps the account's private post state and lets it keep writing, also after an earlier sign-out")
    func clearCachesKeepsThePrivatePostState() async {
        let directory = Self.privateStoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SpiralAppPrivateStore(directory: directory)
        let manager = makeManager(userIDs: [], spiralAppPrivateStore: store)
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        await manager.logout(userID: "@alice:matrix.org")
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        aliceClientProxy.clearCachesReturnValue = .success(())
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy))) // Signed in again.
        store.replace(userID: "@alice:matrix.org", postID: "$post", with: ["sealed": "rock"])
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(makeUserSession(userID: "@alice:matrix.org"))
        
        await manager.clearCaches(userID: "@alice:matrix.org")
        store.replace(userID: "@alice:matrix.org", postID: "$other", with: ["sealed": "paper"])
        
        let reopened = SpiralAppPrivateStore(directory: directory)
        #expect(reopened.state(userID: "@alice:matrix.org", postID: "$post")["sealed"] as? String == "rock")
        #expect(reopened.state(userID: "@alice:matrix.org", postID: "$other")["sealed"] as? String == "paper")
    }
    
    @Test("A failed restore and a reset delete the private post state too")
    func removalDeletesThePrivatePostState() async {
        let directory = Self.privateStoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SpiralAppPrivateStore(directory: directory)
        store.replace(userID: "@alice:matrix.org", postID: "$post", with: ["sealed": "rock"])
        store.replace(userID: "@bob:matrix.org", postID: "$post", with: ["sealed": "paper"])
        let manager = makeManager(userIDs: ["@alice:matrix.org"], spiralAppPrivateStore: store)
        userSessionStore.restoreUserSessionUserIDReturnValue = .failure(.failedRestoringLogin)
        
        await manager.restoreSessions()
        #expect(SpiralAppPrivateStore(directory: directory).state(userID: "@alice:matrix.org", postID: "$post").isEmpty)
        #expect(!SpiralAppPrivateStore(directory: directory).state(userID: "@bob:matrix.org", postID: "$post").isEmpty)
        
        manager.reset()
        #expect(SpiralAppPrivateStore(directory: directory).state(userID: "@bob:matrix.org", postID: "$post").isEmpty)
        #expect(store.state(userID: "@bob:matrix.org", postID: "$post").isEmpty)
    }
    
    @Test("Logging out every account removes the live ones and those that aren't live yet, the active one last")
    func logoutAll() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        var removals: [UserSessionManagerCallback] = []
        let cancellable = manager.callbacksPublisher.sink { removals.append($0) }
        
        await manager.logoutAll()
        
        // Only a live session can be logged out of the server, but every account is removed from the device.
        #expect(aliceClientProxy.logoutCalled)
        #expect(userSessionStore.logoutUserIDReceivedInvocations == ["@bob:matrix.org", "@alice:matrix.org"])
        // AGENT-PLATFORM (1.0.3): a live session's logout is announced first, so its flow can stop before it.
        #expect(removals == [.didRemoveAccount(userID: "@bob:matrix.org", error: nil),
                             .willRemoveAccount(userID: "@alice:matrix.org"),
                             .didRemoveAccount(userID: "@alice:matrix.org", error: nil)])
        #expect(manager.userIDs.isEmpty)
        cancellable.cancel()
    }
    
    @Test("Adding a session connects its services")
    func addConnectsServices() {
        let manager = makeManager(userIDs: [])
        let alice = makeUserSession(userID: "@alice:matrix.org")
        
        manager.addNewSession(alice)
        
        #expect(notificationManager.addReceivedService === alice.notificationService)
        #expect(liveLocationManager.addReceivedService === alice.liveLocationService)
    }
    
    @Test("Removing an account disconnects its services")
    func removeDisconnectsServices() {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        
        manager.remove(userID: "@alice:matrix.org")
        
        #expect(notificationManager.removeUserIDReceivedInvocations == ["@alice:matrix.org"])
        #expect(liveLocationManager.removeUserIDReceivedInvocations == ["@alice:matrix.org"])
    }
    
    // AGENT-PLATFORM (1.0.4): every way an account goes takes its Recents routing with it, and only its own.
    @Test("Removing an account forgets its CallKit Recents routing and keeps the other account's")
    func removeForgetsTheAccountsRecents() {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        callKitRoomRouting.store(roomID: "!alice-call:matrix.org", for: "@caller-a:matrix.org", userID: "@alice:matrix.org")
        callKitRoomRouting.store(roomID: "!bob-call:matrix.org", for: "@caller-b:matrix.org", userID: "@bob:matrix.org")
        
        // Without a live session, as `logoutAll` removes an account that never restored.
        manager.remove(userID: "@alice:matrix.org")
        
        #expect(callKitRoomRouting.entries(for: "@caller-a:matrix.org").isEmpty)
        #expect(callKitRoomRouting.entries(for: "@caller-b:matrix.org").map(\.roomID) == ["!bob-call:matrix.org"])
    }
    
    @Test("Resetting disconnects every account's services")
    func resetAllAccounts() {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        manager.addNewSession(makeUserSession(userID: "@alice:matrix.org"))
        
        callKitRoomRouting.store(roomID: "!alice-call:matrix.org", for: "@caller-a:matrix.org", userID: "@alice:matrix.org")
        callKitRoomRouting.store(roomID: "!bob-call:matrix.org", for: "@caller-b:matrix.org", userID: "@bob:matrix.org")
        
        manager.reset()
        
        #expect(Set(notificationManager.removeUserIDReceivedInvocations) == ["@alice:matrix.org", "@bob:matrix.org"])
        #expect(Set(liveLocationManager.removeUserIDReceivedInvocations) == ["@alice:matrix.org", "@bob:matrix.org"])
        // AGENT-PLATFORM (1.0.4): every account's Recents routing goes too.
        #expect(callKitRoomRouting.entries(for: "@caller-a:matrix.org").isEmpty)
        #expect(callKitRoomRouting.entries(for: "@caller-b:matrix.org").isEmpty)
    }
    
    @Test("A failed restore disconnects the account's services and reports its removal")
    func restorationFailure() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        userSessionStore.restoreUserSessionUserIDReturnValue = .failure(.failedRestoringLogin)
        callKitRoomRouting.store(roomID: "!alice-call:matrix.org", for: "@caller-a:matrix.org", userID: "@alice:matrix.org")
        
        let deferred = deferFulfillment(manager.callbacksPublisher) { $0 == .didRemoveAccount(userID: "@alice:matrix.org", error: .failedRestoringSession) }
        await manager.restoreSessions()
        try await deferred.fulfill()
        
        #expect(notificationManager.removeUserIDReceivedInvocations == ["@alice:matrix.org"])
        #expect(liveLocationManager.removeUserIDReceivedInvocations == ["@alice:matrix.org"])
        #expect(callKitRoomRouting.entries(for: "@caller-a:matrix.org").isEmpty, "AGENT-PLATFORM (1.0.4): its Recents routing went too")
    }
    
    @Test("Resuming and pausing the services reach every session")
    func resumeAndPauseServices() async {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        manager.addNewSession(UserSessionMock(.init(clientProxy: bobClientProxy)))
        
        await manager.resumeServices()
        #expect(aliceClientProxy.resumeServicesCallsCount == 1)
        #expect(bobClientProxy.resumeServicesCallsCount == 1)
        
        await manager.pauseServices()
        #expect(aliceClientProxy.pauseServicesCallsCount == 1)
        #expect(bobClientProxy.pauseServicesCallsCount == 1)
    }
    
    @Test("An auth error logs out only the account it belongs to, even when it isn't the active one")
    func authError() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        let bob = UserSessionMock(.init(clientProxy: bobClientProxy))
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        manager.addNewSession(bob)
        
        let bobDetails = await UserSessionDetails(remoteLogoutClientProxy: bobClientProxy)
        let deferred = deferFulfillment(manager.callbacksPublisher) { $0 == .didRemoveAccount(userID: "@bob:matrix.org", error: .remoteLogout(bobDetails)) }
        bob.callbacks.send(.didReceiveAuthError)
        try await deferred.fulfill()
        
        #expect(bobClientProxy.logoutCalled)
        #expect(!aliceClientProxy.logoutCalled)
        #expect(manager.userIDs == ["@alice:matrix.org"])
    }
    
    @Test("An auth error from a replaced session is ignored")
    func replacedSessionAuthError() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        let oldAliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        oldAliceClientProxy.clearCachesReturnValue = .success(())
        let oldAlice = UserSessionMock(.init(clientProxy: oldAliceClientProxy))
        manager.addNewSession(oldAlice)
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(makeUserSession(userID: "@alice:matrix.org"))
        await manager.clearCaches(userID: "@alice:matrix.org")
        
        let deferredFailure = deferFailure(manager.callbacksPublisher, timeout: .milliseconds(300)) { _ in true }
        oldAlice.callbacks.send(.didReceiveAuthError)
        try await deferredFailure.fulfill()
        
        #expect(manager.userIDs == ["@alice:matrix.org"])
    }
    
    @Test("The sessions are republished when one of their profiles or unread counts changes")
    func availableSessionsChanges() async throws {
        let manager = makeManager(userIDs: [])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let aliceProfile = CurrentValueSubject<UserProfile, Never>(.init(userID: "@alice:matrix.org", displayName: "Alice"))
        aliceClientProxy.userProfilePublisher = aliceProfile.asCurrentValuePublisher()
        let bobNotificationService = NotificationServiceMock(.init(userID: "@bob:matrix.org"))
        let bobUnreadCount = CurrentValueSubject<Int, Never>(0)
        bobNotificationService.badgeCountPublisher = bobUnreadCount.asCurrentValuePublisher()
        manager.addNewSession(UserSessionMock(.init(clientProxy: aliceClientProxy)))
        manager.addNewSession(UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@bob:matrix.org")), notificationService: bobNotificationService)))
        let availableSessions = manager.sessionsPublisher.map { $0.map(UserSessionDetails.init) }
        
        let profileUpdated = deferFulfillment(availableSessions) { $0.last?.userProfile.displayName == "Alice Liddell" }
        aliceProfile.send(.init(userID: "@alice:matrix.org", displayName: "Alice Liddell"))
        try await profileUpdated.fulfill()
        
        let unreadCountUpdated = deferFulfillment(availableSessions) { $0.first?.unreadCount == 3 }
        bobUnreadCount.send(3)
        try await unreadCountUpdated.fulfill()
    }
    
    @Test("Restoring loads the profiles of the other accounts, but leaves the active one's to the home screen")
    func profileLoading() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        let (bobProfileLoads, continuation) = AsyncStream<Void>.makeStream()
        bobClientProxy.loadUserProfileIfNeededClosure = {
            continuation.yield()
            return .success(())
        }
        let sessions = ["@alice:matrix.org": UserSessionMock(.init(clientProxy: aliceClientProxy)), "@bob:matrix.org": UserSessionMock(.init(clientProxy: bobClientProxy))]
        userSessionStore.restoreUserSessionUserIDClosure = { userID in sessions[userID].map { .success($0) } ?? .failure(.failedRestoringLogin) }
        let bobProfileLoaded = deferFulfillment(bobProfileLoads) { _ in true }
        
        await manager.restoreSessions()
        
        try await bobProfileLoaded.fulfill()
        #expect(!aliceClientProxy.loadUserProfileIfNeededCalled)
    }
    
    // MARK: - Helpers
    
    private func makeManager(userIDs: [String],
                             spiralAppPrivateStore: SpiralAppPrivateStore = SpiralAppPrivateStore(directory: UserSessionManagerTests.privateStoreDirectory()),
                             beforeRevokingToken: @escaping () async -> Void = { },
                             presenceSendTimeout: Duration = .seconds(2),
                             waitsForCachedRooms: Bool = false, // AGENT-PLATFORM (1.0.5)
                             cachedRoomsTimeout: Duration = .seconds(10)) -> UserSessionManager {
        userSessionStore.userIDs = userIDs
        return UserSessionManager(userSessionStore: userSessionStore,
                                  appSettings: appSettings,
                                  notificationManager: notificationManager,
                                  liveLocationManager: liveLocationManager,
                                  userSessionMigrator: userSessionMigrator,
                                  signposter: Signposter(),
                                  spiralAppPrivateStore: spiralAppPrivateStore,
                                  beforeRevokingToken: beforeRevokingToken,
                                  callKitRoomRouting: callKitRoomRouting,
                                  presenceSendTimeout: presenceSendTimeout,
                                  waitsForCachedRooms: { waitsForCachedRooms },
                                  cachedRoomsTimeout: cachedRoomsTimeout)
    }
    
    /// AGENT-PLATFORM (1.0.4, lane U): Alice restored and shown, with the services running.
    private func makeManagerShowingAlice(servicesRunning: Bool = true) async throws -> UserSessionManager {
        let manager = makeManager(userIDs: ["@alice:matrix.org"])
        if servicesRunning {
            await manager.resumeServices()
        }
        let alice = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@alice:matrix.org")),
                                          userSettings: appSettings.userSettings(for: "@alice:matrix.org")))
        userSessionStore.restoreUserSessionUserIDClosure = { _ in .success(alice) }
        await manager.restoreSessions()
        try #require(manager.activeSession?.clientProxy.userID == "@alice:matrix.org")
        return manager
    }
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    
    /// AGENT-PLATFORM (1.0.4): each test's own, never the app's.
    private static func privateStoreDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "spiral-private-\(UUID().uuidString)", directoryHint: .isDirectory)
    }
    
    private func makeUserSession(userID: String) -> UserSessionMock {
        UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: userID))))
    }
}

// MARK: - The cached rooms on a cold launch (AGENT-PLATFORM, 1.0.5)

extension UserSessionManagerTests {
    /// Alice, whose store holds `count` rooms that are still to be read: `read` publishes the first reading.
    private func makeAlice(storedRooms count: UInt?) -> (rooms: CurrentValueSubject<[RoomSummary], Never>, provider: RoomSummaryProviderMock) {
        let rooms = CurrentValueSubject<[RoomSummary], Never>([])
        let provider = RoomSummaryProviderMock(.init(state: .loading))
        provider.roomListPublisher = rooms.asCurrentValuePublisher()
        provider.statePublisher = .init(count.map { .loaded(totalNumberOfRooms: $0) } ?? .notLoaded)
        provider.hasReadRooms = false
        let session = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@alice:matrix.org", roomSummaryProvider: provider))))
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(session)
        return (rooms, provider)
    }
    
    @Test(arguments: [true, false])
    func theFirstAccountShowsOnceItsCachedRoomsAreRead(readsRooms: Bool) async throws {
        let (rooms, provider) = makeAlice(storedRooms: 2)
        let manager = makeManager(userIDs: ["@alice:matrix.org"], waitsForCachedRooms: true)
        let restore = Task { await manager.restoreSessions() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(manager.activeSession == nil, "shown before its rooms, the chats are drawn twice")
        
        // An empty reading (only spaces, only rooms it left) is the chats too: no waiting for the time limit.
        let start = ContinuousClock.now
        provider.hasReadRooms = true
        rooms.send(readsRooms ? .mockRooms : [])
        await restore.value
        #expect(manager.activeSession != nil)
        #expect(ContinuousClock.now - start < .seconds(5))
    }
    
    @Test
    func cachedRoomsThatDoNotComeHoldTheAccountBackOnlyBriefly() async {
        _ = makeAlice(storedRooms: 2)
        let manager = makeManager(userIDs: ["@alice:matrix.org"], waitsForCachedRooms: true, cachedRoomsTimeout: .milliseconds(200))
        let start = ContinuousClock.now
        
        await manager.restoreSessions()
        
        #expect(manager.activeSession != nil)
        #expect(ContinuousClock.now - start >= .milliseconds(200))
        #expect(ContinuousClock.now - start < .seconds(5))
    }
    
    /// Nothing cached or no rooms at all, and a launch that mustn't wait (a call, the background).
    @Test(arguments: [(nil, true), (0, true), (2, false)] as [(UInt?, Bool)])
    func nothingToWaitForShowsTheAccountAtOnce(storedRooms: UInt?, waits: Bool) async {
        _ = makeAlice(storedRooms: storedRooms)
        let manager = makeManager(userIDs: ["@alice:matrix.org"], waitsForCachedRooms: waits)
        let start = ContinuousClock.now
        
        await manager.restoreSessions()
        
        #expect(manager.activeSession != nil)
        #expect(ContinuousClock.now - start < .seconds(5), "the wait's limit here is 10 s")
    }
}

// AGENT-PLATFORM (1.0.4, lane U): in an extension, so the suite's body stays within SwiftLint's length.
extension UserSessionManagerTests {
    // MARK: - A sign-in flow's account (AGENT-PLATFORM, 1.0.4, lane BU round 4)
    
    /// A Settings flow's sign-in words belong to its account while that account is the one on screen: the flow reads
    /// that from the sessions the manager publishes (as `RootFlowCoordinator` hands them to the flows), active first.
    @Test("A sign-in flow's account is on screen exactly while the manager publishes it first")
    func aSignInFlowsAccountIsShownWhileTheManagerPublishesItFirst() {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let alice = makeUserSession(userID: "@alice:matrix.org")
        let bob = makeUserSession(userID: "@bob:matrix.org")
        manager.addNewSession(alice)
        manager.addNewSession(bob)
        let published = manager.sessionsPublisher.map { $0.map(UserSessionDetails.init) }
        let aliceFlow = SettingsFlowCoordinator.signInFlowAccount(for: alice, sessions: published)
        let bobFlow = SettingsFlowCoordinator.signInFlowAccount(for: bob, sessions: published)
        #expect(manager.activeSession?.clientProxy.userID == "@alice:matrix.org")
        #expect(!aliceFlow.isGone)
        #expect(bobFlow.isGone)
        
        manager.selectAccount(userID: "@bob:matrix.org", animated: false)
        #expect(aliceFlow.isGone, "a switch to Bob: Alice's words would land over Bob")
        #expect(!bobFlow.isGone)
        
        manager.selectAccount(userID: "@alice:matrix.org", animated: false)
        #expect(!aliceFlow.isGone)
        #expect(bobFlow.isGone)
    }
    
    // MARK: - An account signed in by a flow a route left (AGENT-PLATFORM, 1.0.4, lane U)
    
    @Test("A session added behind the account in front leaves it in front, unselected, and syncs only once its away went out")
    func aSessionAddedBehindSyncsAfterItsAway() async throws {
        let manager = try await makeManagerShowingAlice()
        let selections = SelectionRecorder(manager)
        let carolClientProxy = ClientProxyMock(.init(userID: "@carol:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: carolClientProxy)
        puts.hold(call: 0) // The away is slow to go out.
        
        manager.addSessionBehind(UserSessionMock(.init(clientProxy: carolClientProxy)), keepingInFront: "@alice:matrix.org")
        
        #expect(manager.activeSession?.clientProxy.userID == "@alice:matrix.org")
        #expect(manager.userIDs == ["@alice:matrix.org", "@carol:matrix.org"])
        #expect(selections.selectedUserIDs.isEmpty, "keeping the account in front announced a selection")
        try await puts.waitForCalls(1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!carolClientProxy.resumeServicesCalled, "it synced before its away went out: its first sync says online")
        puts.release()
        try await eventually { carolClientProxy.resumeServicesCalled }
        #expect(carolClientProxy.resumeServicesCalled)
        #expect(puts.presences == [.unavailable])
    }
    
    @Test("A session added behind an account signing out becomes the active one, and syncs only once its away went out")
    func aSessionAddedBehindASigningOutAccountSyncsAfterItsAway() async throws {
        let manager = try await makeManagerShowingAlice()
        let carolClientProxy = ClientProxyMock(.init(userID: "@carol:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: carolClientProxy)
        puts.hold(call: 0) // The away is slow to go out.
        
        manager.addSessionBehind(UserSessionMock(.init(clientProxy: carolClientProxy)), keepingInFront: nil)
        
        #expect(manager.activeSession?.clientProxy.userID == "@carol:matrix.org")
        try await puts.waitForCalls(1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!carolClientProxy.resumeServicesCalled, "it synced before its away went out: its first sync says online")
        puts.release()
        try await eventually { carolClientProxy.resumeServicesCalled }
        #expect(carolClientProxy.resumeServicesCalled)
        #expect(puts.presences == [.unavailable])
    }
    
    @Test("A sign-in is reserved from its check to its registration: a second of the same account is refused meanwhile")
    func aSignInIsReservedUntilRegistered() {
        let manager = makeManager(userIDs: [])
        
        #expect(manager.reserveSignIn(userID: "@carol:matrix.org"))
        #expect(!manager.reserveSignIn(userID: "@carol:matrix.org"), "a second flow signed in the same account meanwhile")
        
        manager.addNewSession(makeUserSession(userID: "@carol:matrix.org"))
        #expect(!manager.reserveSignIn(userID: "@carol:matrix.org"), "signed in now")
        manager.remove(userID: "@carol:matrix.org")
        #expect(manager.reserveSignIn(userID: "@carol:matrix.org"), "the registration didn't end the reservation")
    }
    
    @Test("A session added behind while the services are paused syncs at the next resume only once its away went out")
    func aSessionAddedBehindWhilePausedSyncsAfterItsAway() async throws {
        let manager = try await makeManagerShowingAlice(servicesRunning: false)
        let carolClientProxy = ClientProxyMock(.init(userID: "@carol:matrix.org"))
        let puts = PresencePUTs()
        puts.attach(to: carolClientProxy)
        puts.hold(call: 0)
        manager.addSessionBehind(UserSessionMock(.init(clientProxy: carolClientProxy)), keepingInFront: "@alice:matrix.org")
        try await puts.waitForCalls(1)
        #expect(!carolClientProxy.resumeServicesCalled, "synced while the services are paused")
        
        let resumed = Task { await manager.resumeServices() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!carolClientProxy.resumeServicesCalled, "synced before its away went out")
        puts.release()
        await resumed.value
        
        #expect(carolClientProxy.resumeServicesCalled)
    }
    
    @Test("A session added behind stays behind the account in front at the next launch")
    func aSessionAddedBehindStaysBehindAtRelaunch() async throws {
        appSettings.userSettings(for: "@alice:matrix.org").account.lastSelectedDate = .now.addingTimeInterval(-60) // Picked a while ago.
        let manager = try await makeManagerShowingAlice()
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org")),
                                          userSettings: appSettings.userSettings(for: "@carol:matrix.org")))
        
        manager.addSessionBehind(carol, keepingInFront: "@alice:matrix.org")
        
        // The app is killed and launched again: a new manager over the same accounts and settings.
        let relaunched = makeManager(userIDs: ["@carol:matrix.org", "@alice:matrix.org"])
        #expect(relaunched.userIDs == ["@alice:matrix.org", "@carol:matrix.org"], "the account added behind opens first after a relaunch")
    }
    
    @Test("A discarded sign-in is logged out, its stored credentials deleted, then its reservation ended")
    func aDiscardedSignInIsLoggedOutAndForgotten() async {
        let manager = makeManager(userIDs: [])
        let carolClientProxy = ClientProxyMock(.init(userID: "@carol:matrix.org"))
        #expect(manager.reserveSignIn(userID: "@carol:matrix.org"))
        var wasReservedAtDeletion = false
        userSessionStore.logoutUserIDClosure = { userID in
            wasReservedAtDeletion = !manager.reserveSignIn(userID: userID)
        }
        
        await manager.discardSignIn(UserSessionMock(.init(clientProxy: carolClientProxy)))
        
        #expect(wasReservedAtDeletion, "released before its credentials were deleted: a new sign-in could store its own meanwhile")
        #expect(carolClientProxy.logoutCalled)
        #expect(userSessionStore.logoutUserIDReceivedInvocations == ["@carol:matrix.org"])
        #expect(manager.reserveSignIn(userID: "@carol:matrix.org"))
        #expect(manager.userIDs.isEmpty)
    }
    
    @Test("Discarding a sign-in of an account that is registered, live or still restoring, touches nothing of it")
    func discardingARegisteredAccountsSignInDoesNothing() async {
        let manager = makeManager(userIDs: ["@dave:matrix.org"]) // Dave is signed in, restoring: no live session yet.
        let daveClientProxy = ClientProxyMock(.init(userID: "@dave:matrix.org"))
        await manager.discardSignIn(UserSessionMock(.init(clientProxy: daveClientProxy)))
        
        let carol = makeUserSession(userID: "@carol:matrix.org")
        manager.addNewSession(carol) // Carol is live.
        let otherCarolClientProxy = ClientProxyMock(.init(userID: "@carol:matrix.org"))
        await manager.discardSignIn(UserSessionMock(.init(clientProxy: otherCarolClientProxy)))
        
        #expect(!daveClientProxy.logoutCalled && !otherCarolClientProxy.logoutCalled, "a signed-in account was logged out")
        #expect(!userSessionStore.logoutUserIDCalled, "a signed-in account's credentials were deleted")
        #expect(manager.userIDs == ["@carol:matrix.org", "@dave:matrix.org"])
    }
    
    @Test("A session added behind an account in front that was never selected keeps that account first at the next launch")
    func aSessionAddedBehindAnUndatedAccountStaysBehind() async throws {
        let manager = try await makeManagerShowingAlice() // Never selected, as after upgrading from one account.
        #expect(appSettings.userSettings(for: "@alice:matrix.org").account.lastSelectedDate == nil)
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org")),
                                          userSettings: appSettings.userSettings(for: "@carol:matrix.org")))
        
        manager.addSessionBehind(carol, keepingInFront: "@alice:matrix.org")
        
        #expect(appSettings.userSettings(for: "@alice:matrix.org").account.lastSelectedDate != nil)
        #expect(appSettings.userSettings(for: "@carol:matrix.org").account.lastSelectedDate == nil)
        // Alphabetically Alice is first anyway: Aaron, added behind her, would not be without her date.
        let aaron = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@aaron:matrix.org")),
                                          userSettings: appSettings.userSettings(for: "@aaron:matrix.org")))
        manager.addSessionBehind(aaron, keepingInFront: "@alice:matrix.org")
        let relaunched = makeManager(userIDs: ["@aaron:matrix.org", "@carol:matrix.org", "@alice:matrix.org"])
        #expect(relaunched.userIDs.first == "@alice:matrix.org", "an account added behind opens first after a relaunch")
    }
    
    @Test("A session added with no account to keep in front becomes the active one, stamped as selected")
    func aSessionAddedWithNoAccountInFrontIsStamped() async throws {
        let manager = try await makeManagerShowingAlice()
        let carol = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@carol:matrix.org")),
                                          userSettings: appSettings.userSettings(for: "@carol:matrix.org")))
        
        manager.addSessionBehind(carol, keepingInFront: nil)
        
        #expect(manager.activeSession?.clientProxy.userID == "@carol:matrix.org")
        #expect(appSettings.userSettings(for: "@carol:matrix.org").account.lastSelectedDate != nil)
        let relaunched = makeManager(userIDs: ["@alice:matrix.org", "@carol:matrix.org"])
        #expect(relaunched.userIDs.first == "@carol:matrix.org")
    }
    
    @Test("A sign-in whose setup failed releases its reservation, so the account can be signed in again")
    func aFailedSignInReleasesItsReservation() {
        let manager = makeManager(userIDs: [])
        #expect(manager.reserveSignIn(userID: "@carol:matrix.org"))
        
        manager.releaseSignIn(userID: "@carol:matrix.org")
        
        #expect(manager.reserveSignIn(userID: "@carol:matrix.org"))
    }
}

/// Records the accounts reported as restored, in order.
private final class RestorationRecorder {
    private(set) var restoredUserIDs: [String] = []
    private var cancellable: AnyCancellable?
    
    init(_ manager: UserSessionManagerProtocol) {
        cancellable = manager.callbacksPublisher.sink { [weak self] callback in
            guard case .didRestoreSession(let userID) = callback else { return }
            self?.restoredUserIDs.append(userID)
        }
    }
}

/// AGENT-PLATFORM (1.0.4): counts the presence requests, which the mock answers off the main actor.
private final class PresenceRequestCounter: Sendable {
    let value = Mutex(0)
}

/// AGENT-PLATFORM (1.0.4, lane U): the accounts announced as selected, in order.
private final class SelectionRecorder {
    private(set) var selectedUserIDs: [String] = []
    private var cancellable: AnyCancellable?
    
    init(_ manager: UserSessionManagerProtocol) {
        cancellable = manager.callbacksPublisher.sink { [weak self] callback in
            guard case .didSelectAccount(let userID, _) = callback else { return }
            self?.selectedUserIDs.append(userID)
        }
    }
}

// AGENT-PLATFORM (1.0.4 R1, review N2): a failed sign-out request's restart (the Spiral account's deletion) that arrives
// during the teardown, before the logout's request, opens no stream for the session being removed.
extension UserSessionManagerTests {
    @Test
    func aRestartDuringTheTeardownOpensNoStream() async throws {
        let manager = makeManager(userIDs: [])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        let sdkSync = SpiralPlatformSyncSDKMock.overStandaloneCores()
        let platformSync = try #require(PlatformSync.overRecordedSync(sdkSync) { true })
        alice.platformSync = platformSync
        manager.addNewSession(alice)
        platformSync.start()
        platformSync.stopForASignOutRequest()

        var startsAtTheLogout: Int?
        let cancellable = manager.callbacksPublisher.sink { callback in
            if callback == .willRemoveAccount(userID: "@alice:matrix.org") {
                platformSync.startAgainAfterAFailedSignOutRequest()
            }
        }
        aliceClientProxy.pauseServicesClosure = { @MainActor in platformSync.startAgainAfterAFailedSignOutRequest() }
        aliceClientProxy.logoutClosure = { @MainActor in startsAtTheLogout = sdkSync.startInBackgroundCallsCount }

        await manager.logout(userID: "@alice:matrix.org")

        #expect(startsAtTheLogout == 1, "only the flow's own start, before the sign-out")
        #expect(sdkSync.startInBackgroundCallsCount == 1)
        cancellable.cancel()
    }
}

// AGENT-PLATFORM (1.0.4 R1, reviews L2 and round 5): a deletion the server took signs the account out through the
// manager, by its ID (`RootFlowCoordinator.signOutDeletedAccount`), even when the flow that asked for it was replaced
// meanwhile (an account switch and back while `DELETE /me` was out) or the session object was rebuilt.
extension UserSessionManagerTests {
    @Test
    func aDeletionAnsweredAfterItsFlowWasReplacedSignsTheAccountOut() async throws {
        let manager = makeManager(userIDs: [])
        let aliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        let sdkSync = SpiralPlatformSyncSDKMock.overStandaloneCores()
        let platformSync = try #require(PlatformSync.overRecordedSync(sdkSync) { true })
        alice.platformSync = platformSync
        manager.addNewSession(alice)
        platformSync.start()

        let answer = DeletionAnswer()
        let (viewModel, deletion, service) = makeDeletion(signingOutThrough: manager, platformSync: platformSync, answer: answer)
        let removals = RemovalRecorder(manager)
        let request = Task { await viewModel.deleteSpiralAccount(deletion) }
        try await eventually { service.deleteAccountCallsCount == 1 }

        platformSync.stop() // Another account's flow is shown,
        platformSync.start() // then this account's again, in a new flow.
        #expect(sdkSync.startInBackgroundCallsCount == 1, "closed while the request is out")

        let removed = deferFulfillment(manager.callbacksPublisher) { $0 == .didRemoveAccount(userID: "@alice:matrix.org", error: nil) }
        answer.open()
        await request.value
        try await removed.fulfill()

        #expect(aliceClientProxy.logoutCalled)
        platformSync.start()
        #expect(sdkSync.startInBackgroundCallsCount == 1, "ended by the logout: nothing opens it")
        try await Task.sleep(for: .milliseconds(200))
        #expect(removals.removed == ["@alice:matrix.org"], "one logout")
    }

    @Test
    func aDeletionAnsweredAfterTheSessionWasRebuiltSignsTheAccountOut() async throws {
        let manager = makeManager(userIDs: ["@alice:matrix.org", "@bob:matrix.org"])
        let oldAliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        oldAliceClientProxy.clearCachesReturnValue = .success(())
        manager.addNewSession(UserSessionMock(.init(clientProxy: oldAliceClientProxy)))
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org"))
        manager.addNewSession(UserSessionMock(.init(clientProxy: bobClientProxy)))

        let answer = DeletionAnswer()
        let (viewModel, deletion, service) = makeDeletion(signingOutThrough: manager, platformSync: nil, answer: answer)
        let request = Task { await viewModel.deleteSpiralAccount(deletion) }
        try await eventually { service.deleteAccountCallsCount == 1 }

        // The caches are cleared while the request is out: a new session object for the same account.
        let newAliceClientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(UserSessionMock(.init(clientProxy: newAliceClientProxy)))
        await manager.clearCaches(userID: "@alice:matrix.org")
        try #require(manager.session(for: "@alice:matrix.org")?.clientProxy === newAliceClientProxy)

        let removed = deferFulfillment(manager.callbacksPublisher) { $0 == .didRemoveAccount(userID: "@alice:matrix.org", error: nil) }
        answer.open()
        await request.value
        try await removed.fulfill()

        #expect(newAliceClientProxy.logoutCalled)
        #expect(!bobClientProxy.logoutCalled)
        #expect(manager.userIDs == ["@bob:matrix.org"])
    }

    /// The deletion screen of Alice's flow, whose `DELETE /me` waits for `answer`, signing out as the root does.
    // AGENT-PLATFORM (1.0.5, Q9 review): the backend erases the person in MAS before it answers, and the Matrix sync
    // runs on: its auth error while the request is out is the deletion, not «Device removed».
    @Test
    func anAuthErrorWhileTheDeletionIsOutIsNoRemoteLogout() async throws {
        let manager = makeManager(userIDs: [])
        let alice = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@alice:matrix.org"))))
        manager.addNewSession(alice)
        let answer = DeletionAnswer()
        let (viewModel, deletion, service) = makeDeletion(signingOutThrough: manager, platformSync: nil, answer: answer)
        let removals = RemovalRecorder(manager)
        var errors: [UserSessionManagerError?] = []
        let cancellable = manager.callbacksPublisher.sink { if case .didRemoveAccount(_, let error) = $0 { errors.append(error) } }
        let request = Task { await viewModel.deleteSpiralAccount(deletion) }
        try await eventually { service.deleteAccountCallsCount == 1 }
        
        alice.callbacks.send(.didReceiveAuthError) // MAS ended the session; the request isn't answered yet.
        try await eventually { !errors.isEmpty }
        answer.open()
        await request.value
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(errors == [nil], "the deletion was told as a remote logout")
        #expect(removals.removed == ["@alice:matrix.org"], "one logout")
        cancellable.cancel()
    }
    
    @Test
    func aFailedDeletionLeavesTheNextAuthErrorARemoteLogout() async throws {
        let manager = makeManager(userIDs: [])
        let alice = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@alice:matrix.org"))))
        manager.addNewSession(alice)
        let (viewModel, deletion, service) = makeDeletion(signingOutThrough: manager, platformSync: nil, answer: DeletionAnswer())
        service.deleteAccountClosure = { .failure(.forbidden) }
        
        await viewModel.deleteSpiralAccount(deletion)
        let deferred = deferFulfillment(manager.callbacksPublisher) { $0.isRemoteLogout(of: "@alice:matrix.org") }
        alice.callbacks.send(.didReceiveAuthError) // Later, from another device.
        try await deferred.fulfill()
    }
    
    private func makeDeletion(signingOutThrough manager: UserSessionManager,
                              platformSync: PlatformSync?,
                              answer: DeletionAnswer) -> (DeactivateAccountScreenViewModel, SpiralAccountDeletion, AgentPlatformServiceMock) {
        let service = AgentPlatformServiceMock()
        service.deleteAccountClosure = {
            await answer.wait()
            return .success(())
        }
        let authenticator = DeviceOwnerAuthenticatorMock()
        authenticator.authenticateReasonReturnValue = .authenticated
        let deletion = SpiralAccountDeletion(agentPlatformService: service,
                                             platformSync: platformSync,
                                             accountDeleted: { [weak manager] in
                                                 Task { await manager?.logout(userID: "@alice:matrix.org") }
                                             },
                                             authenticator: authenticator)
        // Nobody listens to the screen's actions: a deletion sends none.
        let viewModel = DeactivateAccountScreenViewModel(clientProxy: ClientProxyMock(.init(userID: "@alice:matrix.org")),
                                                         userIndicatorController: UserIndicatorControllerMock(),
                                                         spiralDeletion: deletion,
                                                         // As `RootFlowCoordinator` wires it (1.0.5, Q9 review).
                                                         setRemovalExpected: { [weak manager] expected in
                                                             manager?.setRemovalExpected(expected, userID: "@alice:matrix.org")
                                                         })
        return (viewModel, deletion, service)
    }
}

/// The accounts the manager removed, in order.
@MainActor
private final class RemovalRecorder {
    private(set) var removed: [String] = []
    private var cancellable: AnyCancellable?

    init(_ manager: UserSessionManager) {
        cancellable = manager.callbacksPublisher.sink { [weak self] callback in
            guard case .didRemoveAccount(let userID, _) = callback else { return }
            self?.removed.append(userID)
        }
    }
}

/// Holds `DELETE /me`'s answer until the test opens it.
@MainActor
private final class DeletionAnswer {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private extension UserSessionManagerCallback {
    /// Whether this says the server logged `userID` out (Element X 26.12.3: the error carries the account's details).
    func isRemoteLogout(of userID: String) -> Bool {
        if case let .didRemoveAccount(removedUserID, error?) = self { removedUserID == userID && error.isRemoteLogout } else { false }
    }
}
