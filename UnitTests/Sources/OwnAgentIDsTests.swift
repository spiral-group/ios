//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// Whose the agents of a call are, before the call has read the platform's list (1.0.5, SDK spiral.14).
@MainActor
struct OwnAgentIDsTests {
    private static let assistant = "@assistant-alice:matrix.org"
    private static let second = "@assistant-alice-2:matrix.org"
    private static let companys = "@agent-acme-1:matrix.org"

    /// A list from an earlier call is never passed as one read: an agent made since would be somebody else's.
    @Test
    func aCallBeginsWithAListThatIsOnlyKept() {
        let settings = UserSettings.mock().account
        #expect(OwnAgentIDs.atStart(settings: settings, spaces: nil) == .notRead)

        OwnAgentIDs.keep(.read(agents: []), in: settings)
        #expect(OwnAgentIDs.atStart(settings: settings, spaces: nil) == .kept(agents: []))
        OwnAgentIDs.keep(.read(agents: [Self.second, Self.assistant]), in: settings)
        #expect(OwnAgentIDs.atStart(settings: settings, spaces: nil) == .kept(agents: [Self.second, Self.assistant].sorted()))

        OwnAgentIDs.keep(.kept(agents: [Self.second]), in: settings)
        OwnAgentIDs.keep(.notRead, in: settings)
        #expect(settings.ownAgentIDs == [Self.second, Self.assistant], "only what the platform said is kept")
    }

    /// The call's own read is the platform's word, and nothing before it is.
    @Test
    func onlyTheCallsOwnReadIsRead() {
        var center = NativeAgentCenterSnapshot()
        #expect(OwnAgentIDs.read(by: center) == nil)
        center.center.isOwnAgentsRead = true
        #expect(OwnAgentIDs.read(by: center) == .read(agents: []))
        center.center.ownAgentMxids = [Self.assistant]
        #expect(OwnAgentIDs.read(by: center) == .read(agents: [Self.assistant]))
    }

    /// The Agents tab may know of one made since the last call; a company's are nobody's own.
    @Test
    func theAgentsTabAddsWhatItHasReadSince() {
        let settings = UserSettings.mock().account
        let spaces = Self.spaces(failed: [])
        #expect(OwnAgentIDs.atStart(settings: settings, spaces: spaces) == .kept(agents: [Self.assistant]))

        OwnAgentIDs.keep(.read(agents: [Self.second]), in: settings)
        #expect(OwnAgentIDs.atStart(settings: settings, spaces: spaces) == .kept(agents: [Self.assistant, Self.second].sorted()))
        #expect(settings.ownAgentIDs == [Self.second])
    }

    @Test
    func theyGoWithTheAccount() {
        let settings = UserSettings.mock().account
        OwnAgentIDs.keep(.read(agents: [Self.assistant]), in: settings)
        settings.reset()
        #expect(OwnAgentIDs.atStart(settings: settings, spaces: nil) == .notRead)

        // A call still up when the account was signed out reads its list a moment later.
        OwnAgentIDs.keep(.read(agents: [Self.assistant]), in: settings)
        #expect(OwnAgentIDs.atStart(settings: settings, spaces: nil) == .notRead)
    }

    private static func spaces(failed: Set<String>) -> AgentsSpaces {
        func detail(_ orgID: String, _ kind: AgentSpaceSummary.Kind, _ userID: String) -> AgentSpaceDetail {
            AgentSpaceDetail(orgID: orgID, name: "", kind: kind, avatarMXC: nil, industry: nil, website: nil,
                             agents: [AgentSpaceAgentCard(agentID: userID, matrixUserID: userID, displayName: "", avatarMXC: nil, kind: "personal_assistant",
                                                          visibility: "private", lifecycleState: "active", roomCount: 0, activeToolCount: 0)])
        }
        return AgentsSpaces(directory: AgentSpacesDirectory(spaces: [AgentSpaceSummary(orgID: "org-personal", name: "", kind: .solo, avatarMXC: nil, agentCount: 1),
                                                                     AgentSpaceSummary(orgID: "org-acme", name: "", kind: .company, avatarMXC: nil, agentCount: 1)],
                                                            provisioningStatus: .ready),
                            details: ["org-personal": detail("org-personal", .solo, assistant), "org-acme": detail("org-acme", .company, companys)],
                            failedSpaceIDs: failed)
    }
}
