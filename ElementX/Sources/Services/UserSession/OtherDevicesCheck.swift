//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): what a sign-out asks first: whether another device could confirm this one, or the encrypted
// chats go with it. The SDK answers from what this phone has stored, so mostly without a connection too; it asks the
// server only while no identity of one's own is stored, as right after a sign-in.

import Foundation
import MatrixRustSDK

enum OtherDevicesCheck: Equatable {
    case known(hasOtherVerifiedDevice: Bool)
    /// The server didn't answer.
    case noServer
    /// Anything else.
    case failed
}

extension ClientProxyProtocol {
    func checkForOtherDevices(atMost timeout: Duration = .seconds(10)) async -> OtherDevicesCheck {
        let request = Task { await hasDevicesToVerifyAgainst() }
        guard await UserSessionManager.wait(for: Task { _ = await request.value }, atMost: timeout) else { return .noServer }
        switch await request.value {
        case .success(let hasOtherVerifiedDevice):
            return .known(hasOtherVerifiedDevice: hasOtherVerifiedDevice)
        case .failure(.sdkError(ClientError.MatrixApi)):
            return .failed // Refused, so it answered.
        case .failure:
            return await canReachServer(atMost: timeout) ? .failed : .noServer
        }
    }
    
    /// `canReachServer()`, or `false` when it takes longer than `timeout`. The request carries on.
    func canReachServer(atMost timeout: Duration) async -> Bool {
        let request = Task { await canReachServer() }
        guard await UserSessionManager.wait(for: Task { _ = await request.value }, atMost: timeout) else { return false }
        return await request.value
    }
}
