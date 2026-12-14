//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane AZ, operator 2026-12-05): a room's «People» — its count and its list — leave out the
// room's service members, the agents its member hint (`io.element.functional_members`, MSC4171) names, the way the
// SDK leaves them out of its name and heroes. The agents stay in the room's Agents row. Design:
// docs DESIGNS/assistants-functional-members.md § 5.
//

import Foundation

nonisolated enum SpiralRoomPeople {
    /// Whether a member is one of the room's people: anyone the member hint doesn't name. An agent isn't hinted until
    /// it has joined (it writes the hint itself), so an invited one of this server's agents isn't a person either.
    static func isPerson(_ member: RoomMemberProxyProtocol, ownUserID: String) -> Bool {
        guard !member.isServiceMember else { return false }
        return member.membership != .invite || !SpiralAgentID.isLocalAgent(member.userID, ownUserID: ownUserID)
    }

    /// This server's agents the room has invited and that haven't joined: the platform's room read lists joined agents
    /// only, so the Agents screen and its row take these from the members. One the read lists already joined before
    /// the members heard of it (`listed`), so it isn't counted twice.
    static func pendingAgents(in members: [RoomMemberProxyProtocol], listed: Set<String> = [], ownUserID: String) -> [RoomMemberProxyProtocol] {
        members.filter { $0.membership == .invite && !listed.contains($0.userID) && SpiralAgentID.isLocalAgent($0.userID, ownUserID: ownUserID) }
    }
    
    /// The room's joined people. Once the members are all read (as many joined as the room info counts), the joined
    /// members its hint doesn't name, the hint read from the room info, so it is current whichever arrives first. Before
    /// that, the SDK's joined count less its active service members. That count also takes in a hinted member who is
    /// only invited (an agent a moderator removed, then someone added again) or whose leave isn't stored yet, so it is
    /// only the fallback.
    static func joinedCount(of roomInfo: RoomInfoProxyProtocol, members: [RoomMemberProxyProtocol]) -> Int {
        let joined = members.filter { $0.membership == .join }
        guard !joined.isEmpty, joined.count == roomInfo.joinedMembersCount else {
            return max(roomInfo.joinedMembersCount - roomInfo.activeServiceMembersCount, 0)
        }
        return joined.count { !roomInfo.serviceMembers.contains($0.userID) }
    }
    
    /// How many «others» a room's summary line names after its heroes: the SDK leaves the service members out of the
    /// heroes, so the others leave them out too (operator's Q5, 2026-12-05).
    static func othersCount(activeMembersCount: Int, activeServiceMembersCount: Int, heroesCount: Int) -> Int {
        max(activeMembersCount - activeServiceMembersCount - heroesCount, 0)
    }
}
