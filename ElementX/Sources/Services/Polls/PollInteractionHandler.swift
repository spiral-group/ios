//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

class PollInteractionHandler: PollInteractionHandlerProtocol {
    let analyticsService: AnalyticsServiceProtocol
    let timelineController: TimelineControllerProtocol
    // AGENT-PLATFORM (1.0.5): the wait before a direct send's try again; tests pass one that doesn't wait.
    private let retrySleep: SpiralDirectSendRetry.Sleep
    // AGENT-PLATFORM (1.0.5): the order of the room's votes, which every screen's handler shares.
    private let votes: SpiralPollVotes
    
    init(analyticsService: AnalyticsServiceProtocol,
         timelineController: TimelineControllerProtocol,
         votes: SpiralPollVotes,
         retrySleep: @escaping SpiralDirectSendRetry.Sleep = SpiralDirectSendRetry.realSleep) {
        self.analyticsService = analyticsService
        self.timelineController = timelineController
        self.votes = votes
        self.retrySleep = retrySleep
    }
    
    // AGENT-PLATFORM (1.0.5): sent directly once the vote before it has returned, and only while it is the latest; a
    // transient failure is tried once more. Counted when it is sent.
    func sendPollResponse(pollStartID: String, answerIDs: [String]) async -> Result<Void, SpiralDirectSendFailure> {
        let sendPollResponseResult = await votes.send(in: pollStartID, retrySleep: retrySleep) { [timelineController] in
            await timelineController.sendPollResponse(pollStartID: pollStartID, answers: answerIDs)
        }
        if case .success = sendPollResponseResult {
            analyticsService.trackPollVote()
        }
        
        return sendPollResponseResult
    }
    
    // AGENT-PLATFORM (1.0.5): sent directly, a transient failure tried once more; a second end is ignored by the poll.
    func endPoll(pollStartID: String) async -> Result<Void, SpiralDirectSendFailure> {
        let endPollResult = await SpiralDirectSendRetry.send(sleep: retrySleep) {
            await timelineController.endPoll(pollStartID: pollStartID,
                                             text: "The poll with event id: \(pollStartID) has ended")
        }
        if case .success = endPollResult {
            analyticsService.trackPollEnd()
        }
        return endPollResult
    }
}
