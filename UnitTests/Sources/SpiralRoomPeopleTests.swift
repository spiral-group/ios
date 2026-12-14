//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import MatrixRustSDK
@testable import Spiral
import Testing

/// AGENT-PLATFORM (1.0.4, lane AZ, operator 2026-12-05): a room's «People» leave out its service members, the agents its
/// member hint (`io.element.functional_members`) names, as its name does. An invited agent isn't hinted until it joins,
/// so the invited leave out this server's agents by identity.
@MainActor
struct SpiralRoomPeopleTests {
    private let ownUserID = "@me:spiral.md"

    @Test("A joined member the hint names is not a person", arguments: ["@assistant-me:spiral.md", "@agent-acme-1:spiral.md", "@bridge:spiral.md"])
    func hintedMemberIsNotAPerson(userID: String) {
        #expect(!SpiralRoomPeople.isPerson(member(userID, .join, isServiceMember: true), ownUserID: ownUserID))
    }

    @Test("A joined member the hint doesn't name is a person, whatever the ID",
          arguments: ["@alice:spiral.md", "@agent-x:matrix.org", "@agentsmith:spiral.md", "@assistant-me:spiral.md"])
    func unhintedJoinedMemberIsAPerson(userID: String) {
        // The last one: an old room where the agent couldn't write the hint counts it (operator's Q2 A, 2026-12-05).
        #expect(SpiralRoomPeople.isPerson(member(userID, .join), ownUserID: ownUserID))
    }

    @Test("This server's invited agents are not people, before the hint can name them",
          arguments: ["@assistant-alice:spiral.md", "@agent-acme-1:spiral.md"])
    func invitedLocalAgentIsNotAPerson(userID: String) {
        #expect(!SpiralRoomPeople.isPerson(member(userID, .invite), ownUserID: ownUserID))
    }

    @Test("Invited people and other servers' invited agents are people", arguments: ["@alice:spiral.md", "@agent-x:matrix.org"])
    func invitedPersonIsAPerson(userID: String) {
        #expect(SpiralRoomPeople.isPerson(member(userID, .invite), ownUserID: ownUserID))
    }

    @Test("Before the members are read, the joined count is the SDK's joined count less its active service members")
    func joinedCountBeforeTheMembers() {
        let roomInfo = info(joined: 5, activeServiceMembers: 2, serviceMembers: ["@assistant-me:spiral.md", "@agent-acme-1:spiral.md"])

        #expect(SpiralRoomPeople.joinedCount(of: roomInfo, members: []) == 3)
    }

    @Test("A room without a hint counts everyone who's joined")
    func joinedCountWithoutHint() {
        #expect(SpiralRoomPeople.joinedCount(of: info(joined: 4), members: []) == 4)
    }

    @Test("The joined count never goes below zero")
    func joinedCountNeverNegative() {
        #expect(SpiralRoomPeople.joinedCount(of: info(joined: 1, activeServiceMembers: 2), members: []) == 0)
    }

    @Test("Once the members are read, a hinted agent only invited again takes nobody off the count")
    func joinedCountWithAHintedInvitee() {
        // A moderator removed the assistant (its hint stays) and its owner added it again: the SDK counts it active.
        let roomInfo = info(joined: 3, activeServiceMembers: 1, serviceMembers: ["@assistant-alice:spiral.md"])
        let members = [member("@me:spiral.md", .join), member("@alice:spiral.md", .join), member("@bob:spiral.md", .join),
                       member("@assistant-alice:spiral.md", .invite, isServiceMember: true)]

        #expect(SpiralRoomPeople.joinedCount(of: roomInfo, members: members) == 3)
    }

    @Test("Once the members are read, the joined members the room info's hint names are left out")
    func joinedCountWithTheMembers() {
        // The members were read before the hint arrived: the room info's hint is the current one.
        let roomInfo = info(joined: 4, activeServiceMembers: 1, serviceMembers: ["@assistant-me:spiral.md"])
        let members = [member("@me:spiral.md", .join), member("@alice:spiral.md", .join), member("@bob:spiral.md", .join),
                       member("@assistant-me:spiral.md", .join)]

        #expect(SpiralRoomPeople.joinedCount(of: roomInfo, members: members) == 3)
    }

    @Test("Members read only in part fall back to the SDK's counts")
    func joinedCountWithPartialMembers() {
        let roomInfo = info(joined: 3, activeServiceMembers: 1, serviceMembers: ["@assistant-me:spiral.md"])

        #expect(SpiralRoomPeople.joinedCount(of: roomInfo, members: [member("@me:spiral.md", .join)]) == 2)
    }

    @Test("Pending agents are this server's invited agents, less those the platform already lists")
    func pendingAgents() {
        let members = [member("@assistant-me:spiral.md", .invite),
                       member("@agent-acme-1:spiral.md", .invite),
                       member("@agent-x:matrix.org", .invite),
                       member("@alice:spiral.md", .invite),
                       member("@agent-gone-2:spiral.md", .join)]

        let pending = SpiralRoomPeople.pendingAgents(in: members, listed: ["@agent-acme-1:spiral.md"], ownUserID: ownUserID)

        #expect(pending.map(\.userID) == ["@assistant-me:spiral.md"])
    }

    // MARK: - Helpers

    private func info(joined: Int, activeServiceMembers: Int = 0, serviceMembers: Set<String> = []) -> RoomInfoProxyMock {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.joinedMembersCount = joined
        roomInfo.activeServiceMembersCount = activeServiceMembers
        roomInfo.serviceMembers = serviceMembers
        return roomInfo
    }

    private func member(_ userID: String, _ membership: MembershipState, isServiceMember: Bool = false) -> RoomMemberProxyMock {
        RoomMemberProxyMock(with: .init(userID: userID, membership: membership, isServiceMember: isServiceMember))
    }
}
