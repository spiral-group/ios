//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK

private final class WeakSessionVerificationControllerProxy: SessionVerificationControllerDelegate {
    @MainActor private weak var proxy: SessionVerificationControllerProxy?
    
    @MainActor init(proxy: SessionVerificationControllerProxy) {
        self.proxy = proxy
    }
    
    // MARK: - SessionVerificationControllerDelegate
    
    // The delegate methods are called by the SDK from arbitrary threads,
    // hop to the main actor where the proxy lives.
    
    func didReceiveVerificationRequest(details: MatrixRustSDK.SessionVerificationRequestDetails) {
        Task { @MainActor in
            self.proxy?.didReceiveVerificationRequest(details: details)
        }
    }
    
    func didReceiveVerificationData(data: MatrixRustSDK.SessionVerificationData) {
        switch data {
        // We can handle only emojis for now
        case .emojis(let emojis, let indices):
            Task { @MainActor in
                self.proxy?.didReceiveData(emojis, indices: indices)
            }
        default:
            break
        }
    }
    
    func didAcceptVerificationRequest() {
        Task { @MainActor in
            self.proxy?.didAcceptVerificationRequest()
        }
    }
    
    func didStartSasVerification() {
        Task { @MainActor in
            self.proxy?.didStartSasVerification()
        }
    }
    
    func didFail() {
        Task { @MainActor in
            self.proxy?.didFail()
        }
    }
    
    func didCancel() {
        Task { @MainActor in
            self.proxy?.didCancel()
        }
    }
    
    func didFinish() {
        Task { @MainActor in
            self.proxy?.didFinish()
        }
    }
}

class SessionVerificationControllerProxy: SessionVerificationControllerProxyProtocol {
    private let sessionVerificationController: SessionVerificationController
    
    init(sessionVerificationController: SessionVerificationController) {
        self.sessionVerificationController = sessionVerificationController
        sessionVerificationController.setDelegate(delegate: WeakSessionVerificationControllerProxy(proxy: self))
    }
    
    deinit {
        sessionVerificationController.setDelegate(delegate: nil)
    }
    
    let actions = PassthroughSubject<SessionVerificationControllerProxyAction, Never>()
    
    func acknowledgeVerificationRequest(details: SessionVerificationRequestDetails) async -> Result<Void, SessionVerificationControllerProxyError> {
        MXLog.info("Acknowledging verification request")
        
        do {
            try await sessionVerificationController.acknowledgeVerificationRequest(senderId: details.senderProfile.id, flowId: details.flowID)
            return .success(())
        } catch {
            MXLog.error("Failed requesting session verification: \(Self.kind(of: error))") // AGENT-PLATFORM (1.0.5)
            return .failure(.failedAcknowledgingVerificationRequest)
        }
    }
    
    func acceptVerificationRequest() async -> Result<Void, SessionVerificationControllerProxyError> {
        MXLog.info("Accepting verification request")
        
        do {
            try await sessionVerificationController.acceptVerificationRequest()
            
            MXLog.info("Accepted verification request")
            actions.send(.acceptedVerificationRequest)
            
            return .success(())
        } catch SpiralVerificationError.OwnDevicesUnconfirmed {
            return stoppedByOwnDevice() // AGENT-PLATFORM (1.0.5)
        } catch {
            MXLog.error("Failed requesting session verification: \(Self.kind(of: error))") // AGENT-PLATFORM (1.0.5)
            return .failure(.failedAcceptingVerificationRequest)
        }
    }
    
    func requestDeviceVerification() async -> Result<Void, SessionVerificationControllerProxyError> {
        MXLog.info("Requesting device verification")
        
        do {
            try await sessionVerificationController.requestDeviceVerification()
            return .success(())
        } catch {
            MXLog.error("Failed requesting device verification: \(Self.kind(of: error))") // AGENT-PLATFORM (1.0.5)
            return .failure(.failedRequestingVerification)
        }
    }
    
    func requestUserVerification(_ userID: String) async -> Result<Void, SessionVerificationControllerProxyError> {
        MXLog.info("Requesting user verification")
        
        do {
            try await sessionVerificationController.requestUserVerification(userId: userID)
            return .success(())
        } catch SpiralVerificationError.OwnDevicesUnconfirmed {
            return stoppedByOwnDevice() // AGENT-PLATFORM (1.0.5)
        } catch {
            MXLog.error("Failed requesting verification: \(Self.kind(of: error))") // AGENT-PLATFORM (1.0.5)
            return .failure(.failedRequestingVerification)
        }
    }
    
    func startSasVerification() async -> Result<Void, SessionVerificationControllerProxyError> {
        MXLog.info("Starting SAS verification")
        
        do {
            try await sessionVerificationController.startSasVerification()
            return .success(())
        } catch SpiralVerificationError.OwnDevicesUnconfirmed {
            return stoppedByOwnDevice() // AGENT-PLATFORM (1.0.5)
        } catch {
            MXLog.error("Failed starting SAS verification: \(Self.kind(of: error))") // AGENT-PLATFORM (1.0.5)
            return .failure(.failedStartingSasVerification)
        }
    }
    
    func approveVerification() async -> Result<Void, SessionVerificationControllerProxyError> {
        MXLog.info("Approving verification")
        
        do {
            try await sessionVerificationController.approveVerification()
            return .success(())
        } catch SpiralVerificationError.OwnDevicesUnconfirmed {
            return stoppedByOwnDevice() // AGENT-PLATFORM (1.0.5)
        } catch {
            MXLog.error("Failed approving verification: \(Self.kind(of: error))") // AGENT-PLATFORM (1.0.5)
            return .failure(.failedApprovingVerification)
        }
    }
    
    func declineVerification() async -> Result<Void, SessionVerificationControllerProxyError> {
        MXLog.info("Declining verification")
        
        do {
            try await sessionVerificationController.declineVerification()
            return .success(())
        } catch {
            MXLog.error("Failed declining verification: \(Self.kind(of: error))") // AGENT-PLATFORM (1.0.5)
            return .failure(.failedDecliningVerification)
        }
    }
    
    func cancelVerification() async -> Result<Void, SessionVerificationControllerProxyError> {
        MXLog.info("Cancelling verification")
        
        do {
            try await sessionVerificationController.cancelVerification()
            return .success(())
        } catch {
            MXLog.error("Failed cancelling verification: \(Self.kind(of: error))") // AGENT-PLATFORM (1.0.5)
            return .failure(.failedCancellingVerification)
        }
    }
    
    // MARK: - Private
    
    /// AGENT-PLATFORM (1.0.5): what a log says of a step that failed. In a chat the whole error names the other person and
    /// the devices that stopped it.
    static func kind(of error: Error) -> String {
        switch error {
        case ClientError.MatrixApi(_, let code, _, _): "server, \(code)"
        case is ClientError: "client"
        default: "\(type(of: error))"
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): encryption refuses to send while a device of the person's own isn't confirmed. The SDK's error
    /// names the devices, so it isn't logged.
    private func stoppedByOwnDevice() -> Result<Void, SessionVerificationControllerProxyError> {
        MXLog.warning("The verification was stopped by a device of one's own that isn't confirmed")
        return .failure(.ownDevicesUnconfirmed)
    }
    
    fileprivate func didReceiveVerificationRequest(details: MatrixRustSDK.SessionVerificationRequestDetails) {
        MXLog.info("Received verification request") // AGENT-PLATFORM (1.0.5): not who asks, nor their device.
        
        let details = SessionVerificationRequestDetails(senderProfile: UserProfile(rustUserProfile: details.senderProfile),
                                                        flowID: details.flowId,
                                                        deviceID: details.deviceId,
                                                        deviceDisplayName: details.deviceDisplayName,
                                                        firstSeenDate: Date(timeIntervalSince1970: TimeInterval(details.firstSeenTimestamp / 1000)))
        
        actions.send(.receivedVerificationRequest(details: details))
    }
    
    fileprivate func didAcceptVerificationRequest() {
        // Only called when the other device accepted our request. Accepting an incoming one is
        // reported from the `acceptVerificationRequest` method above.
        MXLog.info("Verification request accepted by the other device")
        actions.send(.acceptedVerificationRequest)
    }
    
    fileprivate func didStartSasVerification() {
        MXLog.info("Started SAS verification")
        
        actions.send(.startedSasVerification)
    }
    
    fileprivate func didReceiveData(_ data: [MatrixRustSDK.SessionVerificationEmoji], indices: Data) {
        MXLog.info("Received verification data")
        
        actions.send(.receivedVerificationData(zip(data, indices).map { emoji, index in
            SessionVerificationEmoji(index: Int(index), symbol: emoji.symbol(), description: emoji.description())
        }))
    }
    
    fileprivate func didFail() {
        actions.send(.failed)
    }
    
    fileprivate func didFinish() {
        actions.send(.finished)
    }
    
    fileprivate func didCancel() {
        actions.send(.cancelled)
    }
}
