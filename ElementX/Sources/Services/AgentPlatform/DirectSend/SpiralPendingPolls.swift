//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a vote and a poll's end, sent directly (`SpiralDirectSend`), have no local echo: the poll counts
// them only when their echo comes down the sync, which a slow network can hold back for tens of seconds. Until then the
// screen shows the person's choice itself (the SDK's `spiral_send_poll_response` asks for it), and the next tap builds on
// that choice, not on the poll's count: a second option picked in a multi-choice poll before the first one's echo would
// otherwise send the second alone.
//

import Foundation

/// What the person did in a poll that the poll doesn't count yet.
struct SpiralPendingPoll: Equatable {
    /// The answers of their latest vote, while the poll shows others.
    var answerIDs: [String]?
    /// That vote went out; it stays until the poll shows it.
    var isSent = false
    /// Their end is on its way: the poll can't be ended again.
    var isEnding = false
}

/// The person's votes and ends not counted by their polls yet, by the poll's start event ID. A vote is kept until it was
/// sent and the poll shows those very answers, until the poll ends, or until its send fails; an end until the poll has
/// ended or the end failed. The room's screens share them (`SpiralPollVotes`), and nothing outlives the last of them.
struct SpiralPendingPolls: Equatable {
    private struct Vote: Equatable {
        let answerIDs: [String]
        let token: UUID
        var isSent = false
    }

    private var votes: [String: Vote] = [:]
    private var ending: Set<String> = []

    var isEmpty: Bool {
        votes.isEmpty && ending.isEmpty
    }

    subscript(pollStartID: String) -> SpiralPendingPoll? {
        let vote = votes[pollStartID]
        let isEnding = ending.contains(pollStartID)
        guard vote != nil || isEnding else { return nil }
        return SpiralPendingPoll(answerIDs: vote?.answerIDs, isSent: vote?.isSent ?? false, isEnding: isEnding)
    }

    /// Notes a vote; `token` names it to `markSent` and `dropVote`.
    mutating func vote(_ answerIDs: [String], in pollStartID: String) -> UUID {
        let token = UUID()
        votes[pollStartID] = Vote(answerIDs: answerIDs, token: token)
        return token
    }

    /// The vote named `token` went out: once the poll shows its answers it is let go, at once when it already does
    /// (`polls`, the polls as counted now). Before it went out, a poll showing the same answers is an older vote's echo,
    /// with this one still to land after the vote between them.
    mutating func markSent(_ token: UUID, in pollStartID: String, polls: [String: Poll]) {
        guard votes[pollStartID]?.token == token else { return }
        votes[pollStartID]?.isSent = true
        settle(with: polls)
    }

    /// The vote named `token` was not sent: the poll shows its own count again, unless a newer vote replaced it.
    mutating func dropVote(_ token: UUID, in pollStartID: String) {
        if votes[pollStartID]?.token == token {
            votes[pollStartID] = nil
        }
    }

    /// Notes an end on its way; false when one already is.
    mutating func startEnding(_ pollStartID: String) -> Bool {
        ending.insert(pollStartID).inserted
    }

    mutating func dropEnding(_ pollStartID: String) {
        ending.remove(pollStartID)
    }

    /// Lets go of what the polls count now: a vote sent whose answers its poll shows, any vote of a poll that ended,
    /// an end its poll shows.
    mutating func settle(with polls: [String: Poll]) {
        for (pollStartID, vote) in votes {
            guard let poll = polls[pollStartID] else { continue }
            if poll.hasEnded || (vote.isSent && Set(poll.selectedAnswerIDs) == Set(vote.answerIDs)) {
                votes[pollStartID] = nil
            }
        }
        for pollStartID in ending where polls[pollStartID]?.hasEnded == true {
            ending.remove(pollStartID)
        }
    }

    /// The polls among `items`, by start event ID, for `settle` and `markSent`.
    static func polls(in items: [RoomTimelineItemProtocol]) -> [String: Poll] {
        items.reduce(into: [:]) { polls, item in
            if let item = item as? PollRoomTimelineItem, let eventID = item.id.eventID {
                polls[eventID] = item.poll
            }
        }
    }
}

extension Poll {
    var selectedAnswerIDs: [String] {
        options.filter(\.isSelected).map(\.id)
    }

    /// The poll as the person sees it: `pending`'s answers over the counted ones, their own selections moved in the
    /// counts. `allVotes` counts selections, not voters (`RoomTimelineItemFactory`), so it changes by as many answers
    /// as the person's vote gained or lost.
    func applying(_ pending: SpiralPendingPoll?) -> Poll {
        guard let answerIDs = pending?.answerIDs, !hasEnded else { return self }
        let selectionChange = answerIDs.count - selectedAnswerIDs.count
        let options = options.map { option in
            let isSelected = answerIDs.contains(option.id)
            let change = (isSelected ? 1 : 0) - (option.isSelected ? 1 : 0)
            return Option(id: option.id,
                          text: option.text,
                          votes: max(0, option.votes + change),
                          allVotes: max(0, option.allVotes + selectionChange),
                          isSelected: isSelected,
                          isWinning: option.isWinning)
        }
        return Poll(question: question,
                    kind: kind,
                    maxSelections: maxSelections,
                    options: options,
                    votes: votes,
                    endDate: endDate,
                    createdByAccountOwner: createdByAccountOwner)
    }
}
