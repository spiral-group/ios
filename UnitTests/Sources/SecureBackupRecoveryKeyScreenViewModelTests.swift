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
struct SecureBackupRecoveryKeyScreenViewModelTests {
    /// The unknown state isn't a dead end: Retry reads the recovery state again (1.0.2 critic polish).
    @Test
    func retryReadsTheRecoveryStateAgain() {
        let recoveryState = CurrentValueSubject<SecureBackupRecoveryState, Never>(.unknown)
        let controller = SecureBackupControllerMock()
        controller.generateRecoveryKeyReturnValue = "key" // upstream 26.11 makes the key as the screen opens
        controller.recoveryState = recoveryState.asCurrentValuePublisher()
        let viewModel = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: controller,
                                                               userIndicatorController: UserIndicatorControllerMock(),
                                                               isModallyPresented: true)
        #expect(viewModel.context.viewState.mode == .unknown)
        #expect(viewModel.context.viewState.title == UntranslatedL10n.screenRecoveryKeyUnknownTitleSpiral)

        recoveryState.send(.disabled)
        viewModel.context.send(viewAction: .retry)

        #expect(viewModel.context.viewState.mode == .setupRecovery)
    }

    /// DEBT (1.0.3): a person on «Couldn't check your recovery key» saw nothing happen on Retry. The screen now settles
    /// by itself once the state arrives.
    @Test
    func theUnknownStateSettlesOnceTheStateArrives() async throws {
        let recoveryState = CurrentValueSubject<SecureBackupRecoveryState, Never>(.unknown)
        let controller = SecureBackupControllerMock()
        controller.generateRecoveryKeyReturnValue = "key" // upstream 26.11 makes the key as the screen opens
        controller.recoveryState = recoveryState.asCurrentValuePublisher()
        let viewModel = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: controller,
                                                               userIndicatorController: UserIndicatorControllerMock(),
                                                               isModallyPresented: true)
        #expect(viewModel.context.viewState.mode == .unknown)
        
        let settled = deferFulfillment(viewModel.context.observe(\.viewState.mode)) { $0 == .changeRecovery }
        recoveryState.send(.enabled)
        try await settled.fulfill()
    }
    
    /// Still unknown, Retry waits for the state with a loader Cancel isn't hidden by, and takes it when it comes.
    @Test
    func retryWhileStillUnknownWaitsForTheState() async throws {
        let recoveryState = CurrentValueSubject<SecureBackupRecoveryState, Never>(.unknown)
        let controller = SecureBackupControllerMock()
        controller.generateRecoveryKeyReturnValue = "key" // upstream 26.11 makes the key as the screen opens
        controller.recoveryState = recoveryState.asCurrentValuePublisher()
        let indicators = UserIndicatorControllerMock()
        let viewModel = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: controller,
                                                               userIndicatorController: indicators,
                                                               isModallyPresented: true)
        
        viewModel.context.send(viewAction: .retry)
        let loader = try #require(indicators.submitIndicatorDelayReceivedArguments?.indicator)
        #expect(loader.allowsInteraction)
        #expect(viewModel.context.viewState.mode == .unknown)
        
        let settled = deferFulfillment(viewModel.context.observe(\.viewState.mode)) { $0 == .fixRecovery }
        recoveryState.send(.incomplete)
        try await settled.fulfill()
        #expect(indicators.retractIndicatorWithIdReceivedId == loader.id)
        #expect(viewModel.context.alertInfo == nil)
    }
    
    /// A state that never comes ends the wait with a message, not a silent spinner.
    @Test
    func retryThatNeverLearnsTheStateSaysSo() async throws {
        let controller = SecureBackupControllerMock(.init(recoveryState: .unknown))
        let indicators = UserIndicatorControllerMock()
        let viewModel = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: controller,
                                                               userIndicatorController: indicators,
                                                               isModallyPresented: true,
                                                               retryTimeout: .milliseconds(50))
        
        let alert = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .retry)
        try await alert.fulfill()
        
        #expect(viewModel.context.viewState.mode == .unknown)
        #expect(indicators.retractIndicatorWithIdCalled)
    }
    
    /// review M2: the screen leaving mid-wait takes its persistent loader with it.
    @Test
    func aScreenThatGoesAwayMidRetryRetractsItsLoader() async throws {
        let controller = SecureBackupControllerMock(.init(recoveryState: .unknown))
        let indicators = UserIndicatorControllerMock()
        var viewModel: SecureBackupRecoveryKeyScreenViewModel? = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: controller,
                                                                                                         userIndicatorController: indicators,
                                                                                                         isModallyPresented: false)
        viewModel?.context.send(viewAction: .retry)
        let loader = try #require(indicators.submitIndicatorDelayReceivedArguments?.indicator)
        #expect(!indicators.retractIndicatorWithIdCalled)
        
        viewModel = nil
        
        #expect(viewModel == nil)
        #expect(indicators.retractIndicatorWithIdReceivedId == loader.id)
    }
    
    /// review follow-up: an old screen's late deinit retracts only its own loader, never a newer screen's.
    @Test
    func eachScreenRetractsOnlyItsOwnLoader() throws {
        let controller = SecureBackupControllerMock(.init(recoveryState: .unknown))
        let indicators = UserIndicatorControllerMock()
        var old: SecureBackupRecoveryKeyScreenViewModel? = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: controller,
                                                                                                   userIndicatorController: indicators,
                                                                                                   isModallyPresented: false)
        old?.context.send(viewAction: .retry)
        let oldLoader = try #require(indicators.submitIndicatorDelayReceivedArguments?.indicator)
        let new = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: controller,
                                                         userIndicatorController: indicators,
                                                         isModallyPresented: false)
        new.context.send(viewAction: .retry)
        let newLoader = try #require(indicators.submitIndicatorDelayReceivedArguments?.indicator)
        #expect(newLoader.id != oldLoader.id)
        
        old = nil
        
        #expect(old == nil)
        #expect(indicators.retractIndicatorWithIdReceivedInvocations == [oldLoader.id])
    }
    
    private let recoveryKey = "EsTM njec uHYA yHmh dQdW Nj4o bNRU 9jMN XGMc KUNM UFr5 R8GY"
    
    @Test
    func newKeyIsNotActiveUntilTheUserHasConfirmedSavingIt() {
        let (viewModel, secureBackupController) = makeViewModel()
        #expect(viewModel.context.alertInfo == nil)
        #expect(!viewModel.context.viewState.isCompleted)
        
        viewModel.context.send(viewAction: .keySaved)
        viewModel.context.send(viewAction: .confirmKeySaved)
        
        #expect(viewModel.context.alertInfo != nil)
        #expect(!viewModel.context.viewState.isCompleted)
        #expect(!secureBackupController.activateRecoveryKeyCalled)
    }
    
    @Test
    func confirmingTheKeyIsSavedActivatesItAndShowsThatItIsActive() async throws {
        let (viewModel, secureBackupController) = makeViewModel()
        #expect(!viewModel.context.viewState.isCompleted)
        #expect(viewModel.context.viewState.title != L10n.screenRecoveryKeySuccessTitle)
        
        try await confirmKeyIsSaved(on: viewModel)
        
        #expect(secureBackupController.activateRecoveryKeyCallsCount == 1)
        #expect(viewModel.context.viewState.isCompleted)
        #expect(viewModel.context.viewState.title == L10n.screenRecoveryKeySuccessTitle)
    }
    
    @Test
    func failingToActivateTheKeyKeepsTheUserOnTheScreen() async throws {
        let (viewModel, secureBackupController) = makeViewModel()
        secureBackupController.activateRecoveryKeyClosure = { .failure(.failedActivatingRecoveryKey) }
        
        viewModel.context.send(viewAction: .keySaved)
        viewModel.context.send(viewAction: .confirmKeySaved)
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.title == L10n.commonError }
        viewModel.context.alertInfo?.primaryButton.action?()
        try await deferred.fulfill()
        
        #expect(!viewModel.context.viewState.isCompleted)
    }
    
    @Test
    func completingTheScreenIsReported() async throws {
        let (viewModel, _) = makeViewModel()
        try await confirmKeyIsSaved(on: viewModel)
        
        let deferred = deferFulfillment(viewModel.actions) { _ in true }
        viewModel.context.send(viewAction: .complete)
        try await deferred.fulfill()
    }
    
    @Test
    func completionButtonTitleDependsOnThePresentationContext() {
        let (standard, _) = makeViewModel(presentationContext: .standard)
        let (deviceRemoval, _) = makeViewModel(presentationContext: .deviceRemoval)
        
        #expect(standard.context.viewState.completionButtonTitle == L10n.actionDone)
        // AGENT-PLATFORM (decision 187): during a sign-out it says «Sign out», not «Continue to remove this device».
        #expect(deviceRemoval.context.viewState.completionButtonTitle == UntranslatedL10n.screenSignoutConfirmationDialogSubmitSpiral)
    }
    
    @Test(arguments: [SecureBackupRecoveryState.disabled, .enabled])
    func keyIsGeneratedStraightAway(recoveryState: SecureBackupRecoveryState) {
        let (viewModel, secureBackupController) = makeViewModel(recoveryState: recoveryState)
        
        #expect(viewModel.context.viewState.recoveryKey == recoveryKey)
        #expect(secureBackupController.generateRecoveryKeyCallsCount == 1)
        #expect(!secureBackupController.activateRecoveryKeyCalled)
    }
    
    @Test
    func keyIsNotGeneratedWhenConfirmingAnExistingOne() {
        let (viewModel, secureBackupController) = makeViewModel(recoveryState: .incomplete)
        
        #expect(viewModel.context.viewState.recoveryKey == nil)
        #expect(!secureBackupController.generateRecoveryKeyCalled)
    }
    
    // MARK: - Checking the key
    
    @Test
    func checkingStartsWithoutAnyVerdict() {
        let (viewModel, _) = makeViewModel(isCheckingKey: true)
        
        #expect(viewModel.context.viewState.mode == .checkRecovery)
        #expect(viewModel.context.viewState.keyValidity == .unchecked)
    }
    
    @Test
    func correctKeyShowsTheSuccessScreen() async throws {
        let (viewModel, _) = makeViewModel(isCheckingKey: true, checkResult: .success(()))
        #expect(!viewModel.context.viewState.isCompleted)
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.isCompleted)) { $0 }
        viewModel.context.confirmationRecoveryKey = recoveryKey
        viewModel.context.send(viewAction: .submitCheckedKey)
        try await deferred.fulfill()
        
        #expect(viewModel.context.viewState.title == L10n.screenRecoveryKeyCheckSuccessTitle)
    }
    
    @Test
    func incorrectKeyIsFlaggedAndDoesNotComplete() async throws {
        let (viewModel, _) = makeViewModel(isCheckingKey: true, checkResult: .failure(.recoveryKeyRefused))
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.keyValidity)) { $0 == .invalid }
        viewModel.context.confirmationRecoveryKey = "Not the key"
        viewModel.context.send(viewAction: .submitCheckedKey)
        try await deferred.fulfill()
        
        #expect(!viewModel.context.viewState.isCompleted)
    }
    
    // AGENT-PLATFORM (1.0.5)
    @Test("A check that didn't go through says so, not that the key is wrong, and keeps it")
    func checkWithoutAnAnswer() async throws {
        let (viewModel, _) = makeViewModel(isCheckingKey: true, checkResult: .failure(.recoveryNotDone))
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.confirmationRecoveryKey = recoveryKey
        viewModel.context.send(viewAction: .submitCheckedKey)
        #expect(viewModel.context.viewState.keyValidity == .checking)
        try await deferred.fulfill()
        
        #expect(viewModel.context.alertInfo?.title == "Something went wrong")
        #expect(viewModel.context.alertInfo?.message == "Check your connection and try again.")
        #expect(viewModel.context.viewState.keyValidity == .unchecked)
        #expect(viewModel.context.confirmationRecoveryKey == recoveryKey)
        #expect(!viewModel.context.viewState.isCompleted)
    }
    
    @Test
    func keyIsOnlyCheckedWhenSubmitted() {
        let secureBackupController = SecureBackupControllerMock()
        secureBackupController.recoveryState = CurrentValueSubject<SecureBackupRecoveryState, Never>(.enabled).asCurrentValuePublisher()
        let viewModel = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: secureBackupController,
                                                               userIndicatorController: UserIndicatorControllerMock(),
                                                               isModallyPresented: false,
                                                               isCheckingKey: true)
        
        viewModel.context.confirmationRecoveryKey = recoveryKey
        viewModel.context.send(viewAction: .checkedKeyChanged)
        
        #expect(secureBackupController.checkRecoveryKeyCallsCount == 0)
        #expect(viewModel.context.viewState.keyValidity == .unchecked)
    }
    
    @Test
    func clearingTheKeyRemovesTheVerdict() async throws {
        let (viewModel, _) = makeViewModel(isCheckingKey: true, checkResult: .failure(.recoveryKeyRefused))
        
        let invalid = deferFulfillment(viewModel.context.observe(\.viewState.keyValidity)) { $0 == .invalid }
        viewModel.context.confirmationRecoveryKey = "Not the key"
        viewModel.context.send(viewAction: .submitCheckedKey)
        try await invalid.fulfill()
        
        viewModel.context.confirmationRecoveryKey = ""
        viewModel.context.send(viewAction: .checkedKeyChanged)
        
        #expect(viewModel.context.viewState.keyValidity == .unchecked)
    }
    
    // MARK: - Helpers
    
    private func confirmKeyIsSaved(on viewModel: SecureBackupRecoveryKeyScreenViewModel) async throws {
        viewModel.context.send(viewAction: .keySaved)
        viewModel.context.send(viewAction: .confirmKeySaved)
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.isCompleted)) { $0 }
        viewModel.context.alertInfo?.primaryButton.action?()
        try await deferred.fulfill()
    }
    
    private func makeViewModel(recoveryState: SecureBackupRecoveryState = .enabled,
                               isCheckingKey: Bool = false,
                               presentationContext: SecureBackupRecoveryKeyScreenPresentationContext = .standard,
                               checkResult: Result<Void, SecureBackupControllerError> = .success(())) -> (SecureBackupRecoveryKeyScreenViewModel, SecureBackupControllerMock) {
        let secureBackupController = SecureBackupControllerMock()
        secureBackupController.recoveryState = CurrentValueSubject<SecureBackupRecoveryState, Never>(recoveryState).asCurrentValuePublisher()
        secureBackupController.generateRecoveryKeyReturnValue = recoveryKey
        secureBackupController.activateRecoveryKeyReturnValue = .success(())
        secureBackupController.checkRecoveryKeyReturnValue = checkResult
        
        let viewModel = SecureBackupRecoveryKeyScreenViewModel(secureBackupController: secureBackupController,
                                                               userIndicatorController: UserIndicatorControllerMock(),
                                                               isModallyPresented: false,
                                                               isCheckingKey: isCheckingKey,
                                                               presentationContext: presentationContext)
        
        return (viewModel, secureBackupController)
    }
}
