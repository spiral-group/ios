//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, SDK spiral.14): what a call is told of which agents are the person's own, and when: the one place
// that says whether a list is one kept or one read. A call begins in the first seconds of a launch too, answered on a locked
// phone, with nothing read yet.
//

import Foundation
import MatrixRustSDK

enum OwnAgentIDs {
    /// As a call begins: the list the last call read, with what the Agents tab has read since. Never `.read`, however fresh:
    /// an agent missing from it may be one made since, and Rust then waits for the call's own read.
    static func atStart(settings: AccountSettings, spaces: AgentsSpaces?) -> SpiralOwnAgents {
        let kept = settings.ownAgentIDs
        guard kept != nil || spaces != nil else { return .notRead }
        let personal = spaces.map { spaces in
            spaces.directory.spaces.filter { $0.kind != .company }.flatMap { spaces.details[$0.orgID]?.agents ?? [] }.map(\.matrixUserID)
        }
        return .kept(agents: Set(kept ?? []).union(personal ?? []).sorted())
    }

    /// The platform's list, once this call's Agent Center has read it; an empty one says that there are none. Nil until then.
    static func read(by center: NativeAgentCenterSnapshot) -> SpiralOwnAgents? {
        center.isOwnAgentsRead ? .read(agents: center.ownAgentMxids) : nil
    }

    /// Keeps a list that was read for the next call; not for an account signed out meanwhile.
    static func keep(_ ownAgents: SpiralOwnAgents, in settings: AccountSettings) {
        guard case .read(let agents) = ownAgents, !settings.isReset, settings.ownAgentIDs != agents else { return }
        settings.ownAgentIDs = agents
    }
}
