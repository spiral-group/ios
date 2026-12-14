//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
@testable import Spiral
import Testing

@MainActor
struct SettingsScreenViewModelTests {
    private var clientProxy: ClientProxyMock!
    private var viewModel: SettingsScreenViewModelProtocol!
    private var context: SettingsScreenViewModelType.Context {
        viewModel.context
    }
    
    // MARK: - User status
    
    @Test("Picking a status, entering a custom one and cancelling update the status row")
    mutating func statusPickerFlow() {
        // Given a screen where no status has been set.
        setupViewModel()
        #expect(!context.viewState.bindings.isPresentingStatusPicker)
        #expect(!context.viewState.bindings.isShowingCustomStatusField)
        #expect(context.viewState.userStatusRowMode == .pickStatusButton)
        
        // When choosing to pick a status.
        context.send(viewAction: .userStatus(.pickStatus))
        
        // Then the status picker should be presented.
        #expect(context.viewState.bindings.isPresentingStatusPicker)
        #expect(!context.viewState.bindings.isShowingCustomStatusField)
        #expect(context.viewState.userStatusRowMode == .pickStatusButton)
        
        // When choosing to enter a custom status.
        context.send(viewAction: .userStatus(.customStatus))
        
        // Then the picker should be dismissed and the custom status field shown.
        #expect(!context.viewState.bindings.isPresentingStatusPicker)
        #expect(context.viewState.bindings.isShowingCustomStatusField)
        #expect(context.viewState.userStatusRowMode == .customStatusInput(emoji: "😄"))
        
        // When cancelling.
        context.send(viewAction: .userStatus(.cancel))
        
        // Then all status editing should be dismissed.
        #expect(!context.viewState.bindings.isPresentingStatusPicker)
        #expect(!context.viewState.bindings.isShowingCustomStatusField)
        #expect(context.viewState.userStatusRowMode == .pickStatusButton)
    }
    
    @Test("Setting and clearing a status call the matching endpoints")
    mutating func persistingStatus() async throws {
        // Given a screen where no status has been set or removed yet.
        setupViewModel()
        #expect(clientProxy.setUserStatusCallsCount == 0)
        #expect(clientProxy.clearUserStatusCallsCount == 0)
        
        // When setting a status.
        let status = UserStatus.Raw(text: "Away", emoji: "🌴")
        let (setStream, setContinuation) = AsyncStream<UserStatus.Raw>.makeStream()
        clientProxy.setUserStatusClosure = {
            setContinuation.yield($0)
            return .success(())
        }
        let statusSet = deferFulfillment(setStream) { _ in true }
        context.send(viewAction: .userStatus(.set(status)))
        
        // Then only the set endpoint should be called, with the chosen status.
        #expect(try await statusSet.fulfill() == status)
        #expect(clientProxy.setUserStatusCallsCount == 1)
        #expect(clientProxy.clearUserStatusCallsCount == 0)
        
        // When clearing the status.
        let (removeStream, removeContinuation) = AsyncStream<Void>.makeStream()
        clientProxy.clearUserStatusClosure = {
            removeContinuation.yield()
            return .success(())
        }
        let statusRemoved = deferFulfillment(removeStream) { _ in true }
        context.send(viewAction: .userStatus(.clear))
        
        // Then the clear user status endpoint should be called.
        try await statusRemoved.fulfill()
        #expect(clientProxy.clearUserStatusCallsCount == 1)
        #expect(clientProxy.setUserStatusCallsCount == 1)
    }
    
    @Test("Clearing a call status calls only the clear endpoint")
    mutating func clearCallStatus() async throws {
        // Given a screen where the user has a call status set.
        let callStatus = UserStatus.mockCall
        setupViewModel(status: callStatus)
        #expect(!clientProxy.clearUserStatusCalled)
        #expect(!clientProxy.setUserStatusCalled)
        
        // When clearing the status.
        let (removeStream, removeContinuation) = AsyncStream<Void>.makeStream()
        clientProxy.clearUserStatusClosure = {
            removeContinuation.yield()
            return .success(())
        }
        let statusRemoved = deferFulfillment(removeStream) { _ in true }
        context.send(viewAction: .userStatus(.clear))
        
        // Then the clear user status endpoint should be called.
        try await statusRemoved.fulfill()
        #expect(clientProxy.clearUserStatusCallsCount == 1)
        #expect(!clientProxy.setUserStatusCalled)
    }
    
    @Test("An existing status is shown in the status row")
    mutating func showsExistingStatus() throws {
        // Given a screen where the user has a status set.
        let status = UserStatus.mockHoliday
        setupViewModel(status: status)
        
        // Then that status should be shown.
        let displayedStatus = try #require(status.displayed)
        #expect(context.viewState.userStatusRowMode == .showingStatus(displayedStatus))
    }
    
    // AGENT-PLATFORM (DECISIONS 2026-11-30, «User status on in 1.0.4, without the automatic «in a call»»).
    @Test("The status row shows when the homeserver supports user status")
    mutating func statusRowShownWhenSupported() async throws {
        setupViewModel(isUserStatusSupported: .success(true))
        
        let shown = deferFulfillment(context.observe(\.viewState.showUserStatusInput)) { $0 }
        try await shown.fulfill()
    }
    
    @Test("The status row stays hidden when the homeserver doesn't support user status, or the check fails",
          arguments: [false, true])
    mutating func statusRowHiddenWhenUnsupported(checkFails: Bool) async throws {
        let (checked, checkedContinuation) = AsyncStream<Void>.makeStream()
        setupViewModel(isUserStatusSupported: checkFails ? .failure(.sdkError(ClientProxyMockError.generic)) : .success(false))
        // The screen loads the profile right after the check, so that call means the answer was read.
        clientProxy.loadUserProfileIfNeededClosure = {
            checkedContinuation.yield()
            return .success(())
        }
        
        try await deferFulfillment(checked) { _ in true }.fulfill()
        await Task.yield()
        
        #expect(clientProxy.isUserStatusSupportedCallsCount == 1)
        #expect(!context.viewState.showUserStatusInput)
    }
    
    @Test("Selecting a custom status emoji shows it, and cancelling resets it to the default")
    mutating func selectingCustomStatusEmoji() async throws {
        // Given a custom status field showing the default emoji.
        setupViewModel()
        context.send(viewAction: .userStatus(.customStatus))
        #expect(context.viewState.userStatusRowMode == .customStatusInput(emoji: "😄"))
        
        // When selecting an emoji from the picker.
        try await selectCustomStatusEmoji("🎉")
        
        // Then the custom status field should show the selected emoji.
        #expect(context.viewState.userStatusRowMode == .customStatusInput(emoji: "🎉"))
        
        // When cancelling and returning to the custom status field.
        context.send(viewAction: .userStatus(.cancel))
        context.send(viewAction: .userStatus(.customStatus))
        
        // Then the emoji should have been reset to the default.
        #expect(context.viewState.userStatusRowMode == .customStatusInput(emoji: "😄"))
    }
    
    @Test("Reporting a bug sends the report bug action")
    mutating func reportBug() async throws {
        setupViewModel()
        
        let deferred = deferFulfillment(viewModel.actions) { $0.isReportBug }
        context.send(viewAction: .reportBug)
        try await deferred.fulfill()
    }
    
    @Test("Opening analytics sends the analytics action")
    mutating func analytics() async throws {
        setupViewModel()
        
        let deferred = deferFulfillment(viewModel.actions) { $0.isAnalytics }
        context.send(viewAction: .analytics)
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (decision 187): Encryption moved into the Security hub;
    // Element's recovery nudge stays visible on the hub's row.
    @Test
    mutating func securityRowCarriesTheRecoveryBadge() async throws {
        setupViewModel(securityState: .init(verificationState: .verified, recoveryState: .disabled))
        let badged = deferFulfillment(context.observe(\.viewState.showSecuritySectionBadge)) { $0 }
        try await badged.fulfill()
        
        setupViewModel(securityState: .init(verificationState: .verified, recoveryState: .enabled))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!context.viewState.showSecuritySectionBadge)
    }
    
    // AGENT-PLATFORM (decision 187).
    @Test
    mutating func hubRowsOpenTheirScreens() async throws {
        setupViewModel()
        
        let security = deferFulfillment(viewModel.actions) { $0.isSecurity }
        context.send(viewAction: .security)
        try await security.fulfill()
        
        let privacy = deferFulfillment(viewModel.actions) { $0.isPrivacy }
        context.send(viewAction: .privacy)
        try await privacy.fulfill()
        
        let appearance = deferFulfillment(viewModel.actions) { $0.isAppearanceAndMedia }
        context.send(viewAction: .appearanceAndMedia)
        try await appearance.fulfill()
    }
    
    @Test("Logging out sends the logout action")
    mutating func logout() async throws {
        setupViewModel()
        
        let deferred = deferFulfillment(viewModel.actions) { $0.isLogout }
        context.send(viewAction: .logout)
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (decision 187): no add account row — Spiral's Settings keeps its own menu.
    
    // AGENT-PLATFORM (1.0.3, operator 2026-11-19): the bar shares the owner's own spiral.md link.
    @Test
    mutating func shareLinkIsTheOwnersSpiralLink() throws {
        setupViewModel(userID: "@alice:\(SpiralLink.serverName)")
        
        let shareLink = try #require(context.viewState.shareLink)
        #expect(shareLink.absoluteString == "https://\(SpiralLink.serverName)/@alice")
        #expect(shareLink == SpiralLink(userID: "@alice:\(SpiralLink.serverName)")?.webURL)
    }
    
    @Test
    mutating func noShareLinkForAnIDOnAnotherServer() {
        setupViewModel(userID: "@alice:example.com")
        
        #expect(context.viewState.shareLink == nil)
    }
    
    // MARK: - Accounts (AGENT-PLATFORM, 1.0.4, multi-account; operator 2026-11-30, concept A «Others only»)
    
    @Test("Settings lists the other signed-in accounts, never the shown one: the profile card is it")
    mutating func accountsListed() async throws {
        setupViewModel(userID: Self.alice, userSettings: UserSettings.mock(), otherAccountUserIDs: [Self.studio, Self.bob])
        
        #expect(context.viewState.otherAccounts.map(\.userID) == [Self.studio, Self.bob])
    }
    
    @Test("The first state already lists the accounts, so the list has nothing to pop in")
    mutating func accountsListedFromTheFirstState() {
        setupViewModel(userID: Self.alice, userSettings: UserSettings.mock(), otherAccountUserIDs: [Self.studio, Self.bob])
        
        #expect(context.viewState.otherAccounts.map(\.userID) == [Self.studio, Self.bob])
    }
    
    @Test("With two accounts, Settings lists the other one with its unread count")
    mutating func accountsListTheOtherWithItsUnread() async throws {
        let sessions = setupViewModelWithSessions(userSettings: UserSettings.mock())
        
        let listed = deferFulfillment(context.observe(\.viewState.otherAccounts)) { $0.map(\.userID) == [Self.studio] }
        sessions.send([sessions.value[0], UserSessionDetails(userProfile: .init(userID: Self.studio), unreadCount: 3, mediaProvider: MediaProviderMock(.init()))])
        try await listed.fulfill()
        
        #expect(context.viewState.otherAccounts.map(\.unreadCount) == [3])
    }
    
    @Test("An account signed out leaves the list")
    mutating func accountsFollowARemoval() async throws {
        let sessions = setupViewModelWithSessions(userSettings: UserSettings.mock())
        
        let removed = deferFulfillment(context.observe(\.viewState.otherAccounts)) { $0.map(\.userID) == [Self.bob] }
        sessions.send(sessions.value.filter { $0.userID != Self.studio })
        try await removed.fulfill()
    }
    
    @Test("A new name shows on the profile card for the shown account and in the list for another, which stays without the shown one")
    mutating func accountsFollowProfileChanges() async throws {
        let userSettings = UserSettings.mock()
        let profile = CurrentValueSubject<UserProfile, Never>(UserProfile(userID: Self.alice, displayName: "Alice"))
        let sessions = setupViewModelWithSessions(userSettings: userSettings, profile: profile)
        
        let renamedShown = deferFulfillment(context.observe(\.viewState.userProfile)) { $0.displayName == "Alice L." }
        profile.send(UserProfile(userID: Self.alice, displayName: "Alice L."))
        try await renamedShown.fulfill()
        
        let renamedOther = deferFulfillment(context.observe(\.viewState.otherAccounts)) { $0.last?.userProfile.displayName == "Robert" }
        sessions.send(Array(sessions.value.dropLast()) + [UserSessionDetails(userProfile: UserProfile(userID: Self.bob, displayName: "Robert"),
                                                                            unreadCount: 0,
                                                                            mediaProvider: MediaProviderMock(.init()))])
        try await renamedOther.fulfill()
        #expect(context.viewState.otherAccounts.map(\.userID) == [Self.studio, Self.bob])
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account iOS-6)
    @Test("With one account, no other accounts are listed")
    mutating func accountsListedWithOneAccount() {
        setupViewModel(userID: Self.alice, userSettings: UserSettings.mock(), otherAccountUserIDs: [])
        
        #expect(context.viewState.otherAccounts.isEmpty)
    }
    
    @Test("Tapping another account in Settings asks to switch to it")
    mutating func accountsSwitch() async throws {
        setupViewModel(userID: Self.alice, otherAccountUserIDs: [Self.studio])
        
        let deferred = deferFulfillment(viewModel.actions) { $0.switchedUserID == Self.studio }
        context.send(viewAction: .switchAccount(userID: Self.studio))
        try await deferred.fulfill()
    }
    
    @Test("Tapping the shown account in Settings changes nothing")
    mutating func accountsShownOneDoesNothing() async throws {
        setupViewModel(userID: Self.alice, otherAccountUserIDs: [Self.studio])
        
        let deferred = deferFailure(viewModel.actions, timeout: .milliseconds(300)) { $0.switchedUserID != nil }
        context.send(viewAction: .switchAccount(userID: Self.alice))
        try await deferred.fulfill()
    }
    
    @Test("Add account in Settings starts adding an account")
    mutating func accountsAdd() async throws {
        setupViewModel(userID: Self.alice)
        
        let deferred = deferFulfillment(viewModel.actions) { $0.isAddAccount }
        context.send(viewAction: .addAccount)
        try await deferred.fulfill()
    }
    
    // MARK: - Helpers
    
    private static let alice = "@alice:spiral.md"
    private static let studio = "@alice.studio:spiral.md"
    private static let bob = "@bob:spiral.md"
    
    private mutating func setupViewModel(userID: String = "",
                                         status: UserStatus = .init(),
                                         isUserStatusSupported: Result<Bool, ClientProxyError> = .success(true),
                                         userSettings: UserSettings = .mock(),
                                         securityState: SessionSecurityState = .init(verificationState: .verified, recoveryState: .enabled),
                                         otherAccountUserIDs: [String] = []) { // AGENT-PLATFORM (1.0.4)
        clientProxy = ClientProxyMock(.init(userID: userID, status: status))
        clientProxy.isUserStatusSupportedReturnValue = isUserStatusSupported
        let userSession = UserSessionMock(.init(clientProxy: clientProxy, userSettings: userSettings))
        userSession.sessionSecurityStatePublisher = CurrentValueSubject(securityState).asCurrentValuePublisher()
        let otherAccounts = otherAccountUserIDs.map { // AGENT-PLATFORM (1.0.4)
            UserSessionDetails(userProfile: .init(userID: $0), unreadCount: 0, mediaProvider: MediaProviderMock(.init()))
        }
        viewModel = SettingsScreenViewModel(userSession: userSession,
                                            availableSessionsPublisher: .init([.init(userSession: userSession)] + otherAccounts),
                                            isInSecondaryWindow: false,
                                            userIndicatorController: UserIndicatorControllerMock())
    }
    
    /// AGENT-PLATFORM (1.0.4): Alice shown, with Studio and Bob, through subjects a test changes.
    private mutating func setupViewModelWithSessions(userSettings: UserSettings,
                                                     profile: CurrentValueSubject<UserProfile, Never>? = nil) -> CurrentValueSubject<[UserSessionDetails], Never> {
        clientProxy = ClientProxyMock(.init(userID: Self.alice))
        if let profile {
            clientProxy.userProfilePublisher = profile.asCurrentValuePublisher()
        }
        let userSession = UserSessionMock(.init(clientProxy: clientProxy, userSettings: userSettings))
        userSession.sessionSecurityStatePublisher = CurrentValueSubject(.init(verificationState: .verified, recoveryState: .enabled)).asCurrentValuePublisher()
        let sessions = CurrentValueSubject<[UserSessionDetails], Never>([.init(userSession: userSession)] + [Self.studio, Self.bob].map {
            UserSessionDetails(userProfile: .init(userID: $0), unreadCount: 0, mediaProvider: MediaProviderMock(.init()))
        })
        viewModel = SettingsScreenViewModel(userSession: userSession,
                                            availableSessionsPublisher: sessions.asCurrentValuePublisher(),
                                            isInSecondaryWindow: false,
                                            userIndicatorController: UserIndicatorControllerMock())
        return sessions
    }
    
    /// Shows the emoji picker and selects the provided emoji through its continuation.
    private func selectCustomStatusEmoji(_ emoji: String) async throws {
        let pickerPresented = deferFulfillment(viewModel.actions) { $0.isUserStatusEmojiPicker }
        context.send(viewAction: .userStatus(.pickCustomEmoji))
        guard case let .userStatusEmojiPicker(continuation) = try await pickerPresented.fulfill() else {
            Issue.record("Expected the emoji picker to be presented.")
            return
        }
        
        let emojiUpdated = deferFulfillment(context.observe(\.viewState.bindings.customStatusEmoji)) { $0 == Character(emoji) }
        continuation.yield(emoji)
        try await emojiUpdated.fulfill()
    }
}

private extension SettingsScreenViewModelAction {
    // AGENT-PLATFORM (1.0.4, multi-account iOS-5)
    var switchedUserID: String? {
        if case .switchAccount(let userID) = self { userID } else { nil }
    }
    
    var isAddAccount: Bool {
        if case .addAccount = self { true } else { false }
    }
    
    var isUserStatusEmojiPicker: Bool {
        switch self {
        case .userStatusEmojiPicker: true
        default: false
        }
    }
    
    var isReportBug: Bool {
        switch self {
        case .reportBug: true
        default: false
        }
    }
    
    var isAnalytics: Bool {
        switch self {
        case .analytics: true
        default: false
        }
    }
    
    var isLogout: Bool {
        switch self {
        case .logout: true
        default: false
        }
    }
    
    var isSecurity: Bool {
        switch self {
        case .security: true
        default: false
        }
    }
    
    var isPrivacy: Bool {
        switch self {
        case .privacy: true
        default: false
        }
    }
    
    var isAppearanceAndMedia: Bool {
        switch self {
        case .appearanceAndMedia: true
        default: false
        }
    }
}
