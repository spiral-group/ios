//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
struct SessionVerificationViewModelTests {
    var viewModel: SessionVerificationScreenViewModelProtocol!
    var context: SessionVerificationViewModelType.Context!
    var sessionVerificationController: SessionVerificationControllerProxyMock!
    
    init() throws {
        sessionVerificationController = SessionVerificationControllerProxyMock.configureMock(requestDelay: .milliseconds(500))
        viewModel = SessionVerificationScreenViewModel(sessionVerificationControllerProxy: sessionVerificationController,
                                                       flow: .deviceInitiator,
                                                       userSession: UserSessionMock(.init()))
        context = viewModel.context
    }
    
    @Test
    func requestVerification() async throws {
        #expect(context.viewState.verificationState == .initial)
        
        context.send(viewAction: .requestVerification)
        
        try await Task.sleep(for: .milliseconds(100))
        #expect(sessionVerificationController.requestDeviceVerificationCallsCount == 1)
        #expect(context.viewState.verificationState == .requestingVerification)
    }
    
    @Test
    func verificationCancellation() async throws {
        #expect(context.viewState.verificationState == .initial)
        
        context.send(viewAction: .requestVerification)
        
        viewModel.stop()
        
        #expect(context.viewState.verificationState == .cancelling)
        
        let deferred = deferFulfillment(context.$viewState) { state in
            state.verificationState == .cancelled
        }
        
        try await deferred.fulfill()
        
        #expect(context.viewState.verificationState == .cancelled)
        
        context.send(viewAction: .restart)
        
        #expect(context.viewState.verificationState == .initial)
        
        #expect(sessionVerificationController.requestDeviceVerificationCallsCount == 1)
        #expect(sessionVerificationController.cancelVerificationCallsCount == 1)
    }
    
    @Test
    mutating func receiveChallenge() async throws {
        try await setupChallengeReceived()
    }
    
    @Test
    mutating func acceptChallenge() async throws {
        try await setupChallengeReceived()
        
        let deferred = deferFulfillment(sessionVerificationController.actions
            .delay(for: .seconds(0.1), scheduler: DispatchQueue.main)) { callback in
                if case .finished = callback {
                    return true
                }
                return false
            }
        
        context.send(viewAction: .accept)
        
        try await deferred.fulfill()
        
        #expect(context.viewState.verificationState == .verified)
        #expect(sessionVerificationController.approveVerificationCallsCount == 1)
    }
    
    @Test
    mutating func declineChallenge() async throws {
        try await setupChallengeReceived()
        
        let deferred = deferFulfillment(sessionVerificationController.actions
            .delay(for: .seconds(0.1), scheduler: DispatchQueue.main)) { callback in
                if case .cancelled = callback {
                    return true
                }
                return false
            }
        
        context.send(viewAction: .decline)
        
        try await deferred.fulfill()
        
        #expect(context.viewState.verificationState == .cancelled)
        #expect(sessionVerificationController.declineVerificationCallsCount == 1)
    }
    
    // AGENT-PLATFORM (1.0.4, staging walk 2026-12-13): a failed SAS start used to leave the screen
    // waiting until the person cancelled; it now cancels the flow so the other side stops waiting too.
    @Test
    func failedSasStartCancelsTheFlow() async throws {
        sessionVerificationController.startSasVerificationClosure = { .failure(.failedStartingSasVerification) }
        
        let deferred = deferFulfillment(context.$viewState) { state in
            state.verificationState == .cancelled
        }
        
        context.send(viewAction: .requestVerification)
        try await deferred.fulfill()
        
        #expect(sessionVerificationController.startSasVerificationCallsCount == 1)
        #expect(sessionVerificationController.cancelVerificationCallsCount == 1)
    }
    
    /// The real path: the SDK's start returns success and reports the failure through the delegate.
    @Test
    func failureReportedAfterSasStartCancelsTheFlow() async throws {
        sessionVerificationController.startSasVerificationClosure = { [weak sessionVerificationController] in
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                sessionVerificationController?.actions.send(.startedSasVerification)
                try? await Task.sleep(for: .milliseconds(100))
                sessionVerificationController?.actions.send(.failed)
            }
            return .success(())
        }
        
        let deferred = deferFulfillment(context.$viewState) { state in
            state.verificationState == .cancelled
        }
        
        context.send(viewAction: .requestVerification)
        try await deferred.fulfill()
        
        #expect(sessionVerificationController.cancelVerificationCallsCount == 1)
    }
    
    @Test
    func failedAutomaticCancellationEndsCancelled() async throws {
        sessionVerificationController.startSasVerificationClosure = { .failure(.failedStartingSasVerification) }
        sessionVerificationController.cancelVerificationClosure = { .failure(.failedCancellingVerification) }
        
        let deferred = deferFulfillment(context.$viewState) { state in
            state.verificationState == .cancelled
        }
        
        context.send(viewAction: .requestVerification)
        try await deferred.fulfill()
        
        #expect(sessionVerificationController.cancelVerificationCallsCount == 1)
    }
    
    /// The SDK reports `cancelled` before its cancel is sent; a Retry in between must not get the cancel's late result.
    @Test
    func lateCancellationResultDoesNotReachARetry() async throws {
        let controller = sessionVerificationController!
        controller.startSasVerificationClosure = { [weak controller] in
            guard let controller else { return .success(()) }
            if controller.startSasVerificationCallsCount == 1 {
                return .failure(.failedStartingSasVerification)
            }
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                controller.actions.send(.startedSasVerification)
                try? await Task.sleep(for: .milliseconds(1500))
                controller.actions.send(.receivedVerificationData(SessionVerificationControllerProxyMock.emojis))
            }
            return .success(())
        }
        controller.cancelVerificationClosure = { [weak controller] in
            controller?.actions.send(.cancelled)
            try? await Task.sleep(for: .milliseconds(1500))
            return .success(())
        }
        
        let cancelled = deferFulfillment(context.$viewState) { state in
            state.verificationState == .cancelled
        }
        context.send(viewAction: .requestVerification)
        try await cancelled.fulfill()
        
        let challenge = deferFulfillment(context.$viewState) { state in
            state.verificationState == .showingChallenge(emojis: SessionVerificationControllerProxyMock.emojis)
        }
        context.send(viewAction: .restart)
        context.send(viewAction: .requestVerification)
        try await challenge.fulfill()
        
        #expect(controller.cancelVerificationCallsCount == 1)
        #expect(controller.startSasVerificationCallsCount == 2)
    }
    
    @Test
    func responderFailureEndsCancelled() async throws {
        let controller = SessionVerificationControllerProxyMock.configureMock(requestDelay: .milliseconds(100))
        controller.acceptVerificationRequestClosure = { [weak controller] in
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                controller?.actions.send(.acceptedVerificationRequest)
            }
            return .success(())
        }
        controller.startSasVerificationClosure = { .failure(.failedStartingSasVerification) }
        let responder = SessionVerificationScreenViewModel(sessionVerificationControllerProxy: controller,
                                                           flow: .userResponder(requestDetails: SessionVerificationRequestDetailsView_Previews.details),
                                                           userSession: UserSessionMock(.init()))
        
        let deferred = deferFulfillment(responder.context.$viewState) { state in
            state.verificationState == .cancelled
        }
        responder.context.send(viewAction: .acceptVerificationRequest)
        try await deferred.fulfill()
        
        #expect(controller.cancelVerificationCallsCount == 1)
    }
    
    // MARK: - Private
    
    private mutating func setupChallengeReceived() async throws {
        let actionsPublisher = sessionVerificationController.actions.delay(for: .seconds(0.1), scheduler: DispatchQueue.main)
        
        let deferred = deferFulfillment(actionsPublisher,
                                        keyPath: \.self,
                                        transitionValues: [.acceptedVerificationRequest,
                                                           .startedSasVerification,
                                                           .receivedVerificationData(SessionVerificationControllerProxyMock.emojis)])
        context.send(viewAction: .requestVerification)
        try await deferred.fulfill()
        
        #expect(context.viewState.verificationState == .showingChallenge(emojis: SessionVerificationControllerProxyMock.emojis))
        #expect(sessionVerificationController.requestDeviceVerificationCallsCount == 1)
        #expect(sessionVerificationController.startSasVerificationCallsCount == 1)
    }
}
