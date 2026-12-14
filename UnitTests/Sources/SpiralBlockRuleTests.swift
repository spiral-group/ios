//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, Android AD63, W10 § 7.4): who may be blocked. Blocking reaches the person's own agents, so an
// agent whose owner isn't known may be theirs: it isn't offered, on any path. People always are.
//

import Foundation
@testable import Spiral
import Testing

@MainActor
struct SpiralBlockRuleTests {
    private static let person = "@bob:spiral.md"
    private static let ownAssistant = AgentProfileMock.assistant.matrixUserID
    private static let othersAgent = AgentProfileMock.othersAgentID
    private static let othersAssistant = "@assistant-bob:other.org"

    // MARK: - The rule

    @Test
    func aPersonIsAlwaysOffered() {
        for ownership in [AgentOwnership?.none, .own(AgentProfileMock.assistant), .someoneElses, .unknown(isReading: true), .unknown(isReading: false)] {
            #expect(SpiralBlockRule.offersBlock(userID: Self.person, ownership: ownership, isBlocked: false))
        }
    }

    @Test
    func anAgentIsOfferedWithoutTheAgentPlatform() {
        #expect(SpiralBlockRule.offersBlock(userID: Self.ownAssistant, ownership: nil, isBlocked: false))
        #expect(SpiralBlockRule.offersBlock(userID: Self.othersAgent, ownership: nil, isBlocked: false))
    }

    @Test
    func someoneElsesAgentOfAnyServerIsOffered() {
        #expect(SpiralBlockRule.offersBlock(userID: Self.othersAgent, ownership: .someoneElses, isBlocked: false))
        #expect(SpiralBlockRule.offersBlock(userID: Self.othersAssistant, ownership: .someoneElses, isBlocked: false))
    }

    @Test
    func theOwnAgentIsNotOffered() {
        #expect(!SpiralBlockRule.offersBlock(userID: Self.ownAssistant, ownership: .own(AgentProfileMock.assistant), isBlocked: false))
        #expect(!SpiralBlockRule.offersBlock(userID: AgentProfileMock.salesAgent.matrixUserID,
                                             ownership: .own(AgentProfileMock.salesAgent), isBlocked: false))
    }

    /// The bug the rule closes: a failed read offered Block for what may be the person's own assistant.
    @Test
    func anAgentWhoseOwnerIsntKnownIsNotOfferedWhetherReadingOrFailed() {
        for userID in [Self.ownAssistant, Self.othersAgent, Self.othersAssistant] {
            #expect(!SpiralBlockRule.offersBlock(userID: userID, ownership: .unknown(isReading: true), isBlocked: false))
            #expect(!SpiralBlockRule.offersBlock(userID: userID, ownership: .unknown(isReading: false), isBlocked: false))
        }
    }

    /// Unblock stays, whatever is known.
    @Test
    func aBlockedAgentKeepsItsWayBack() {
        for ownership in [AgentOwnership.own(AgentProfileMock.assistant), .unknown(isReading: true), .unknown(isReading: false)] {
            #expect(SpiralBlockRule.offersBlock(userID: Self.ownAssistant, ownership: ownership, isBlocked: true))
        }
    }

    // MARK: - The page follows the rule

    @Test
    func theAgentsPageFollowsTheRule() throws {
        let answers: [(AgentOwnership, Bool)] = [(.own(AgentProfileMock.assistant), false), (.someoneElses, true),
                                                 (.unknown(isReading: true), false), (.unknown(isReading: false), false)]
        for (ownership, offered) in answers {
            let profile = try #require(SpiralAgentProfile(userID: Self.ownAssistant, ownership: ownership))
            #expect(profile.offersBlock(isBlocked: false) == offered, "\(ownership)")
            #expect(profile.offersBlock(isBlocked: true))
        }
    }

    // MARK: - The fixture the screens' tests use

    @Test
    func theReadStoreSaysWhoseEachAgentIs() async {
        let answered = await AgentProfileMock.readStore(.answers)
        #expect(answered.ownership(matrixUserID: Self.ownAssistant) == .own(AgentProfileMock.assistant))
        #expect(answered.ownership(matrixUserID: Self.othersAgent) == .someoneElses)

        let failed = await AgentProfileMock.readStore(.fails)
        #expect(failed.ownership(matrixUserID: Self.othersAgent) == .unknown(isReading: false))
    }
}

extension AgentProfileMock {
    /// A store whose read of the person's spaces has ended, so whose an agent is is settled before a screen is made:
    /// `.answers` holds the person's two agents (`assistant`, `salesAgent`), `.fails` can't tell anyone's.
    /// `.hangs` would never return, so it isn't offered here.
    @MainActor
    static func readStore(_ read: SpacesRead) async -> AgentsStore {
        let service = AgentPlatformServiceMock()
        switch read {
        case .answers, .hangs:
            service.listMyAgentSpacesReturnValue = spaces
        case .fails:
            service.listMyAgentSpacesReturnValue = .failure(.serverError(status: 503))
        }
        service.fetchAgentSpaceOrgIDReturnValue = .success(.init(orgID: "org-1", name: "Personal", kind: .solo, avatarMXC: nil,
                                                                 industry: nil, website: nil, agents: [assistant, salesAgent]))
        service.fetchRoomToolsRoomIDReturnValue = .success(.init(roomID: "!dm_room:spiral.md", agents: []))
        service.listAgentBlocksOfContactReturnValue = .success([])
        let store = AgentsStore.standalone(service: service)
        await store.reread(.spaces)
        return store
    }
}
