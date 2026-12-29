//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, DECISIONS 2026-12-18): a call's decline, a poll's vote and a poll's end go through Spiral's
// own direct sends (SDK `spiral_direct_send.rs`), never the room's send queue. Encryption refusing one in the queue
// wedged it at the queue's head with no row to show it, and every later message of the room waited behind it unseen.
// Sent directly, a refusal comes back to the caller, and the queue never holds it.
//

import Foundation
import MatrixRustSDK

/// Why a call's decline, a poll's vote or a poll's end was not sent. Nothing of it is left in the room's send queue.
nonisolated enum SpiralDirectSendFailure: Error, Equatable {
    /// A verified user's unsigned device or new identity: resolved as a queued message's is, then sent again.
    case verifiedUser(TimelineItemSendFailure.VerifiedUser)
    /// This session isn't verified: only the person's own verification resolves it.
    case crossVerificationRequired
    /// A failure that may pass (no network, a timeout, the server's own failure, the SDK's 20 s bound on the send). It
    /// may have reached the server all the same, and a try again goes under a new transaction ID. A decline first reads
    /// the call's notification event, outside that bound, so one attempt can take longer than 20 s.
    case transient
    /// Refused for good: the same send won't do better.
    case failed
    /// The person voted again before this vote was sent, or before its try again: the newer vote is the one that counts.
    case superseded

    init(_ error: SpiralDirectSendError) {
        switch error {
        case .InsecureDevices(let userDeviceMap): self = .verifiedUser(.hasUnsignedDevice(devices: userDeviceMap))
        case .IdentityViolations(let users): self = .verifiedUser(.changedIdentity(users: users))
        case .CrossVerificationRequired: self = .crossVerificationRequired
        case .Transient: self = .transient
        case .Failed: self = .failed
        }
    }

    /// What failed, by kind only. Never the users or devices a refusal names: logs are mailed to support.
    var logDescription: String {
        switch self {
        case .verifiedUser(let failure): failure.logDescription
        case .crossVerificationRequired: "this session isn't verified"
        case .transient: "a failure that may pass"
        case .failed: "refused for good"
        case .superseded: "superseded by a newer send"
        }
    }

    /// Any error from a direct send: the SDK's typed one, else a failure not worth trying again.
    init(sdkError error: Error) {
        if let error = error as? SpiralDirectSendError {
            self.init(error)
        } else {
            self = .failed
        }
    }
}

/// A direct send's one bounded try again after a transient failure.
enum SpiralDirectSendRetry {
    typealias Sleep = (Duration) async throws -> Void

    /// How long to wait before the try again: a dropped network often comes back within it.
    static let delay: Duration = .seconds(2)
    static let realSleep: Sleep = { try await Task.sleep(for: $0) }

    /// Sends with `attempt`; a transient failure is tried once more after `delay`, if `isWanted` still says so then.
    /// A send no longer wanted that failed ends `.superseded`: what failed doesn't matter, a newer send replaced it. One
    /// that went out says so, and is counted as sent.
    static func send(delay: Duration = delay,
                     sleep: Sleep = realSleep,
                     isWanted: () -> Bool = { true },
                     attempt: () async -> Result<Void, SpiralDirectSendFailure>) async -> Result<Void, SpiralDirectSendFailure> {
        let first = await attempt()
        if case .success = first { return first }
        guard isWanted() else { return .failure(.superseded) }
        guard case .failure(.transient) = first else { return first }

        do {
            try await sleep(delay)
        } catch {
            return first
        }
        guard isWanted() else { return .failure(.superseded) }

        let second = await attempt()
        if case .success = second { return second }
        return isWanted() ? second : .failure(.superseded)
    }
}

/// A call's decline, sent directly.
enum SpiralCallDecline {
    /// Declines the ring of `notificationID`. A transient failure is tried once more: a second decline changes nothing
    /// for the call. A refusal or a failure gives up, logged: the caller's ring still ends at its timeout.
    static func decline(notificationID: String,
                        in roomProxy: JoinedRoomProxyProtocol,
                        sleep: SpiralDirectSendRetry.Sleep = SpiralDirectSendRetry.realSleep) async {
        let result = await SpiralDirectSendRetry.send(sleep: sleep) {
            await roomProxy.declineCall(notificationID: notificationID)
        }
        switch result {
        case .success:
            MXLog.info("Declined the call of \(notificationID) in \(roomProxy.id)")
        case .failure(let failure):
            MXLog.error("The decline of \(notificationID) was not sent (\(failure.logDescription)); giving up")
        }
    }
}

// AGENT-PLATFORM (1.0.5): Element's refusal type, logged by kind and count only, never by the users or devices it names.
nonisolated extension TimelineItemSendFailure.VerifiedUser {
    var logDescription: String {
        switch self {
        case .hasUnsignedDevice(let devices): "unsigned devices of \(devices.count) verified user(s)"
        case .changedIdentity(let users): "a new identity of \(users.count) verified user(s)"
        }
    }
}
