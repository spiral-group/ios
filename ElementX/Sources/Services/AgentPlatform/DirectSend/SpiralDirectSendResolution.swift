//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, DECISIONS 2026-12-18): a poll's vote or end, sent directly (`SpiralDirectSend`), that a
// verified user's devices or identity refused: the person resolves it through Element's resolve sheet, as for a
// queued message, and it is sent again.
//

import Foundation

/// What a poll's vote or end came to, for the person.
enum SpiralDirectSendOutcome: Equatable {
    case sent
    /// «Not now» on the resolve sheet: not sent, and nothing to tell.
    case notNow
    /// A newer vote replaced this one: it is the one that counts, and nothing to tell.
    case superseded
    /// Not sent: tell the person `message`.
    case failed(message: String)
}

/// A direct send that a verified user's devices or identity may refuse: the person is asked through Element's resolve
/// sheet, as for a raw send (`RawSendResolution`), and it is sent again on their word.
enum SpiralDirectSendResolution {
    static func send(roomProxy: JoinedRoomProxyProtocol,
                     present: (TimelineItemSendFailure.VerifiedUser, VerifiedUserSendFailureResolver) -> Void,
                     attempt: () async -> Result<Void, SpiralDirectSendFailure>) async -> SpiralDirectSendOutcome {
        let outcome = await RawSendResolution.send(roomProxy: roomProxy, present: present) {
            await attempt().mapError(\.roomProxyError)
        }
        switch outcome {
        case .sent:
            return .sent
        case .notNow:
            return .notNow
        case .failed(.sdkError(let error as SpiralDirectSendFailure)) where error == .superseded:
            return .superseded
        case .failed(.spiralCrossVerificationRequired):
            return .failed(message: L10n.errorSendingFailureSendingFromUnverifiedDevice)
        case .failed:
            // A verified user's refusal ends here only when the sheet couldn't be asked, or was asked too often.
            return .failed(message: L10n.errorUnknown)
        }
    }
}

private extension SpiralDirectSendFailure {
    /// As `RawSendResolution` reads a raw send's failure.
    var roomProxyError: RoomProxyError {
        switch self {
        case .verifiedUser(let failure): .verifiedUser(failure)
        case .crossVerificationRequired: .spiralCrossVerificationRequired
        case .transient, .failed, .superseded: .sdkError(self)
        }
    }
}
