//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK
import Synchronization

class SecureBackupController: SecureBackupControllerProtocol {
    private let encryption: Encryption
    
    private let recoveryStateSubject = CurrentValueSubject<SecureBackupRecoveryState, Never>(.unknown)
    private let keyBackupStateSubject = CurrentValueSubject<SecureBackupKeyBackupState, Never>(.unknown)
    private let isConfirmingRecoveryKeySubject = CurrentValueSubject<Bool, Never>(false) // AGENT-PLATFORM (1.0.5)
    
    // periphery:ignore - retaining purpose
    private var backupStateListenerTaskHandle: TaskHandle?
    // periphery:ignore - required for instance retention in the rust codebase
    private var recoveryStateListenerTaskHandle: TaskHandle?
    
    /// A generated recovery key that is only handed to the SDK when it gets activated.
    private var pendingRecoveryKey: SecretStorageKey?
    
    /// Used to dedupe remote backup state requests
    @CancellableTask private var remoteBackupStateTask: Task<Void, Error>?
    
    var recoveryState: CurrentValuePublisher<SecureBackupRecoveryState, Never> {
        recoveryStateSubject.asCurrentValuePublisher()
    }
    
    var keyBackupState: CurrentValuePublisher<SecureBackupKeyBackupState, Never> {
        keyBackupStateSubject.asCurrentValuePublisher()
    }
    
    /// AGENT-PLATFORM (1.0.5)
    var isConfirmingRecoveryKey: CurrentValuePublisher<Bool, Never> {
        isConfirmingRecoveryKeySubject.asCurrentValuePublisher()
    }
    
    init(encryption: Encryption) {
        self.encryption = encryption
        
        backupStateListenerTaskHandle = encryption.backupStateListener(listener: SDKListener.onMainActor { [weak self] state in
            guard let self else { return }
            
            switch state {
            case .unknown:
                keyBackupStateSubject.send(.unknown)
            case .creating:
                keyBackupStateSubject.send(.enabling)
            case .enabling:
                keyBackupStateSubject.send(.enabling)
            case .resuming:
                keyBackupStateSubject.send(.enabled)
            case .enabled:
                keyBackupStateSubject.send(.enabled)
            case .downloading:
                keyBackupStateSubject.send(.enabled)
            case .disabling:
                keyBackupStateSubject.send(.disabling)
            }
            
            MXLog.info("Key backup state changed to: \(state), setting local state to \(keyBackupStateSubject.value)")
            
            if case .unknown = state {
                updateBackupStateFromRemote()
            }
        })
        
        recoveryStateListenerTaskHandle = encryption.recoveryStateListener(listener: SDKListener.onMainActor { [weak self] state in
            guard let self else { return }
            
            recoveryStateSubject.send(.init(state)) // AGENT-PLATFORM (1.0.5): also read at the end of a confirmation
            
            MXLog.info("Recovery state changed to: \(state), setting local state to \(recoveryStateSubject.value)")
        })
    }
    
    func enable() async -> Result<Void, SecureBackupControllerError> {
        MXLog.info("Enabling secure backup")
        
        do {
            try await encryption.enableBackups()
        } catch {
            MXLog.error("Failed enabling secure backup with error: \(error)")
            
            return .failure(.failedEnablingBackup)
        }
        
        return .success(())
    }
    
    func disable() async -> Result<Void, SecureBackupControllerError> {
        MXLog.info("Disabling secure backup")
        
        do {
            try await encryption.disableRecovery()
        } catch {
            MXLog.error("Failed disabling secure backup with error: \(error)")
            return .failure(.failedDisablingBackup)
        }
        
        return .success(())
    }
    
    func generateRecoveryKey() -> String {
        MXLog.info("Generating recovery key")
        
        let key = SecretStorageKey()
        pendingRecoveryKey = key
        return key.toBase58()
    }
    
    func activateRecoveryKey() async -> Result<Void, SecureBackupControllerError> {
        guard let key = pendingRecoveryKey else {
            MXLog.error("Failed activating recovery key: none has been generated")
            return .failure(.failedActivatingRecoveryKey)
        }
        
        switch await enableRecovery(with: key) {
        case .success:
            pendingRecoveryKey = nil
            return .success(())
        case .failure:
            return .failure(.failedActivatingRecoveryKey)
        }
    }
    
    func generateRecoveryKey(withPassphrase passphrase: String?) async -> Result<String, SecureBackupControllerError> {
        let key = passphrase.map { SecretStorageKey.newFromPassphrase(passphrase: $0) } ?? SecretStorageKey()
        return await enableRecovery(with: key)
    }
    
    func confirmRecoveryKey(_ key: String) async -> Result<Void, SecureBackupControllerError> {
        // AGENT-PLATFORM (1.0.5): the state comes before the end, as the listener's word of it is still on its way.
        isConfirmingRecoveryKeySubject.send(true)
        defer {
            recoveryStateSubject.send(.init(encryption.recoveryState()))
            isConfirmingRecoveryKeySubject.send(false)
        }
        
        do {
            MXLog.info("Confirming recovery key")
            // AGENT-PLATFORM (1.0.5): upstream's `recoverAndFixBackup` could delete the server's backup after one lost request.
            try await encryption.spiralRecoverAndFixBackup(recoveryKey: key)
            return .success(())
        } catch SpiralRecoveryError.SecretsNotImported(let errorMessage) {
            // AGENT-PLATFORM (1.0.5): the key is right; whether that was enough says the verification, not this error.
            let isVerified = encryption.verificationState() == .verified
            MXLog.error("Recovered without all the secrets, verified: \(isVerified), error: \(errorMessage)")
            return isVerified ? .success(()) : .failure(.recoveredWithoutVerification)
        } catch {
            MXLog.info("Failed confirming recovery key with error: \(error)")
            return .failure(.init(recoveryError: error)) // AGENT-PLATFORM (1.0.5)
        }
    }
    
    func checkRecoveryKey(_ key: String) async -> Result<Void, SecureBackupControllerError> {
        do {
            // The SDK has no way to only verify a key, so this recovers (re-imports) the secrets with it, which is harmless as they're already known.
            try await encryption.spiralRecover(recoveryKey: key) // AGENT-PLATFORM (1.0.5)
            return .success(())
        } catch SpiralRecoveryError.SecretsNotImported(let errorMessage) {
            // AGENT-PLATFORM (1.0.5): the key opened the secrets, which is all that is asked here.
            MXLog.info("The recovery key is right, but not all the secrets were taken over: \(errorMessage)")
            return .success(())
        } catch {
            MXLog.info("Recovery key check failed with error: \(error)")
            return .failure(.init(recoveryError: error)) // AGENT-PLATFORM (1.0.5)
        }
    }
    
    func waitForKeyBackupUpload(uploadStateSubject: CurrentValueSubject<SecureBackupSteadyState, Never>) async -> Result<Void, SecureBackupControllerError> {
        do {
            MXLog.info("Waiting for backup upload steady state")
            try await encryption.waitForBackupUploadSteadyState(progressListener: SDKListener.onMainActor { state in
                let uploadState: SecureBackupSteadyState = switch state {
                case .waiting: .waiting
                case .uploading(let backedUpCount, let totalCount): .uploading(uploadedKeyCount: Int(backedUpCount), totalKeyCount: Int(totalCount))
                case .error: .error
                case .done: .done
                }
                
                uploadStateSubject.send(uploadState)
            })
            return .success(())
        } catch let error as SteadyStateError {
            MXLog.error("Failed waiting for backup upload steady state with error: \(error)")
            
            switch error {
            case .BackupDisabled:
                MXLog.error("Key backup disabled, continuing logout.")
                return .success(())
            case .Connection, .Lagged:
                MXLog.error("Key backup upload failure: \(error)")
                return .failure(.failedUploadingForBackup)
            }
        } catch {
            MXLog.error("Unknown key backup upload failure")
            return .failure(.failedUploadingForBackup)
        }
    }
    
    // MARK: - Private
    
    private func enableRecovery(with key: SecretStorageKey) async -> Result<String, SecureBackupControllerError> {
        do {
            if recoveryState.value == .disabled {
                MXLog.info("Enabling recovery")
            } else {
                MXLog.info("Resetting recovery key")
            }
            
            let keyUploadErrored = Mutex(false)
            // Note: `enableRecovery` also handles the reset case (equivalent to `resetRecoveryKey`).
            // Despite the name, it is the correct call for both initial setup and key rotation.
            let recoveryKey = try await encryption.enableRecovery(waitForBackupsToUpload: false, key: key, progressListener: SDKListener.onMainActor { [weak self] state in
                guard let self else { return }
                
                switch state {
                case .starting, .creatingBackup, .creatingRecoveryKey, .backingUp:
                    recoveryStateSubject.send(.settingUp)
                case .done:
                    recoveryStateSubject.send(.enabled)
                case .roomKeyUploadError:
                    MXLog.error("Failed enabling recovery: room key upload error")
                    keyUploadErrored.withLock { $0 = true }
                }
            })
            
            return keyUploadErrored.withLock { $0 } ? .failure(.failedGeneratingRecoveryKey) : .success(recoveryKey)
        } catch {
            MXLog.error("Failed enabling recovery with error: \(error)")
            
            return .failure(.failedGeneratingRecoveryKey)
        }
    }
    
    private func updateBackupStateFromRemote(retry: Bool = true) {
        remoteBackupStateTask = Task { [weak self] in
            guard let self else { return }
            
            do {
                MXLog.info("Checking if backup exists on the server")
                let backupExists = try await self.encryption.backupExistsOnServer()
                
                if Task.isCancelled {
                    return
                }
                
                if !backupExists {
                    keyBackupStateSubject.send(.unknown)
                }
            } catch {
                MXLog.error("Failed retrieving remote backup state with error: \(error)")
                
                if retry {
                    updateBackupStateFromRemote(retry: false)
                }
            }
        }
    }
}

// AGENT-PLATFORM (1.0.5)
private extension SecureBackupRecoveryState {
    init(_ state: RecoveryState) {
        self = switch state {
        case .unknown: .unknown
        case .enabled: .enabled
        case .disabled: .disabled
        case .incomplete: .incomplete
        }
    }
}

// AGENT-PLATFORM (1.0.5)
private extension SecureBackupControllerError {
    /// Only Rust's refusal is about the key. `SecretsNotImported` isn't a failure of its own: each caller answers it.
    init(recoveryError: Error) {
        self = if case SpiralRecoveryError.KeyRefused = recoveryError { .recoveryKeyRefused } else { .recoveryNotDone }
    }
}
