//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): what a person does in a poll belongs to the poll, not to the screen they do it on. The
// timeline, a thread, the pinned messages and the polls list all show the same polls, and a poll counts the vote that
// lands last. So the order of a room's votes, and what its polls don't count yet, are kept here once for all of them.
//

import Combine
import Foundation

/// A person's votes and ends in one room's polls: what is on its way, and the votes sent one at a time, the latest only.
final class SpiralPollVotes {
    typealias Attempt = () async -> Result<Void, SpiralDirectSendFailure>
    
    private struct Room: Hashable {
        /// Whose votes: two accounts of the app can vote in the same poll.
        let voterID: String
        let roomID: String
    }
    
    private struct Weak {
        weak var votes: SpiralPollVotes?
    }
    
    private static var byRoom: [Room: Weak] = [:]
    
    /// The one the room's screens share. It goes with the last of them and the last vote still on its way.
    static func of(_ roomProxy: JoinedRoomProxyProtocol) -> SpiralPollVotes {
        let room = Room(voterID: roomProxy.ownUserID, roomID: roomProxy.id)
        if let votes = byRoom[room]?.votes { return votes }
        
        let votes = SpiralPollVotes()
        byRoom = byRoom.filter { $0.value.votes != nil }
        byRoom[room] = Weak(votes: votes)
        return votes
    }
    
    private let pendingSubject = CurrentValueSubject<SpiralPendingPolls, Never>(.init())
    /// The votes and ends the polls don't count yet, now and as they change.
    var pendingPublisher: AnyPublisher<SpiralPendingPolls, Never> {
        pendingSubject.eraseToAnyPublisher()
    }
    
    /// The votes and ends the polls don't count yet, from whichever screen.
    var pending: SpiralPendingPolls {
        get { pendingSubject.value }
        set {
            guard newValue != pendingSubject.value else { return }
            pendingSubject.send(newValue)
        }
    }
    
    /// The latest vote in each poll. An older vote not sent yet, or waiting to be tried again, is dropped once the
    /// person votes again: landing later, it would replace the newer one.
    private var latest: [String: UUID] = [:]
    /// The vote being sent in each poll. One at a time: the SDK retries a send on its own, so an older one still trying
    /// could land after a newer one.
    private var beingSent: [String: Task<Result<Void, SpiralDirectSendFailure>, Never>] = [:]
    
    /// Sends a vote with `attempt` once the one before it has returned, and only while it is the latest. A transient
    /// failure is tried once more after `retrySleep`.
    func send(in pollStartID: String, retrySleep: SpiralDirectSendRetry.Sleep, attempt: @escaping Attempt) async -> Result<Void, SpiralDirectSendFailure> {
        let vote = UUID()
        latest[pollStartID] = vote
        defer {
            if latest[pollStartID] == vote { latest[pollStartID] = nil }
        }
        
        return await SpiralDirectSendRetry.send(sleep: retrySleep, isWanted: { latest[pollStartID] == vote }) {
            await sendAlone(vote, in: pollStartID, attempt: attempt)
        }
    }
    
    // MARK: - Private
    
    /// Sends `vote` once no other vote of the poll is being sent, unless it was replaced by then.
    private func sendAlone(_ vote: UUID, in pollStartID: String, attempt: @escaping Attempt) async -> Result<Void, SpiralDirectSendFailure> {
        while let earlier = beingSent[pollStartID] {
            _ = await earlier.value
            // Whoever resumes first lets it go: a finished send must not be waited on again.
            if beingSent[pollStartID] == earlier { beingSent[pollStartID] = nil }
        }
        guard latest[pollStartID] == vote else { return .failure(.superseded) }
        
        let send = Task { await attempt() }
        beingSent[pollStartID] = send
        let result = await send.value
        if beingSent[pollStartID] == send { beingSent[pollStartID] = nil }
        return result
    }
}
