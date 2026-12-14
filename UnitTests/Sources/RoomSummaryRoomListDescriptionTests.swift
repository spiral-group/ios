//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane AZ, operator 2026-12-05, Q5): the «Alice and N others» line of the forward, search and
// share lists counts people only. The SDK leaves the room's service members (the agents its member hint names) out of
// the heroes already; the «others» leave them out too.
//

import Foundation
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct RoomSummaryRoomListDescriptionTests {
    private static let alice = UserProfile(userID: "@alice:spiral.md", displayName: "Alice")
    private static let bob = UserProfile(userID: "@bob:spiral.md", displayName: "Bob")

    @Test("The others leave out the room's active service members")
    func othersLeaveOutServiceMembers() {
        // Me, Alice, Bob, Carol and two hinted agents: the heroes are Alice and Bob.
        let summary = Self.summary(heroes: [Self.alice, Self.bob], activeMembersCount: 6, activeServiceMembersCount: 2)

        #expect(summary.roomListDescription == ["Alice", "Bob", L10n.commonManyMembers(2)].formatted(.list(type: .and)))
    }

    @Test("A hinted agent adds no other")
    func aHintedAgentAddsNoOther() {
        // Me, Alice and a hinted agent: Element's own off-by-one counts me.
        let withAgent = Self.summary(heroes: [Self.alice], activeMembersCount: 3, activeServiceMembersCount: 1)
        let withoutAgent = Self.summary(heroes: [Self.alice], activeMembersCount: 2, activeServiceMembersCount: 0)

        #expect(withAgent.roomListDescription == withoutAgent.roomListDescription)
    }

    @Test("A room without a hint counts everyone, as Element does")
    func withoutHintEveryoneCounts() {
        let summary = Self.summary(heroes: [Self.alice], activeMembersCount: 4, activeServiceMembersCount: 0)

        #expect(summary.roomListDescription == ["Alice", L10n.commonManyMembers(3)].formatted(.list(type: .and)))
    }

    @Test("The others never go negative")
    func othersNeverNegative() {
        let summary = Self.summary(heroes: [Self.alice, Self.bob], activeMembersCount: 2, activeServiceMembersCount: 3)

        #expect(summary.roomListDescription == ["Alice", "Bob"].formatted(.list(type: .and)))
    }

    // MARK: - Helpers

    private static func summary(heroes: [UserProfile], activeMembersCount: UInt, activeServiceMembersCount: UInt) -> RoomSummary {
        RoomSummary(room: RoomSDKMock(), id: "!group:spiral.md", joinRequestType: nil, isJoined: true, name: "Group", isDirect: false,
                    isSpace: false, avatarURL: nil, heroes: heroes, activeMembersCount: activeMembersCount,
                    activeServiceMembersCount: activeServiceMembersCount, lastMessage: nil, lastMessageDate: nil, lastMessageState: nil,
                    unreadMessagesCount: 0, unreadMentionsCount: 0, unreadNotificationsCount: 0, notificationMode: nil, canonicalAlias: nil,
                    alternativeAliases: [], hasOngoingCall: false, activeCallIntent: nil, isMarkedUnread: false, isFavourite: false,
                    isTombstoned: false)
    }
}
