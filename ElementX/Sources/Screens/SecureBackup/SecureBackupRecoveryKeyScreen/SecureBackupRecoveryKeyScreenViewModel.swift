//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias SecureBackupRecoveryKeyScreenViewModelType = StateStoreViewModelV2<SecureBackupRecoveryKeyScreenViewState, SecureBackupRecoveryKeyScreenViewAction>

class SecureBackupRecoveryKeyScreenViewModel: SecureBackupRecoveryKeyScreenViewModelType, SecureBackupRecoveryKeyScreenViewModelProtocol {
    private let secureBackupController: SecureBackupControllerProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    /// AGENT-PLATFORM (1.0.3): how long Retry waits for the recovery state before it says it still can't tell.
    private let retryTimeout: Duration
    private var retryTask: Task<Void, Never>?
    
    @CancellableTask
    private var keyCheckTask: Task<Void, Never>?
    
    private var actionsSubject: PassthroughSubject<SecureBackupRecoveryKeyScreenViewModelAction, Never> = .init()
    var actions: AnyPublisher<SecureBackupRecoveryKeyScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(secureBackupController: SecureBackupControllerProtocol,
         userIndicatorController: UserIndicatorControllerProtocol,
         isModallyPresented: Bool,
         isCheckingKey: Bool = false,
         presentationContext: SecureBackupRecoveryKeyScreenPresentationContext = .standard,
         retryTimeout: Duration = .seconds(10)) { // AGENT-PLATFORM (1.0.3)
        self.secureBackupController = secureBackupController
        self.userIndicatorController = userIndicatorController
        self.retryTimeout = retryTimeout
        
        super.init(initialViewState: .init(isModallyPresented: isModallyPresented,
                                           mode: isCheckingKey ? .checkRecovery : secureBackupController.recoveryState.value.viewMode,
                                           presentationContext: presentationContext,
                                           bindings: .init()))
        
        // The user is taken straight to their new key, which only becomes active once they confirm having saved it.
        generateKeyIfNeeded()
        
        // AGENT-PLATFORM (1.0.3): «Couldn't check your recovery key» settles by itself once the state is known (it
        // usually is after the next sync), rather than wait for a tap that only re-read the cached value.
        secureBackupController.recoveryState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] recoveryState in
                self?.settleUnknownMode(with: recoveryState)
            }
            .store(in: &cancellables)
    }
    
    // AGENT-PLATFORM (1.0.3): the screen can go away mid-wait (Back, a dismissal, a sign-out); its persistent loader
    // must not outlive it.
    isolated deinit {
        endRetry()
    }
    
    // MARK: - Public
    
    override func process(viewAction: SecureBackupRecoveryKeyScreenViewAction) {
        MXLog.info("View model: received view action: \(viewAction)")
        
        switch viewAction {
        case .copyKey:
            UIPasteboard.general.string = state.recoveryKey
            userIndicatorController.submitIndicator(.init(title: UntranslatedL10n.screenRecoveryKeyCopiedToClipboardSpiral)) // AGENT-PLATFORM (Brief 0083, decision 314)
            state.doneButtonEnabled = true
        case .keySaved:
            state.doneButtonEnabled = true
        case .confirmKey:
            Task {
                showLoadingIndicator()
                
                switch await secureBackupController.confirmRecoveryKey(state.bindings.confirmationRecoveryKey) {
                case .success:
                    showSuccessIndicator(title: UntranslatedL10n.screenRecoveryKeyConfirmSuccessSpiral) // AGENT-PLATFORM (Brief 0083, decision 314)
                    actionsSubject.send(.complete)
                case .failure(let error):
                    MXLog.error("Failed confirming recovery key with error: \(error)")
                    // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy.
                    state.bindings.alertInfo = .init(id: .init(),
                                                     title: UntranslatedL10n.screenRecoveryKeyConfirmErrorTitleSpiral,
                                                     message: UntranslatedL10n.screenRecoveryKeyConfirmErrorContentSpiral)
                }
                
                hideLoadingIndicator()
            }
        case .cancel:
            endRetry() // AGENT-PLATFORM (1.0.3)
            actionsSubject.send(.complete)
        case .retry:
            // AGENT-PLATFORM (1.0.2): the unknown state had no way out but Cancel.
            retry()
        case .confirmKeySaved:
            // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy.
            state.bindings.alertInfo = .init(id: .init(),
                                             title: UntranslatedL10n.screenRecoveryKeySetupConfirmationTitleSpiral,
                                             message: UntranslatedL10n.screenRecoveryKeySetupConfirmationDescriptionSpiral,
                                             primaryButton: .init(title: L10n.actionContinue) { [weak self] in
                                                 self?.activateKey()
                                             },
                                             secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
        case .complete:
            actionsSubject.send(.complete)
        case .checkedKeyChanged:
            // Whatever was entered before is no longer what is being checked.
            keyCheckTask = nil
            state.keyValidity = .unchecked
        case .submitCheckedKey:
            checkKey()
        }
    }
    
    private func checkKey() {
        let key = state.bindings.confirmationRecoveryKey
        guard !key.isEmpty else { return }
        
        state.keyValidity = .checking
        
        keyCheckTask = Task { [weak self] in
            guard let self else { return }
            
            let result = await secureBackupController.checkRecoveryKey(key)
            guard !Task.isCancelled else { return }
            
            switch result {
            case .success:
                state.keyValidity = .unchecked
                state.isCompleted = true
            case .failure:
                state.keyValidity = .invalid
            }
        }
    }
    
    private func generateKeyIfNeeded() {
        if state.recoveryKey == nil, state.mode == .setupRecovery || state.mode == .changeRecovery {
            state.recoveryKey = secureBackupController.generateRecoveryKey()
        }
    }
    
    private func activateKey() {
        Task {
            showLoadingIndicator()
            
            switch await secureBackupController.activateRecoveryKey() {
            case .success:
                state.isCompleted = true
            case .failure(let error):
                MXLog.error("Failed activating recovery key with error: \(error)")
                state.bindings.alertInfo = .init(id: .init())
            }
            
            hideLoadingIndicator()
        }
    }
    
    // MARK: - Unknown state (AGENT-PLATFORM, 1.0.3)
    
    /// Shows the state if it is known, otherwise waits for it with a loader, and says so if it still can't be told.
    private func retry() {
        let mode = secureBackupController.recoveryState.value.viewMode
        guard mode == .unknown else {
            state.mode = mode
            generateKeyIfNeeded()
            return
        }
        guard retryTask == nil else { return }
        
        // Cancel stays within reach while it waits.
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorIdentifier,
                                                              type: .modal(progress: .indeterminate, interactiveDismissDisabled: false, allowsInteraction: true),
                                                              title: L10n.commonLoading,
                                                              persistent: true))
        retryTask = Task { [weak self, retryTimeout] in
            try? await Task.sleep(for: retryTimeout)
            guard !Task.isCancelled, let self else { return }
            endRetry()
            guard state.mode == .unknown else { return }
            MXLog.error("The recovery state is still unknown after a retry.")
            state.bindings.alertInfo = .init(id: .init(), title: L10n.commonError, message: L10n.errorNetworkOrServerIssue)
        }
    }
    
    private func settleUnknownMode(with recoveryState: SecureBackupRecoveryState) {
        guard state.mode == .unknown, recoveryState.viewMode != .unknown else { return }
        endRetry()
        state.mode = recoveryState.viewMode
        generateKeyIfNeeded() // As upstream's init does for a state known from the start.
    }
    
    private func endRetry() {
        guard let retryTask else { return }
        retryTask.cancel()
        self.retryTask = nil
        hideLoadingIndicator()
    }
    
    // AGENT-PLATFORM (1.0.3): per screen, so an old screen's late deinit can't take down a newer one's loader.
    private let loadingIndicatorIdentifier = "\(SecureBackupRecoveryKeyScreenViewModel.self)-Loading-\(UUID().uuidString)"
    
    private func showLoadingIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorIdentifier,
                                                              type: .modal,
                                                              title: L10n.commonLoading,
                                                              persistent: true))
    }
    
    private func hideLoadingIndicator() {
        userIndicatorController.retractIndicatorWithId(loadingIndicatorIdentifier)
    }
    
    private func showSuccessIndicator(title: String) {
        userIndicatorController.submitIndicator(.init(id: .init(),
                                                      type: .toast(progress: nil),
                                                      title: title,
                                                      icon: \.check,
                                                      persistent: false))
    }
}

private extension SecureBackupRecoveryState {
    var viewMode: SecureBackupRecoveryKeyScreenViewMode {
        switch self {
        case .disabled:
            return .setupRecovery
        case .enabled:
            return .changeRecovery
        case .incomplete:
            return .fixRecovery
        default:
            return .unknown
        }
    }
}
