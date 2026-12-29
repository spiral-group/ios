//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

protocol PollInteractionHandlerProtocol {
    // AGENT-PLATFORM (1.0.5): sent directly (`SpiralDirectSend`); typed, so a verified user's refusal can be resolved.
    func sendPollResponse(pollStartID: String, answerIDs: [String]) async -> Result<Void, SpiralDirectSendFailure>
    func endPoll(pollStartID: String) async -> Result<Void, SpiralDirectSendFailure>
}

// sourcery: AutoMockable
extension PollInteractionHandlerProtocol { }
