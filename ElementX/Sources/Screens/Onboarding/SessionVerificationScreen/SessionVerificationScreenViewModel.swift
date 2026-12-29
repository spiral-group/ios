//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias SessionVerificationViewModelType = StateStoreViewModel<SessionVerificationScreenViewState, SessionVerificationScreenViewAction>

class SessionVerificationScreenViewModel: SessionVerificationViewModelType, SessionVerificationScreenViewModelProtocol {
    private let sessionVerificationControllerProxy: SessionVerificationControllerProxyProtocol
    private let flow: SessionVerificationScreenFlow
    
    private var stateMachine: SessionVerificationScreenStateMachine
    /// AGENT-PLATFORM (1.0.4): which `cancelVerification()` is the latest, see there.
    private var cancellationGeneration = 0
    
    private var actionsSubject: PassthroughSubject<SessionVerificationScreenViewModelAction, Never> = .init()
    
    var actions: AnyPublisher<SessionVerificationScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(sessionVerificationControllerProxy: SessionVerificationControllerProxyProtocol,
         flow: SessionVerificationScreenFlow,
         userSession: UserSessionProtocol,
         verificationState: SessionVerificationScreenStateMachine.State = .initial) {
        self.sessionVerificationControllerProxy = sessionVerificationControllerProxy
        self.flow = flow
        
        stateMachine = SessionVerificationScreenStateMachine(state: verificationState)
        
        super.init(initialViewState: .init(flow: flow,
                                           learnMoreURL: userSession.userSettings.app.encryptionURL,
                                           account: userSession.clientProxy.userProfilePublisher.value, // AGENT-PLATFORM (1.0.5, Q9)
                                           verificationState: verificationState),
                   mediaProvider: userSession.mediaProvider)
        
        // AGENT-PLATFORM (1.0.5, Q9): the account's name and avatar as they load.
        userSession.clientProxy.userProfilePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.state.account = $0 }
            .store(in: &cancellables)
        
        setupStateMachine()
        
        sessionVerificationControllerProxy.actions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] callback in
                guard let self else { return }
                
                switch callback {
                case .receivedVerificationRequest:
                    break // Incoming verification requests are handled on the higher levels
                case .acceptedVerificationRequest:
                    self.stateMachine.processEvent(.didAcceptVerificationRequest)
                case .startedSasVerification:
                    self.stateMachine.processEvent(.didStartSasVerification)
                case .receivedVerificationData(let emojis):
                    guard self.stateMachine.state == .sasVerificationStarted else {
                        MXLog.warning("Callbacks: Ignoring receivedVerificationData due to invalid state.")
                        return
                    }
                    
                    self.stateMachine.processEvent(.didReceiveChallenge(emojis: emojis))
                case .finished:
                    self.stateMachine.processEvent(.didAcceptChallenge)
                case .cancelled:
                    self.stateMachine.processEvent(.didCancel)
                case .failed:
                    self.stateMachine.processEvent(.didFail)
                }
            }
            .store(in: &cancellables)
        
        switch flow {
        case .deviceResponder(let details), .userResponder(let details):
            Task {
                await self.sessionVerificationControllerProxy.acknowledgeVerificationRequest(details: details)
            }
        default:
            break
        }
    }
    
    override func process(viewAction: SessionVerificationScreenViewAction) {
        switch viewAction {
        case .acceptVerificationRequest:
            stateMachine.processEvent(.acceptVerificationRequest)
        case .ignoreVerificationRequest:
            actionsSubject.send(.finished)
        case .requestVerification:
            stateMachine.processEvent(.requestVerification)
        case .restart:
            state.isStoppedByOwnDevice = false // AGENT-PLATFORM (1.0.5)
            stateMachine.processEvent(.restart)
        case .accept:
            stateMachine.processEvent(.acceptChallenge)
        case .decline:
            stateMachine.processEvent(.declineChallenge)
        case .cancel:
            // AGENT-PLATFORM (1.0.5): one stopped by an own device has ended, and its cancel would be refused as well.
            if !state.isStoppedByOwnDevice { stateMachine.processEvent(.cancel) }
            actionsSubject.send(.finished)
        case .done:
            actionsSubject.send(.finished)
        case .showDevices: // AGENT-PLATFORM (1.0.5)
            actionsSubject.send(.showDevices)
        }
    }
    
    func stop() {
        switch stateMachine.state {
        case .initial, .verified, .cancelled: // non-cancellable states
            return
        default:
            stateMachine.processEvent(.cancel)
        }
    }
    
    // MARK: - Private
    
    private func setupStateMachine() {
        stateMachine.addTransitionHandler { [weak self] context in
            guard let self else { return }
            
            state.verificationState = context.toState
            
            switch (context.fromState, context.event, context.toState) {
            case (.initial, .acceptVerificationRequest, .acceptingVerificationRequest):
                acceptVerificationRequest()
            case (.initial, .requestVerification, .requestingVerification):
                Task {
                    switch await self.requestVerification() {
                    case .success:
                        // Need to wait for the callback from the remote
                        break
                    case .failure(let error):
                        self.verificationFailed(error) // AGENT-PLATFORM (1.0.5)
                    }
                }
            case (.acceptingVerificationRequest, .didAcceptVerificationRequest, .verificationRequestAccepted),
                 (.requestingVerification, .didAcceptVerificationRequest, .verificationRequestAccepted):
                // Either side may start the SAS verification, the SDK resolves the conflict if both do.
                startSasVerification()
            case (.showingChallenge, .acceptChallenge, .acceptingChallenge):
                acceptChallenge()
            case (.showingChallenge, .declineChallenge, .decliningChallenge):
                declineChallenge()
            case (_, .cancel, .cancelling),
                 // AGENT-PLATFORM (1.0.4): a failure mid-flow cancels it (see the state machine).
                 (_, .didFail, .cancelling):
                cancelVerification()
            case (_, _, .verified):
                actionsSubject.send(.finished)
            case (.initial, _, .cancelled):
                switch flow {
                case .deviceResponder, .userResponder:
                    actionsSubject.send(.finished)
                default:
                    break
                }
            default:
                break
            }
        }
        
        stateMachine.addErrorHandler { context in
            MXLog.error("Failed transition with context: \(context)")
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): one stopped by a device of the person's own ends here and says so, whatever step it was at: the
    /// SDK doesn't pick it up where it was. Element's screen went back without a word, or named reasons that weren't it.
    /// No cancel goes out: in the chat with that person it is refused by the same rule.
    private func verificationFailed(_ error: SessionVerificationControllerProxyError) {
        guard error == .ownDevicesUnconfirmed, state.isWaiting else {
            stateMachine.processEvent(.didFail)
            return
        }
        state.isStoppedByOwnDevice = true
        // The person's own cancel is out already: it ends the screen.
        if stateMachine.state != .cancelling {
            stateMachine.processEvent(.didCancel)
        }
    }
    
    private func acceptVerificationRequest() {
        Task {
            guard flow.isResponder else {
                fatalError("Incorrect API usage.")
            }
            
            switch await sessionVerificationControllerProxy.acceptVerificationRequest() {
            case .success:
                // Need to wait for the callback from the remote
                break
            case .failure(let error):
                verificationFailed(error) // AGENT-PLATFORM (1.0.5)
            }
        }
    }
    
    private func requestVerification() async -> Result<Void, SessionVerificationControllerProxyError> {
        switch flow {
        case .deviceInitiator:
            return await sessionVerificationControllerProxy.requestDeviceVerification()
        case .userInitiator(let userID):
            return await sessionVerificationControllerProxy.requestUserVerification(userID)
        default:
            fatalError("Incorrect API usage.")
        }
    }
    
    private func cancelVerification() {
        // AGENT-PLATFORM (1.0.4): the SDK reports `cancelled` before its cancel is sent, so the person
        // may already have tapped Retry when this returns. Only the latest cancel, while the screen
        // is still cancelling, moves the state.
        cancellationGeneration += 1
        let generation = cancellationGeneration
        Task {
            let result = await sessionVerificationControllerProxy.cancelVerification()
            guard generation == cancellationGeneration, stateMachine.state == .cancelling else {
                MXLog.info("Ignoring the result of a cancel that is no longer current.")
                return
            }
            switch result {
            case .success:
                stateMachine.processEvent(.didCancel)
            case .failure:
                stateMachine.processEvent(.didFail)
            }
        }
    }
    
    private func startSasVerification() {
        Task {
            switch await sessionVerificationControllerProxy.startSasVerification() {
            case .success:
                // Need to wait for the callback from the remote
                break
            case .failure(let error):
                verificationFailed(error) // AGENT-PLATFORM (1.0.5)
            }
        }
    }
    
    private func acceptChallenge() {
        Task {
            switch await sessionVerificationControllerProxy.approveVerification() {
            case .success:
                // Need to wait for the callback from the remote
                break
            case .failure(let error):
                verificationFailed(error) // AGENT-PLATFORM (1.0.5)
            }
        }
    }
    
    private func declineChallenge() {
        Task {
            switch await sessionVerificationControllerProxy.declineVerification() {
            case .success:
                stateMachine.processEvent(.didCancel)
            case .failure:
                stateMachine.processEvent(.didFail)
            }
        }
    }
}
