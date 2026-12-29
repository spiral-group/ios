//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import enum MatrixRustSDK.ClientError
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
    
    // AGENT-PLATFORM (1.0.5): a device of the person's own that isn't confirmed refuses every send of a verification with
    // somebody else. Whatever step it stops at, the screen ends and says so; asked again, it starts afresh.
    enum Step: CaseIterable { case request, accept, start, approve }
    
    @Test(arguments: Step.allCases)
    func oneStoppedByAnOwnDeviceSaysSo(at step: Step) async throws {
        let controller = SessionVerificationControllerProxyMock.configureMock(requestDelay: .milliseconds(20))
        let accepts: () async -> Result<Void, SessionVerificationControllerProxyError> = { [weak controller] in
            Task { controller?.actions.send(.acceptedVerificationRequest) }
            return .success(())
        }
        controller.requestUserVerificationClosure = { _ in await accepts() }
        controller.acceptVerificationRequestClosure = accepts
        switch step {
        case .request: controller.requestUserVerificationClosure = { _ in .failure(.ownDevicesUnconfirmed) }
        case .accept: controller.acceptVerificationRequestClosure = { .failure(.ownDevicesUnconfirmed) }
        case .start: controller.startSasVerificationClosure = { .failure(.ownDevicesUnconfirmed) }
        case .approve: controller.approveVerificationClosure = { .failure(.ownDevicesUnconfirmed) }
        }
        let flow: SessionVerificationScreenFlow = step == .accept
            ? .userResponder(requestDetails: SessionVerificationRequestDetailsView_Previews.details)
            : .userInitiator(userID: "@bob:matrix.org")
        let viewModel = SessionVerificationScreenViewModel(sessionVerificationControllerProxy: controller, flow: flow, userSession: UserSessionMock(.init()))
        let context = viewModel.context
        
        let cancelled = deferFulfillment(context.$viewState) { $0.verificationState == .cancelled }
        if step == .approve {
            let challenge = deferFulfillment(context.$viewState) { $0.verificationState == .showingChallenge(emojis: SessionVerificationControllerProxyMock.emojis) }
            context.send(viewAction: .requestVerification)
            try await challenge.fulfill()
            context.send(viewAction: .accept)
        } else {
            context.send(viewAction: step == .accept ? .acceptVerificationRequest : .requestVerification)
        }
        try await cancelled.fulfill()
        
        #expect(context.viewState.message == UntranslatedL10n.screenSessionVerificationOwnDeviceNotVerified)
        // The button that comes with it opens the page that device can be removed on, and ends nothing.
        let devices = deferFulfillment(viewModel.actions) { if case .showDevices = $0 { true } else { false } }
        context.send(viewAction: .showDevices)
        try await devices.fulfill()
        #expect(context.viewState.verificationState == .cancelled)
        // A cancel would be refused by the same rule, whoever asks for it.
        context.send(viewAction: .cancel)
        viewModel.stop()
        #expect(!controller.cancelVerificationCalled)
        #expect(context.viewState.verificationState == .cancelled)
        
        context.send(viewAction: .restart)
        #expect(context.viewState.verificationState == .initial)
        #expect(!context.viewState.isStoppedByOwnDevice)
    }
    
    /// The error of a refused cancel or decline names the other person and the devices that stopped it: the log says its kind.
    @Test
    func aRefusedCancelNamesNobodyInTheLog() {
        let refused = ClientError.Generic(msg: "@bob:spiral.md has unsigned devices: BOBDEVICE", details: "@bob:spiral.md")
        #expect(SessionVerificationControllerProxy.kind(of: refused) == "client")
        let api = ClientError.MatrixApi(kind: .forbidden, code: "M_FORBIDDEN", msg: "@bob:spiral.md isn't here", details: nil)
        #expect(SessionVerificationControllerProxy.kind(of: api) == "server, M_FORBIDDEN")
    }
    
    /// Any other failure keeps Element's way: a request that wasn't sent can be sent again.
    @Test
    func anotherFailureNamesNoOwnDevice() async throws {
        let controller = SessionVerificationControllerProxyMock.configureMock()
        controller.requestUserVerificationReturnValue = .failure(.failedRequestingVerification)
        let viewModel = SessionVerificationScreenViewModel(sessionVerificationControllerProxy: controller,
                                                           flow: .userInitiator(userID: "@bob:matrix.org"),
                                                           userSession: UserSessionMock(.init()))
        
        let back = deferFulfillment(viewModel.context.$viewState, keyPath: \.verificationState, transitionValues: [.requestingVerification, .initial])
        viewModel.context.send(viewAction: .requestVerification)
        try await back.fulfill()
        
        #expect(!viewModel.context.viewState.isStoppedByOwnDevice)
    }
    
    // AGENT-PLATFORM (1.0.5, Q9): Element X 26.12.3's account info card, always, as upstream and Android show it.
    @Test("A request names the account it is for, and the name follows the profile")
    func requestNamesTheAccount() async throws {
        let clientProxy = ClientProxyMock(.init(userID: "@alice:spiral.md", displayName: "Alice"))
        let profile = CurrentValueSubject<UserProfile, Never>(clientProxy.userProfilePublisher.value)
        clientProxy.userProfilePublisher = profile.asCurrentValuePublisher()
        let responder = SessionVerificationScreenViewModel(sessionVerificationControllerProxy: SessionVerificationControllerProxyMock.configureMock(),
                                                           flow: .deviceResponder(requestDetails: SessionVerificationRequestDetailsView_Previews.details),
                                                           userSession: UserSessionMock(.init(clientProxy: clientProxy)))
        
        #expect(responder.context.viewState.account == UserProfile(userID: "@alice:spiral.md", displayName: "Alice"))
        
        let deferred = deferFulfillment(responder.context.$viewState) { $0.account.displayName == "Alice Liddell" }
        profile.send(UserProfile(userID: "@alice:spiral.md", displayName: "Alice Liddell"))
        try await deferred.fulfill()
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
