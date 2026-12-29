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
struct SecureBackupRecoveryKeyScreenViewActionTests {
    private let secureBackupController = SecureBackupControllerMock()
    private let userIndicatorController = UserIndicatorControllerMock()
    private let isConfirmingRecoveryKey = CurrentValueSubject<Bool, Never>(false) // AGENT-PLATFORM (1.0.5)
    
    @Test
    func copyingTheKeyEnablesDone() {
        let viewModel = makeViewModel(recoveryState: .disabled)
        #expect(!viewModel.context.viewState.doneButtonEnabled)
        
        viewModel.context.send(viewAction: .copyKey)
        
        #expect(viewModel.context.viewState.doneButtonEnabled)
        #expect(userIndicatorController.submitIndicatorDelayCalled)
    }
    
    @Test
    func savingTheKeyElsewhereEnablesDone() {
        let viewModel = makeViewModel(recoveryState: .disabled)
        #expect(!viewModel.context.viewState.doneButtonEnabled)
        
        viewModel.context.send(viewAction: .keySaved)
        
        #expect(viewModel.context.viewState.doneButtonEnabled)
    }
    
    @Test
    func confirmingAKeyThatIsRightCompletesTheScreen() async throws {
        let viewModel = makeViewModel(recoveryState: .incomplete)
        secureBackupController.confirmRecoveryKeyReturnValue = .success(())
        
        let deferred = deferFulfillment(viewModel.actions) { $0 == .complete }
        viewModel.context.confirmationRecoveryKey = "the key"
        viewModel.context.send(viewAction: .confirmKey)
        try await deferred.fulfill()
        
        #expect(secureBackupController.confirmRecoveryKeyReceivedKey == "the key")
        #expect(viewModel.context.alertInfo == nil)
    }
    
    @Test
    func confirmingAKeyThatIsWrongShowsAnError() async throws {
        let viewModel = makeViewModel(recoveryState: .incomplete)
        secureBackupController.confirmRecoveryKeyReturnValue = .failure(.recoveryKeyRefused)
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.confirmationRecoveryKey = "not the key"
        viewModel.context.send(viewAction: .confirmKey)
        try await deferred.fulfill()
        
        // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy.
        #expect(viewModel.context.alertInfo?.title == UntranslatedL10n.screenRecoveryKeyConfirmErrorTitleSpiral)
        #expect(viewModel.context.alertInfo?.message == UntranslatedL10n.screenRecoveryKeyConfirmErrorContentSpiral)
    }
    
    // AGENT-PLATFORM (1.0.5)
    @Test("A confirmation that fails for another reason doesn't call the key wrong and keeps it", arguments: [
        (SecureBackupControllerError.recoveryNotDone, String?.some("Check your connection and try again.")),
        (.recoveredWithoutVerification, nil)
    ])
    func confirmationFailure(error: SecureBackupControllerError, message: String?) async throws {
        let viewModel = makeViewModel(recoveryState: .incomplete)
        secureBackupController.confirmRecoveryKeyReturnValue = .failure(error)
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        let deferredFailure = deferFailure(viewModel.actions, timeout: .milliseconds(300)) { $0 == .complete }
        viewModel.context.confirmationRecoveryKey = "the key"
        viewModel.context.send(viewAction: .confirmKey)
        try await deferred.fulfill()
        try await deferredFailure.fulfill()
        
        #expect(viewModel.context.alertInfo?.title == "Something went wrong")
        #expect(viewModel.context.alertInfo?.message == message)
        #expect(viewModel.context.confirmationRecoveryKey == "the key")
    }
    
    // AGENT-PLATFORM (1.0.5): the first run goes on as soon as the device is verified, before the backup is read.
    @Test("A failure that comes after the screen has gone shows nothing over the next one, and the loader goes")
    func confirmationFailureOffScreen() async throws {
        let viewModel = makeViewModel(recoveryState: .incomplete)
        let answers = AsyncStream<Result<Void, SecureBackupControllerError>>.makeStream()
        secureBackupController.confirmRecoveryKeyClosure = { _ in
            for await answer in answers.stream {
                return answer
            }
            return .success(())
        }
        viewModel.context.send(viewAction: .appeared)
        viewModel.context.confirmationRecoveryKey = "the key"
        viewModel.context.send(viewAction: .confirmKey)
        viewModel.context.send(viewAction: .disappeared)
        #expect(!userIndicatorController.retractIndicatorWithIdCalled)
        
        await waitForConfirmation("The loader goes") { confirm in
            userIndicatorController.retractIndicatorWithIdClosure = { _ in confirm() }
            answers.continuation.yield(.failure(.recoveryNotDone))
        }
        #expect(viewModel.context.alertInfo == nil)
        
        // Back on the screen, the same key can be tried again and is answered.
        viewModel.context.send(viewAction: .appeared)
        secureBackupController.confirmRecoveryKeyClosure = { _ in .failure(.recoveryNotDone) }
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .confirmKey)
        try await deferred.fulfill()
        #expect(secureBackupController.confirmRecoveryKeyReceivedInvocations == ["the key", "the key"])
    }
    
    // AGENT-PLATFORM (1.0.5)
    @Test("The keyboard's Return, which is above the loader, begins no second recovery beside the first")
    func confirmationWhileAnotherIsUnderWay() async throws {
        let viewModel = makeViewModel(recoveryState: .incomplete)
        secureBackupController.confirmRecoveryKeyReturnValue = .success(())
        isConfirmingRecoveryKey.send(true)
        
        let deferredFailure = deferFailure(viewModel.actions, timeout: .milliseconds(300)) { $0 == .complete }
        viewModel.context.send(viewAction: .confirmKey)
        try await deferredFailure.fulfill()
        #expect(!secureBackupController.confirmRecoveryKeyCalled)
        
        isConfirmingRecoveryKey.send(false)
        let deferred = deferFulfillment(viewModel.actions) { $0 == .complete }
        viewModel.context.send(viewAction: .confirmKey)
        try await deferred.fulfill()
        #expect(secureBackupController.confirmRecoveryKeyCallsCount == 1)
    }
    
    @Test
    func cancellingCompletesTheScreen() async throws {
        let viewModel = makeViewModel(recoveryState: .disabled)
        
        let deferred = deferFulfillment(viewModel.actions) { $0 == .complete }
        viewModel.context.send(viewAction: .cancel)
        try await deferred.fulfill()
    }
    
    @Test
    func theConfirmationAlertCanBeDismissedWithoutActivatingTheKey() {
        let viewModel = makeViewModel(recoveryState: .disabled)
        
        viewModel.context.send(viewAction: .confirmKeySaved)
        
        #expect(viewModel.context.alertInfo?.secondaryButton?.role == .cancel)
        #expect(!secureBackupController.activateRecoveryKeyCalled)
        #expect(!viewModel.context.viewState.isCompleted)
    }
    
    // MARK: - Helpers
    
    private func makeViewModel(recoveryState: SecureBackupRecoveryState) -> SecureBackupRecoveryKeyScreenViewModel {
        secureBackupController.recoveryState = CurrentValueSubject<SecureBackupRecoveryState, Never>(recoveryState).asCurrentValuePublisher()
        secureBackupController.generateRecoveryKeyReturnValue = "a key"
        secureBackupController.isConfirmingRecoveryKey = isConfirmingRecoveryKey.asCurrentValuePublisher()
        
        return SecureBackupRecoveryKeyScreenViewModel(secureBackupController: secureBackupController,
                                                      userIndicatorController: userIndicatorController,
                                                      isModallyPresented: false)
    }
}
