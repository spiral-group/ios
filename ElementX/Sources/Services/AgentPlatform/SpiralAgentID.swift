//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: whether a Matrix ID is one of the platform's agents. Its own
// file so the NSE can ask too: a notice previews as a notice only from an agent.
//

import Foundation
import MatrixRustSDK

/// Agents live in their own application-service namespaces — `@assistant-<owner>:…`
/// (personal) and `@agent-<slug>-<n>:…` (company) — so the ID says, and the
/// display name does not have to (§ 5.64).
///
/// Any server's namespace on purpose: agents live only on our own homeserver
/// (ADR-0082's exclusive namespaces). Where a foreign `@assistant-…` must count
/// as a person — a call's peer, a room grant — `SpiralAgentRoomGrants.isLocalAgent`
/// adds the server.
nonisolated enum SpiralAgentID {
    enum Kind {
        case assistant
        case agent
        
        /// The application service namespace's localpart prefix (ADR-0082).
        var localpartPrefix: String {
            switch self {
            case .assistant: "assistant-"
            case .agent: "agent-"
            }
        }
    }
    
    static func isAgent(_ userID: String) -> Bool {
        kind(of: userID) != nil
    }
    
    /// Which of the two an agent's ID says it is; `nil` for anyone else.
    static func kind(of userID: String) -> Kind? {
        guard userID.hasPrefix("@"), let colon = userID.firstIndex(of: ":") else { return nil }
        let localpart = userID[userID.index(after: userID.startIndex)..<colon]
        if localpart.hasPrefix(Kind.assistant.localpartPrefix) {
            return .assistant
        }
        return localpart.hasPrefix(Kind.agent.localpartPrefix) ? .agent : nil
    }
    
    /// Whether `userID` is one of THIS server's agents: of `ownUserID`'s server, in any case of letters. An agent of
    /// another server is a stranger. Rust's rule, one for both apps (1.0.5, SDK spiral.10); here so the NSE can ask too
    /// (`SpiralAgentRoomGrants.isLocalAgent` is the same rule).
    static func isLocalAgent(_ userID: String, ownUserID: String) -> Bool {
        spiralIsLocalAgent(userId: userID, ownUserId: ownUserID)
    }
}
