//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
@testable import Spiral
import Testing

@MainActor
struct IdentityConfirmationScreenViewModelTests {
    var securityStateSubject: CurrentValueSubject<SessionSecurityState, Never>!
    var profileSubject: CurrentValueSubject<UserProfile, Never>! // AGENT-PLATFORM (1.0.5, Q9)
    
    var viewModel: IdentityConfirmationScreenViewModel!
    var context: IdentityConfirmationScreenViewModel.Context {
        viewModel.context
    }
    
    // AGENT-PLATFORM (decision 314): Spiral asks before signing out, in its own copy, where upstream 26.11 signs out
    // at once.
    @Test
    mutating func logoutShowsConfirmation() async throws {
        setupViewModel()
        
        #expect(context.alertInfo == nil)
        
        let deferredFailure = deferFailure(viewModel.actionsPublisher, timeout: .milliseconds(300)) { $0 == .logoutWithoutConfirmation }
        context.send(viewAction: .logout)
        try await deferredFailure.fulfill()
        
        let alertInfo = try #require(context.alertInfo)
        #expect(alertInfo.id == .logout)
        #expect(alertInfo.title == UntranslatedL10n.screenIdentityConfirmationSignOutTitleSpiral)
        #expect(alertInfo.message == UntranslatedL10n.screenIdentityConfirmationSignOutContentSpiral)
        #expect(alertInfo.primaryButton.title == UntranslatedL10n.screenIdentityConfirmationSignOutSubmitSpiral)
        #expect(alertInfo.primaryButton.role == .destructive)
        
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .logoutWithoutConfirmation }
        alertInfo.primaryButton.action?()
        try await deferred.fulfill()
    }
    
    @Test("The sign-out alert's first line names the account when the phone has another")
    mutating func logoutNamesTheAccount() {
        setupViewModel()
        
        context.send(viewAction: .logout)
        #expect(context.alertInfo?.message == UntranslatedL10n.screenIdentityConfirmationSignOutContentSpiral)
        
        setupViewModel { true }
        context.send(viewAction: .logout)
        #expect(context.alertInfo?.message == "\u{2068}User display name\u{2069} (\(RoomMemberProxyMock.mockMe.userID))\n\n"
            + UntranslatedL10n.screenIdentityConfirmationSignOutContentSpiral)
    }
    
    // AGENT-PLATFORM (1.0.5, Q9): Element X 26.12.3's account info card, always, as upstream and Android show it.
    @Test("The account being confirmed is shown, also with one account, and its name follows the profile")
    mutating func accountShown() async throws {
        setupViewModel() // One account on the phone.
        #expect(context.viewState.account == UserProfile(userID: RoomMemberProxyMock.mockMe.userID, displayName: "User display name"))
        
        let deferred = deferFulfillment(context.observe(\.viewState.account)) { $0.displayName == "Alice" }
        profileSubject.send(UserProfile(userID: RoomMemberProxyMock.mockMe.userID, displayName: "Alice"))
        try await deferred.fulfill()
    }
    
    @Test
    mutating func isUnverifiedListensToSecurityState() async throws {
        setupViewModel(verificationState: .unknown)
        #expect(!context.viewState.isUnverified)
        
        let deferredFailure = deferFailure(context.observe(\.viewState.isUnverified), timeout: .milliseconds(300)) { $0 }
        securityStateSubject.send(.init(verificationState: .verified, recoveryState: .unknown))
        try await deferredFailure.fulfill()
        
        let deferred = deferFulfillment(context.observe(\.viewState.isUnverified)) { $0 }
        securityStateSubject.send(.init(verificationState: .unverified, recoveryState: .disabled))
        try await deferred.fulfill()
    }
    
    // MARK: - Available Actions
    
    @Test
    mutating func availableActionsWithDevicesAndRecovery() async throws {
        setupViewModel(hasDevicesToVerifyAgainst: true)
        #expect(context.viewState.availableActions == nil)
        
        let deferred = deferFulfillment(context.observe(\.viewState.availableActions)) { $0 != nil }
        securityStateSubject.send(.init(verificationState: .unverified, recoveryState: .enabled))
        try await deferred.fulfill()
        
        let availableActions = try #require(context.viewState.availableActions)
        #expect(availableActions == [.interactiveVerification, .recovery])
    }
    
    @Test
    mutating func availableActionsWithDevices() async throws {
        setupViewModel(hasDevicesToVerifyAgainst: true)
        #expect(context.viewState.availableActions == nil)
        
        let deferred = deferFulfillment(context.observe(\.viewState.availableActions)) { $0 != nil }
        securityStateSubject.send(.init(verificationState: .unverified, recoveryState: .disabled))
        try await deferred.fulfill()
        
        let availableActions = try #require(context.viewState.availableActions)
        #expect(availableActions == [.interactiveVerification])
    }
    
    @Test
    mutating func availableActionsWithRecovery() async throws {
        setupViewModel(hasDevicesToVerifyAgainst: false)
        #expect(context.viewState.availableActions == nil)
        
        let deferred = deferFulfillment(context.observe(\.viewState.availableActions)) { $0 != nil }
        securityStateSubject.send(.init(verificationState: .unverified, recoveryState: .enabled))
        try await deferred.fulfill()
        
        let availableActions = try #require(context.viewState.availableActions)
        #expect(availableActions == [.recovery])
    }
    
    @Test
    mutating func availableActionsWithoutDevicesOrRecovery() async throws {
        setupViewModel(hasDevicesToVerifyAgainst: false)
        #expect(context.viewState.availableActions == nil)
        
        let deferred = deferFulfillment(context.observe(\.viewState.availableActions)) { $0 != nil }
        securityStateSubject.send(.init(verificationState: .unverified, recoveryState: .disabled))
        try await deferred.fulfill()
        
        let availableActions = try #require(context.viewState.availableActions)
        #expect(availableActions.isEmpty)
    }
    
    @Test
    mutating func availableActionsWhileSecurityStateIsPending() async throws {
        setupViewModel(hasDevicesToVerifyAgainst: true)
        
        let deferred = deferFailure(context.observe(\.viewState.availableActions), timeout: .milliseconds(300)) { $0 != nil }
        try await deferred.fulfill()
        
        #expect(context.viewState.availableActions == nil)
    }
    
    // MARK: - Reset
    
    @Test
    mutating func resetWithoutOptions() async throws {
        setupViewModel(hasDevicesToVerifyAgainst: false)
        
        let loaded = deferFulfillment(context.observe(\.viewState.availableActions)) { $0 != nil }
        securityStateSubject.send(.init(verificationState: .unverified, recoveryState: .disabled))
        try await loaded.fulfill()
        
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .reset(hasConfirmationOptions: false) }
        context.send(viewAction: .reset)
        try await deferred.fulfill()
    }
    
    @Test
    mutating func resetWithOptions() async throws {
        setupViewModel(hasDevicesToVerifyAgainst: true)
        
        let loaded = deferFulfillment(context.observe(\.viewState.availableActions)) { $0 != nil }
        securityStateSubject.send(.init(verificationState: .unverified, recoveryState: .enabled))
        try await loaded.fulfill()
        
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .reset(hasConfirmationOptions: true) }
        context.send(viewAction: .reset)
        try await deferred.fulfill()
    }
    
    // MARK: - Private
    
    mutating func setupViewModel(verificationState: SessionVerificationState = .unverified, hasDevicesToVerifyAgainst: Bool = true,
                                 hasSeveralAccounts: @escaping @MainActor () -> Bool = { false }) {
        let initialState = SessionSecurityState(verificationState: verificationState, recoveryState: .unknown)
        securityStateSubject = CurrentValueSubject<SessionSecurityState, Never>(initialState)
        
        let clientProxy = ClientProxyMock(.init())
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(hasDevicesToVerifyAgainst)
        profileSubject = .init(clientProxy.userProfilePublisher.value) // AGENT-PLATFORM (1.0.5, Q9)
        clientProxy.userProfilePublisher = profileSubject.asCurrentValuePublisher()
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        userSession.sessionSecurityStatePublisher = securityStateSubject.asCurrentValuePublisher()
        
        viewModel = IdentityConfirmationScreenViewModel(userSession: userSession, userSettings: .mock(),
                                                        hasSeveralAccounts: hasSeveralAccounts)
    }
}
