//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct SecureBackupControllerTests {
    private struct TestError: Error { }
    
    private let encryption = EncryptionSDKMock()
    private let controller: SecureBackupController
    
    init() {
        encryption.backupStateListenerListenerReturnValue = TaskHandleSDKMock()
        encryption.recoveryStateListenerListenerReturnValue = TaskHandleSDKMock()
        encryption.recoveryStateReturnValue = .incomplete
        controller = SecureBackupController(encryption: encryption)
    }
    
    // MARK: - Generating and activating a recovery key
    
    @Test
    func generatingAKeyDoesNotActivateIt() {
        let key = controller.generateRecoveryKey()
        
        #expect(!key.isEmpty)
        #expect(!encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerCalled)
    }
    
    @Test
    func eachGeneratedKeyIsDifferent() {
        #expect(controller.generateRecoveryKey() != controller.generateRecoveryKey())
    }
    
    @Test
    func activatingWithoutAGeneratedKeyFails() async {
        let result = await controller.activateRecoveryKey()
        
        #expect(result.isFailure(.failedActivatingRecoveryKey))
        #expect(!encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerCalled)
    }
    
    @Test
    func activatingUsesTheGeneratedKey() async throws {
        let generatedKey = controller.generateRecoveryKey()
        var activatedKey: String?
        encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerClosure = { _, key, progressListener in
            activatedKey = key?.toBase58()
            progressListener.onUpdate(status: .done(recoveryKey: generatedKey))
            return generatedKey
        }
        
        let deferred = deferFulfillment(controller.recoveryState) { $0 == .enabled }
        let result = await controller.activateRecoveryKey()
        try await deferred.fulfill()
        
        #expect(result.isSuccess)
        #expect(activatedKey == generatedKey)
    }
    
    @Test
    func aKeyCanOnlyBeActivatedOnce() async {
        _ = controller.generateRecoveryKey()
        encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerReturnValue = "key"
        
        #expect(await controller.activateRecoveryKey().isSuccess)
        #expect(await controller.activateRecoveryKey().isFailure(.failedActivatingRecoveryKey))
        #expect(encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerCallsCount == 1)
    }
    
    @Test
    func failingToActivateKeepsTheKeyForARetry() async {
        let generatedKey = controller.generateRecoveryKey()
        var activatedKeys = [String?]()
        encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerClosure = { _, key, _ in
            activatedKeys.append(key?.toBase58())
            if activatedKeys.count == 1 {
                throw TestError()
            }
            return generatedKey
        }
        
        #expect(await controller.activateRecoveryKey().isFailure(.failedActivatingRecoveryKey))
        #expect(await controller.activateRecoveryKey().isSuccess)
        #expect(activatedKeys == [generatedKey, generatedKey])
    }
    
    @Test
    func roomKeyUploadErrorsFailTheActivation() async {
        _ = controller.generateRecoveryKey()
        encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerClosure = { _, _, progressListener in
            progressListener.onUpdate(status: .roomKeyUploadError)
            // The listener hops to the main actor, so give it the chance to run before returning.
            for _ in 0..<10 {
                await Task.yield()
            }
            return "key"
        }
        
        #expect(await controller.activateRecoveryKey().isFailure(.failedActivatingRecoveryKey))
    }
    
    @Test
    func activatingMovesThroughTheSettingUpState() async throws {
        _ = controller.generateRecoveryKey()
        encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerClosure = { _, _, progressListener in
            progressListener.onUpdate(status: .creatingRecoveryKey)
            return "key"
        }
        
        let deferred = deferFulfillment(controller.recoveryState) { $0 == .settingUp }
        _ = await controller.activateRecoveryKey()
        try await deferred.fulfill()
    }
    
    @Test
    func passphraseKeysAreActivatedStraightAway() async {
        var activatedKey: SecretStorageKey?
        encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerClosure = { _, key, _ in
            activatedKey = key
            return "passphrase-key"
        }
        
        let result = await controller.generateRecoveryKey(withPassphrase: "a passphrase")
        
        guard case .success(let recoveryKey) = result else {
            Issue.record("Expected the key to be generated.")
            return
        }
        #expect(recoveryKey == "passphrase-key")
        #expect(activatedKey != nil)
    }
    
    @Test
    func withoutAPassphraseARandomKeyIsActivated() async {
        var activatedKey: SecretStorageKey?
        encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerClosure = { _, key, _ in
            activatedKey = key
            return "random-key"
        }
        
        _ = await controller.generateRecoveryKey(withPassphrase: nil)
        
        #expect(activatedKey != nil)
    }
    
    @Test
    func failingToActivateAPassphraseKeyIsReported() async {
        encryption.enableRecoveryWaitForBackupsToUploadKeyProgressListenerThrowableError = TestError()
        
        let result = await controller.generateRecoveryKey(withPassphrase: nil)
        
        #expect(result.isFailure(.failedGeneratingRecoveryKey))
    }
    
    // MARK: - Checking a recovery key
    
    @Test
    func checkingARecoveryKeyRecoversWithIt() async {
        var recoveredKey: String?
        encryption.spiralRecoverRecoveryKeyClosure = { recoveredKey = $0 }
        
        let result = await controller.checkRecoveryKey("the key")
        
        #expect(result.isSuccess)
        #expect(recoveredKey == "the key")
    }
    
    @Test
    func anIncorrectRecoveryKeyFailsTheCheck() async {
        encryption.spiralRecoverRecoveryKeyClosure = { _ in throw SpiralRecoveryError.KeyRefused }
        
        #expect(await controller.checkRecoveryKey("not the key").isFailure(.recoveryKeyRefused))
    }
    
    // AGENT-PLATFORM (1.0.5)
    @Test("A check that didn't go through says nothing of the key")
    func checkWithoutAnAnswer() async {
        encryption.spiralRecoverRecoveryKeyClosure = { _ in throw SpiralRecoveryError.NotDone(errorMessage: "offline") }
        #expect(await controller.checkRecoveryKey("the key").isFailure(.recoveryNotDone))
        
        encryption.spiralRecoverRecoveryKeyClosure = { _ in throw TestError() }
        #expect(await controller.checkRecoveryKey("the key").isFailure(.recoveryNotDone))
    }
    
    @Test("A key that opens the secrets is right, even if one of them is of no use")
    func checkWithAStaleSecret() async {
        encryption.spiralRecoverRecoveryKeyClosure = { _ in throw SpiralRecoveryError.SecretsNotImported(errorMessage: "stale") }
        
        #expect(await controller.checkRecoveryKey("the key").isSuccess)
        #expect(!encryption.verificationStateCalled)
    }
    
    // MARK: - Confirming with a recovery key
    
    @Test
    func confirmation() async {
        var recoveredKey: String?
        encryption.spiralRecoverAndFixBackupRecoveryKeyClosure = { recoveredKey = $0 }
        
        #expect(await controller.confirmRecoveryKey("the key").isSuccess)
        #expect(recoveredKey == "the key")
    }
    
    @Test("A confirmation is under way until its outcome is known, and the recovery's state comes before its end")
    func confirmationProgress() async {
        var states = [SecureBackupRecoveryState]()
        let cancellable = controller.isConfirmingRecoveryKey.dropFirst().sink { [controller] isConfirming in
            if !isConfirming { states.append(controller.recoveryState.value) }
        }
        encryption.spiralRecoverAndFixBackupRecoveryKeyClosure = { [controller] _ in
            await #expect(controller.isConfirmingRecoveryKey.value)
            throw SpiralRecoveryError.NotDone(errorMessage: "offline")
        }
        #expect(!controller.isConfirmingRecoveryKey.value)
        _ = await controller.confirmRecoveryKey("the key")
        #expect(!controller.isConfirmingRecoveryKey.value)
        
        encryption.spiralRecoverAndFixBackupRecoveryKeyClosure = { _ in }
        encryption.recoveryStateReturnValue = .enabled
        _ = await controller.confirmRecoveryKey("the key")
        
        #expect(states == [.incomplete, .enabled])
        cancellable.cancel()
    }
    
    @Test("Only a refused key is reported as one")
    func confirmationFailure() async {
        encryption.spiralRecoverAndFixBackupRecoveryKeyClosure = { _ in throw SpiralRecoveryError.KeyRefused }
        #expect(await controller.confirmRecoveryKey("not the key").isFailure(.recoveryKeyRefused))
        
        encryption.spiralRecoverAndFixBackupRecoveryKeyClosure = { _ in throw SpiralRecoveryError.NotDone(errorMessage: "offline") }
        #expect(await controller.confirmRecoveryKey("the key").isFailure(.recoveryNotDone))
        
        encryption.spiralRecoverAndFixBackupRecoveryKeyClosure = { _ in throw TestError() }
        #expect(await controller.confirmRecoveryKey("the key").isFailure(.recoveryNotDone))
    }
    
    @Test("With a secret that is of no use, the device's verification says whether the key was enough")
    func confirmationWithAStaleSecret() async {
        encryption.spiralRecoverAndFixBackupRecoveryKeyClosure = { _ in throw SpiralRecoveryError.SecretsNotImported(errorMessage: "stale") }
        
        encryption.verificationStateReturnValue = .verified
        #expect(await controller.confirmRecoveryKey("the key").isSuccess)
        
        for state in [VerificationState.unverified, .unknown] {
            encryption.verificationStateReturnValue = state
            #expect(await controller.confirmRecoveryKey("the key").isFailure(.recoveredWithoutVerification))
        }
    }
}

private extension Result where Failure == SecureBackupControllerError {
    var isSuccess: Bool {
        if case .success = self {
            true
        } else {
            false
        }
    }
    
    func isFailure(_ error: SecureBackupControllerError) -> Bool {
        if case .failure(let failure) = self {
            failure == error
        } else {
            false
        }
    }
}
