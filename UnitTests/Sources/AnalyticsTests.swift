//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import Spiral
import Testing

@MainActor
final class AnalyticsTests {
    private let appSettings: AppSettings
    private let analytics: AnalyticsServiceProtocol
    private let analyticsClient: AnalyticsClientMock
    
    init() {
        appSettings = AppSettings.volatile()
        
        analyticsClient = AnalyticsClientMock()
        analyticsClient.isRunning = false
        analytics = AnalyticsService(client: analyticsClient, appSettings: appSettings)
    }
    
    @Test(.requiresAnalyticsSDK) // AGENT-PLATFORM (Brief 0067, 0078)
    func analyticsPromptNewUser() {
        // Given a fresh install of the app (without PostHog analytics having been set).
        // When the user is prompted for analytics.
        let showPrompt = analytics.shouldShowAnalyticsPrompt
        
        // Then the prompt should be shown.
        #expect(showPrompt, "A prompt should be shown for a new user.")
    }
    
    @Test("The prompt isn't shown again once the user declined")
    func analyticsPromptUserDeclinedPostHog() {
        // Given an existing install of the app where the user previously declined PostHog
        appSettings.analyticsConsentState = .optedOut
        
        // When the user is prompted for analytics
        let showPrompt = analytics.shouldShowAnalyticsPrompt
        
        // Then no prompt should be shown.
        #expect(!showPrompt, "A prompt should not be shown any more.")
    }
    
    @Test("The prompt isn't shown again once the user accepted")
    func analyticsPromptUserAcceptedPostHog() {
        // Given an existing install of the app where the user previously accepted PostHog
        appSettings.analyticsConsentState = .optedIn
        
        // When the user is prompted for analytics
        let showPrompt = analytics.shouldShowAnalyticsPrompt
        
        // Then no prompt should be shown.
        #expect(!showPrompt, "A prompt should not be shown any more.")
    }
    
    @Test("Analytics are disabled on a fresh install")
    func analyticsPromptNotDisplayed() {
        // Given a fresh install of the app Analytics should be disabled
        #expect(appSettings.analyticsConsentState == .unknown)
        #expect(!analytics.isEnabled)
        #expect(!analyticsClient.startAnalyticsConfigurationCalled)
    }
    
    @Test("Opting out disables analytics and stops the client")
    func analyticsOptOut() {
        // Given a fresh install of the app (without PostHog analytics having been set).
        // When analytics is opt-out
        analytics.optOut()
        // Then analytics should be disabled
        #expect(appSettings.analyticsConsentState == .optedOut)
        #expect(!analytics.isEnabled)
        #expect(!analyticsClient.isRunning)
        // Analytics client should have been stopped
        #expect(analyticsClient.stopCalled)
    }
    
    @Test(.requiresAnalyticsSDK) // AGENT-PLATFORM (Brief 0067, 0078)
    func analyticsOptIn() {
        // Given a fresh install of the app (without PostHog analytics having been set).
        // When analytics is opt-in
        analytics.optIn()
        // The analytics should be enabled
        #expect(appSettings.analyticsConsentState == .optedIn)
        #expect(analytics.isEnabled)
        // Analytics client should have been started
        #expect(analyticsClient.startAnalyticsConfigurationCalled)
    }
    
    @Test("Starting does nothing when the user declined")
    func analyticsStartIfNotEnabled() {
        // Given an existing install of the app where the user previously declined the tracking
        appSettings.analyticsConsentState = .optedOut
        // Analytics should not start
        #expect(!analytics.isEnabled)
        analytics.startIfEnabled()
        #expect(!analyticsClient.startAnalyticsConfigurationCalled)
    }
    
    @Test(.requiresAnalyticsSDK) // AGENT-PLATFORM (Brief 0067, 0078)
    func analyticsStartIfEnabled() {
        // Given an existing install of the app where the user previously accepted the tracking
        appSettings.analyticsConsentState = .optedIn
        // Analytics should start
        #expect(analytics.isEnabled)
        analytics.startIfEnabled()
        #expect(analyticsClient.startAnalyticsConfigurationCalled)
    }
    
    @Test(.requiresAnalyticsSDK) // AGENT-PLATFORM (Brief 0067, 0078)
    func resetConsentState() {
        // Given an existing install of the app where the user previously accpeted the tracking
        appSettings.analyticsConsentState = .optedIn
        #expect(!analytics.shouldShowAnalyticsPrompt)
        
        // When forgetting analytics consents
        analytics.resetConsentState()
        
        // Then the analytics prompt should be presented again
        #expect(appSettings.analyticsConsentState == .unknown)
        #expect(analytics.shouldShowAnalyticsPrompt)
    }
}
