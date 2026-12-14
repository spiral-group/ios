//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import Spiral
import Testing
import Version

@MainActor
struct UserSessionMigratorTests {
    var clientProxy: ClientProxyMock!
    var store: VolatileUserDefaults!
    var appSettings: AppSettings!
    var userSession: UserSessionMock!
    var migrator: UserSessionMigrator!
    
    @Test("An account is migrated from its last migrated version to the new version")
    mutating func migration() async {
        // Given an app last run on 26.12.1 and an account migrated to 26.12.1.
        setupMigrator(newVersion: Version(27, 1, 2), oldAppVersion: Version(26, 12, 1), lastAccountVersionMigrated: "26.12.1")
        
        // When migrating the account to 27.1.2.
        await migrator.migrate(userSession)
        
        // Then it should be migrated and marked as migrated to 27.1.2.
        #expect(clientProxy.optimizeStoresCalled)
        #expect(userSession.userSettings.account.lastVersionMigrated == "27.1.2")
    }
    
    @Test("An account without a migrated version is given the version the app last ran, then migrated from it")
    mutating func migratingToAccountSettingsVersion() async {
        // Given an app last run on 26.10.4 and an account that has never been migrated.
        setupMigrator(oldAppVersion: Version(26, 10, 4), lastAccountVersionMigrated: nil)
        
        // When migrating the account.
        await migrator.migrate(userSession)
        
        // Then it should be migrated from 26.10.4 and marked as migrated to 26.11.2.
        #expect(clientProxy.optimizeStoresCalled)
        #expect(userSession.userSettings.account.lastVersionMigrated == "26.11.2")
    }
    
    // AGENT-PLATFORM (1.0.3): Spiral takes the app's last version without upstream's 26.11.2 check (it compares an
    // Element X release with our 1.0.x), and the thresholds follow the account's `UpstreamMigrationBaseline` marker.
    @Test("An account without a migrated version isn't migrated when the app last ran this build")
    mutating func migrationWithoutAccountVersion() async {
        // Given an app last run on 26.11.2 and an account that has never been migrated.
        setupMigrator(oldAppVersion: Version(26, 11, 2), lastAccountVersionMigrated: nil)
        
        // When migrating the account.
        await migrator.migrate(userSession)
        
        // Then nothing should be migrated and the account should take the app's last version.
        #expect(!clientProxy.optimizeStoresCalled)
        #expect(userSession.userSettings.account.lastVersionMigrated == "26.11.2")
    }
    
    @Test("An account already migrated to the new version isn't migrated again")
    mutating func repeatedMigration() async {
        // Given an app last run on 26.10.4 and an account already migrated to 26.11.2.
        setupMigrator(oldAppVersion: Version(26, 10, 4), lastAccountVersionMigrated: "26.11.2")
        
        // When migrating the account.
        await migrator.migrate(userSession)
        
        // Then nothing should be migrated.
        #expect(!clientProxy.optimizeStoresCalled)
    }
    
    @Test("Marking an account as migrated stores the new version")
    mutating func markingAsMigrated() {
        // Given a freshly installed app and an account that has never been migrated.
        setupMigrator(oldAppVersion: nil, lastAccountVersionMigrated: nil)
        
        // When marking the account as migrated.
        migrator.markAsMigrated(userSession)
        
        // Then the account should be marked as migrated to 26.11.2.
        #expect(userSession.userSettings.account.lastVersionMigrated == "26.11.2")
    }
    
    // MARK: - Spiral's versions (1.0.3)
    
    // AGENT-PLATFORM (1.0.3): our 1.0.x is below every Element X threshold, so the thresholds follow the account's
    // `UpstreamMigrationBaseline` marker and `lastVersionMigrated` only says the account hasn't met this build yet.
    @Test("A 1.0.x update of an account migrated to 26.10.8 runs none of the older upstream migrations")
    mutating func spiralUpdateWithAccountMarker() async {
        // Given 1.0.2's account, marked as having run 26.10.8's migrations, with an app-wide value 26.10.3 would move.
        setupMigrator(newVersion: Version(1, 0, 3), oldAppVersion: Version(1, 0, 2), lastAccountVersionMigrated: "1.0.2")
        userSession.userSettings.account.upstreamMigrationsVersion = "26.10.8"
        store.set(false, forKey: "enableNotifications")
        appSettings.hasSeenNewSoundBanner = true
        
        // When migrating the account to 1.0.3.
        await migrator.migrate(userSession)
        
        // Then only the store housekeeping for a new build runs: no sync reset, banner or settings move.
        #expect(clientProxy.optimizeStoresCalled)
        #expect(!clientProxy.expireSyncSessionsCalled)
        #expect(appSettings.hasSeenNewSoundBanner)
        #expect(userSession.userSettings.account.enableNotifications)
        #expect(store.object(forKey: "enableNotifications") != nil)
        #expect(userSession.userSettings.account.lastVersionMigrated == "1.0.3")
        #expect(userSession.userSettings.account.upstreamMigrationsVersion == UpstreamMigrationBaseline.syncedRelease.description)
    }
    
    @Test("An account without a marker starts from the install's fallback, so 26.8.1 runs the 26.10.x migrations")
    mutating func spiralUpdateFromFallback() async {
        // Given 1.0.1's account, without its own marker, on an install whose fallback is 26.8.1.
        setupMigrator(newVersion: Version(1, 0, 3), oldAppVersion: Version(1, 0, 1), lastAccountVersionMigrated: "1.0.1")
        appSettings.upstreamAccountMigrationsFallback = "26.8.1"
        store.set(false, forKey: "enableNotifications")
        
        // When migrating the account to 1.0.3.
        await migrator.migrate(userSession)
        
        // Then the 26.10.x migrations run (26.10.3 moves the notifications switch into the account), not older ones.
        #expect(clientProxy.optimizeStoresCalled)
        #expect(!clientProxy.expireSyncSessionsCalled)
        #expect(!userSession.userSettings.account.enableNotifications)
        #expect(store.object(forKey: "enableNotifications") == nil)
        #expect(userSession.userSettings.account.upstreamMigrationsVersion == UpstreamMigrationBaseline.syncedRelease.description)
    }
    
    @Test("Migrating writes the account's upstream marker")
    mutating func migrationWritesTheMarker() async {
        setupMigrator(newVersion: Version(1, 0, 3), oldAppVersion: Version(1, 0, 2), lastAccountVersionMigrated: "1.0.2")
        userSession.userSettings.account.upstreamMigrationsVersion = "26.10.8"
        
        await migrator.migrate(userSession)
        
        #expect(userSession.userSettings.account.upstreamMigrationsVersion == UpstreamMigrationBaseline.syncedRelease.description)
    }
    
    @Test("Marking a new account as migrated writes its upstream marker")
    mutating func markingAsMigratedWritesTheMarker() {
        setupMigrator(newVersion: Version(1, 0, 3), oldAppVersion: nil, lastAccountVersionMigrated: nil)
        #expect(userSession.userSettings.account.upstreamMigrationsVersion == nil)
        
        migrator.markAsMigrated(userSession)
        
        #expect(userSession.userSettings.account.lastVersionMigrated == "1.0.3")
        #expect(userSession.userSettings.account.upstreamMigrationsVersion == UpstreamMigrationBaseline.syncedRelease.description)
    }
    
    // MARK: - Private
    
    mutating func setupMigrator(newVersion: Version = Version(26, 11, 2), oldAppVersion: Version?, lastAccountVersionMigrated: String?) {
        clientProxy = ClientProxyMock(.init())
        clientProxy.optimizeStoresReturnValue = .success(())
        
        store = VolatileUserDefaults()
        appSettings = AppSettings(store: store)
        userSession = UserSessionMock(.init(clientProxy: clientProxy, userSettings: appSettings.userSettings(for: "@alice:matrix.org")))
        userSession.userSettings.account.lastVersionMigrated = lastAccountVersionMigrated
        
        migrator = UserSessionMigrator(newVersion: newVersion,
                                       oldAppVersion: oldAppVersion,
                                       appSettings: appSettings,
                                       appMediator: AppMediatorMock(.init()))
    }
}
