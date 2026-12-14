//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, SDK spiral.27): «Change» on a published post whose manifest names an origin. A manifest is
// written by whoever made the post, so its origin alone could aim the Editing marker, a message in the person's name,
// at any room they are in. Whether the origin is the post's generation thread is Rust's (`spiralPostOriginCheck`,
// decided once for both apps); the app gathers what it holds, asks, and acts on the answer.
// AGENT-PLATFORM (1.0.4, SDK spiral.28): the origin room is checked against the person's agent DMs as the backend
// lists them (each agent's read model, `owner_dm_room_id`), not the room's roster: a room merely direct with an agent
// is not its DM.
//

import Foundation
import MatrixRustSDK

/// Where «Change» on a published post with an origin goes.
enum SpiralAppPostOriginRoute {
    /// The origin thread `rootEventID` in `dm`, the person's DM with their agent. The Editing marker went in first
    /// when Rust answered `.thread`; with the root not at hand the thread opens with none.
    case thread(dm: JoinedRoomProxyProtocol, rootEventID: String)
    /// Not the post's generation thread, a root that doesn't exist, or a room the person isn't in: the path of a post
    /// without an origin.
    /// Nothing was sent anywhere.
    case noOrigin
}

/// What «Change» on a published post does.
enum SpiralAppPostChange {
    /// Open the origin thread `rootEventID` in `dm` (its Editing marker, when Rust allowed one, already sent).
    case thread(dm: JoinedRoomProxyProtocol, rootEventID: String)
    /// Start a new thread with `agent`, the person's one agent, seeded from the post's code.
    case newThread(agent: AgentPickerItem)
    /// No origin to open and not exactly one agent to start a thread with: say so.
    case noAgent
    /// What «Change» needs couldn't be read (the agents, their read models): an error, nothing sent.
    case failed
}

enum SpiralAppPostOrigin {
    /// «Change» on a published post whose manifest names `origin` (nil when it names none). The person's agents are
    /// read once by `readAgents`, and for an origin their DMs by `readAgentDMs` (nil: the read failed, which is no
    /// answer, never "no agents" or "no DMs"); `marker` is the Editing marker for an origin.
    static func change(origin: SpiralAppOrigin?,
                       readAgents: () async -> [AgentPickerItem]?,
                       readAgentDMs: ([AgentPickerItem]) async -> [SpiralPostAgentDm]?,
                       marker: (SpiralAppOrigin) -> String?,
                       clientProxy: ClientProxyProtocol) async -> SpiralAppPostChange {
        guard let agents = await readAgents() else { return .failed }
        if let origin {
            guard let agentDMs = await readAgentDMs(agents) else { return .failed }
            switch await route(origin, agentDMs: agentDMs, marker: marker(origin), clientProxy: clientProxy) {
            case .thread(let dm, let rootEventID):
                return .thread(dm: dm, rootEventID: rootEventID)
            case .noOrigin:
                MXLog.info("[SpiralApp] a post's origin is not its generation thread: changed as a post without one")
            }
        }
        guard agents.count == 1, let agent = agents.first else { return .noAgent }
        return .newThread(agent: agent)
    }

    /// The person's agent DMs, as Rust is asked them: each agent's `owner_dm_room_id`, from the read model `held` for
    /// it, else from `read`; an agent with no owner DM room is left out. Nil when a read fails: no answer.
    static func agentDMs(of agents: [AgentPickerItem],
                         held: (String) -> AgentReadModel?,
                         read: (String) async -> Result<AgentReadModel, AgentPlatformError>) async -> [SpiralPostAgentDm]? {
        var agentDMs: [SpiralPostAgentDm] = []
        for agent in agents {
            let readModel: AgentReadModel
            if let known = held(agent.agentID) {
                readModel = known
            } else {
                switch await read(agent.agentID) {
                case .success(let fresh):
                    readModel = fresh
                case .failure(let error):
                    MXLog.error("[SpiralApp] an agent's read model couldn't be read to change a post: \(error)")
                    return nil
                }
            }
            if let roomID = readModel.ownerDMRoomID {
                agentDMs.append(SpiralPostAgentDm(agentUserId: readModel.matrixUserID, ownerDmRoomId: roomID))
            }
        }
        return agentDMs
    }

    /// Asks Rust about `origin` and acts on its answer: on `.thread` the Editing `marker` goes into the origin thread
    /// before it opens; on `.rootNotAtHand` the thread opens with no marker; on `.notThread`, nothing. `agentDMs` are
    /// the person's agent DMs as the backend lists them (a failed read is the caller's to fail, never an empty list).
    static func route(_ origin: SpiralAppOrigin,
                      agentDMs: [SpiralPostAgentDm],
                      marker: String?,
                      clientProxy: ClientProxyProtocol) async -> SpiralAppPostOriginRoute {
        // A room the person isn't in holds no root of theirs and opens nothing: the path of a post without an origin.
        guard case .joined(let room) = await clientProxy.roomForIdentifier(origin.roomID) else { return .noOrigin }
        var rootEvent: String?
        switch await room.spiralRawEvent(eventID: origin.threadRootEventID) {
        case .success(let event):
            rootEvent = event
        case .failure(.notFound):
            // A definite answer: no such root, so no thread of the person's to open. Only a read that got no
            // answer (offline, a timeout, a server error) leaves the root not at hand.
            MXLog.info("[SpiralApp] the root of a post's origin doesn't exist")
            return .noOrigin
        case .failure(.unavailable):
            MXLog.warning("[SpiralApp] the root of a post's origin couldn't be read")
        }

        let check = spiralPostOriginCheck(origin: SpiralPostOrigin(roomId: origin.roomID, threadRoot: origin.threadRootEventID),
                                          agentDms: agentDMs,
                                          rootEvent: rootEvent,
                                          ownUserId: clientProxy.userID)
        switch check {
        case .thread:
            if let marker {
                _ = await room.sendSpiralRawEventReturningEventID(type: "m.room.message", content: marker, transactionID: nil)
            }
            return .thread(dm: room, rootEventID: origin.threadRootEventID)
        case .rootNotAtHand:
            return .thread(dm: room, rootEventID: origin.threadRootEventID)
        case .notThread:
            return .noOrigin
        }
    }
}
