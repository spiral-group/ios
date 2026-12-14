//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, Android AD63, W10 § 7.4): who may be blocked. Blocking reaches the person's agents too
// (`OwnerBlocksSync`), so blocking their own assistant by accident would cut it off from them. An agent whose owner
// isn't known, a read on its way or failed, could be theirs: it isn't offered, on any path. People always are.
//

import Foundation

nonisolated enum SpiralBlockRule {
    /// Whether Block may be offered, or carried out, for `userID`. An agent only when it is known to be someone else's;
    /// one already blocked keeps its way back. `ownership` is `nil` without the agent platform, where nobody has agents.
    static func offersBlock(userID: String, ownership: AgentOwnership?, isBlocked: Bool) -> Bool {
        guard SpiralAppPostSession.isAgent(userID), let ownership else { return true }
        return ownership == .someoneElses || isBlocked
    }
}

extension AgentsStore {
    /// `SpiralBlockRule` with whose the agent is as last read.
    func offersBlock(userID: String, isBlocked: Bool) -> Bool {
        SpiralBlockRule.offersBlock(userID: userID,
                                    ownership: SpiralAppPostSession.isAgent(userID) ? ownership(matrixUserID: userID) : nil,
                                    isBlocked: isBlocked)
    }
}
