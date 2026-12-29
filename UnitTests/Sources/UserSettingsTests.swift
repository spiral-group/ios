//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
@testable import Spiral
import Testing

struct UserSettingsTests {
    private let store = VolatileUserDefaults()
    private let appSettings: AppSettings
    private let aliceSettings: UserSettings
    private let bobSettings: UserSettings
    
    init() {
        appSettings = AppSettings(store: store)
        aliceSettings = appSettings.userSettings(for: "@alice:example.com")
        bobSettings = appSettings.userSettings(for: "@bob:example.com")
    }
    
    @Test
    func accountSettingsAreScopedToAccount() {
        // Given settings for two different accounts.
        #expect(aliceSettings.account.searchBreadcrumbs.isEmpty)
        #expect(bobSettings.account.searchBreadcrumbs.isEmpty)
        
        // When updating an account setting for Alice.
        aliceSettings.account.searchBreadcrumbs = [.query("Alice")]
        
        // Then only Alice should see the change.
        #expect(aliceSettings.account.searchBreadcrumbs == [.query("Alice")])
        #expect(bobSettings.account.searchBreadcrumbs.isEmpty)
    }
    
    // AGENT-PLATFORM (1.0.4): the feed's last answer is the account's own, and goes with it.
    @Test
    func theFeedsAnswerIsScopedToAccount() {
        aliceSettings.account.feedIsOn = true
        bobSettings.account.feedIsOn = false
        #expect(appSettings.userSettings(for: "@alice:example.com").account.feedIsOn == true)
        #expect(appSettings.userSettings(for: "@bob:example.com").account.feedIsOn == false)
        
        aliceSettings.account.reset()
        
        #expect(appSettings.userSettings(for: "@alice:example.com").account.feedIsOn == nil)
        #expect(appSettings.userSettings(for: "@bob:example.com").account.feedIsOn == false)
        #expect(!bobSettings.account.isReset)
    }
    
    // AGENT-PLATFORM (Brief 0083 L1b): hasRunNotificationPermissionsOnboarding stands in for
    // hasSignedInBefore, which went with Element Classic's import.
    @Test
    func appSettingsAreShared() {
        // Given settings for two different accounts.
        #expect(!appSettings.hasRunNotificationPermissionsOnboarding)
        #expect(!aliceSettings.app.hasRunNotificationPermissionsOnboarding)
        #expect(!bobSettings.app.hasRunNotificationPermissionsOnboarding)
        
        // When updating an app setting through Alice's settings.
        aliceSettings.app.hasRunNotificationPermissionsOnboarding = true
        
        // Then the change should be seen by the app and every account.
        #expect(appSettings.hasRunNotificationPermissionsOnboarding)
        #expect(aliceSettings.app.hasRunNotificationPermissionsOnboarding)
        #expect(bobSettings.app.hasRunNotificationPermissionsOnboarding)
    }
    
    @Test
    func migrateAppSettingsValueToAccountSettings() throws {
        // Given a store containing values saved under the keys previously used by the app settings.
        // These keys are hardcoded so that renaming a property breaks this test instead of the migration.
        store.set(true, forKey: "hasRunIdentityConfirmationOnboarding")
        try store.set(JSONEncoder().encode([SearchBreadcrumb.query("Alice")]), forKey: "searchBreadcrumbs")
        #expect(store.object(forKey: "hasRunIdentityConfirmationOnboarding") != nil)
        #expect(store.object(forKey: "searchBreadcrumbs") != nil)
        #expect(!aliceSettings.account.hasRunIdentityConfirmationOnboarding)
        #expect(aliceSettings.account.searchBreadcrumbs.isEmpty)
        
        // When migrating those values into Alice's account settings.
        aliceSettings.account.migrateAppSettingsValue(\.hasRunIdentityConfirmationOnboardingKey)
        aliceSettings.account.migrateAppSettingsValue(\.searchBreadcrumbsKey)
        
        // Then the values should belong to Alice only.
        #expect(aliceSettings.account.hasRunIdentityConfirmationOnboarding)
        #expect(aliceSettings.account.searchBreadcrumbs == [.query("Alice")])
        #expect(!bobSettings.account.hasRunIdentityConfirmationOnboarding)
        #expect(bobSettings.account.searchBreadcrumbs.isEmpty)
        #expect(store.object(forKey: "hasRunIdentityConfirmationOnboarding") == nil)
        #expect(store.object(forKey: "searchBreadcrumbs") == nil)
    }
    
    @Test
    func resetSessionSpecificSettings() {
        // Given app settings and account settings for two different accounts.
        appSettings.hasRunNotificationPermissionsOnboarding = true
        aliceSettings.account.hasRunIdentityConfirmationOnboarding = true
        aliceSettings.account.searchBreadcrumbs = [.query("Alice")]
        bobSettings.account.hasRunIdentityConfirmationOnboarding = true
        bobSettings.account.searchBreadcrumbs = [.query("Bob")]
        #expect(appSettings.hasRunNotificationPermissionsOnboarding)
        #expect(aliceSettings.account.hasRunIdentityConfirmationOnboarding)
        #expect(aliceSettings.account.searchBreadcrumbs == [.query("Alice")])
        #expect(bobSettings.account.hasRunIdentityConfirmationOnboarding)
        #expect(bobSettings.account.searchBreadcrumbs == [.query("Bob")])
        
        // When resetting Alice's session specific settings.
        aliceSettings.account.reset()
        
        // Then only Alice's account settings should be reset.
        #expect(!aliceSettings.account.hasRunIdentityConfirmationOnboarding)
        #expect(aliceSettings.account.searchBreadcrumbs.isEmpty)
        #expect(bobSettings.account.hasRunIdentityConfirmationOnboarding)
        #expect(bobSettings.account.searchBreadcrumbs == [.query("Bob")])
        #expect(appSettings.hasRunNotificationPermissionsOnboarding)
    }
    
    /// AGENT-PLATFORM (1.0.5): the «Not now» to AI over call translation is the account's and goes with it.
    @Test
    func theNotNowToAIGoesWithTheAccount() {
        aliceSettings.account.callTranslationNotNowVersion = "v1"
        bobSettings.account.callTranslationNotNowVersion = "v1"
        
        aliceSettings.account.reset()
        
        #expect(aliceSettings.account.callTranslationNotNowVersion == nil)
        #expect(bobSettings.account.callTranslationNotNowVersion == "v1")
    }
}
