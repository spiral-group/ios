//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// A call configured on a room proxy fresh from `roomForIdentifier` reads
/// members that proxy is still loading; the wait in front of it is bounded
/// and only for a DM that has none yet.
@MainActor
struct NativeCallMemberWaitTests {
    /// Review follow-up 2026-10-11: answering a call or calling from a
    /// profile builds a room proxy whose members are still loading. A DM
    /// waits for them, briefly, so a renamed assistant DM still calls its
    /// assistant.
    @Test
    func aFreshDMWaitsForItsMembersBeforeTheCallIsConfigured() async {
        let roomInfo = Self.dm()
        roomInfo.rawName = "My assistant"
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])
        let roomProxy = Self.roomProxy(roomInfo, members: members)
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            members.send([Self.member(Self.me), Self.member(Self.assistant)])
        }

        let started = ContinuousClock.now
        await NativeCallConfiguration.awaitFirstMembers(of: roomProxy, timeout: .seconds(5))

        #expect(ContinuousClock.now - started < .seconds(5), "the members arrived inside the bound")
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members.value, ownUserID: Self.me).scope == .assistant)
    }

    /// Nothing arrives: the wait ends at its bound and the heroes decide.
    @Test
    func aFreshDMWhoseMembersNeverArriveFallsBackToTheHeroes() async {
        let roomInfo = Self.dm()
        roomInfo.heroes = [Self.hero(Self.assistant)]
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])

        let started = ContinuousClock.now
        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(roomInfo, members: members), timeout: .milliseconds(200))

        #expect(ContinuousClock.now - started >= .milliseconds(200))
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members.value, ownUserID: Self.me).scope == .assistant)
        roomInfo.heroes = []
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members.value, ownUserID: Self.me).scope == .direct)
    }

    /// The room screen's call button stays instant: a room whose members are
    /// loaded never waits, and neither does a group.
    @Test
    func aLoadedRoomOrAGroupNeverWaitsForMembers() async {
        let loaded = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([Self.member(Self.me), Self.member(Self.assistant)])
        let group = Self.dm()
        group.isDM = false
        let started = ContinuousClock.now

        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(Self.dm(), members: loaded), timeout: .seconds(5))
        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(group, members: .init([])), timeout: .seconds(5))

        #expect(ContinuousClock.now - started < .seconds(1))
    }

    /// Re-review 2026-10-11: `updateMembers()` publishes the store's members
    /// first (`membersNoSync`), which under lazy member loading can be just
    /// me, then the full list. The wait must hold out for the whole room —
    /// on the partial list the renamed assistant DM routed `.direct`.
    @Test
    func aPartialFirstLoadKeepsTheWaitGoingUntilTheWholeRoomIsThere() async {
        let roomInfo = Self.dm()
        roomInfo.rawName = "My assistant"
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([Self.member(Self.me)])
        let roomProxy = Self.roomProxy(roomInfo, members: members)
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            members.send([Self.member(Self.me), Self.member(Self.assistant)])
        }

        await NativeCallConfiguration.awaitFirstMembers(of: roomProxy, timeout: .seconds(5))

        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members.value, ownUserID: Self.me).scope == .assistant)
    }

    /// review, 2026-11-30: before the members load, the SDK's count of hinted members joined or invited can't tell an
    /// invited agent, or one that left beside a person naming themself, from a joined one. Dialled from a profile, such
    /// a DM waits up to `ambiguousTimeout` for its members, and they decide: Bob's call, not the assistant's.
    @Test(arguments: [true, false])
    func aDMWhoseAgentCountIsAmbiguousWaitsLongerForItsMembers(_ isInvitePending: Bool) async {
        let roomInfo = Self.ambiguousDM(isInvitePending: isInvitePending)
        let members = Self.membersArriving(after: .milliseconds(150), isInvitePending: isInvitePending)

        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(roomInfo, members: members),
                                                        timeout: .milliseconds(50), ambiguousTimeout: .milliseconds(500))

        #expect(NativeCallConfiguration.membersAreLoaded(members.value, joinedMembersCount: 2), "the wait outlasted the usual one")
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members.value, ownUserID: Self.me).scope == .direct)
    }

    /// Answering keeps the usual wait (review round 2): CallKit already shows a live call, and a longer blank start is
    /// worse. Without `ambiguousTimeout` the ambiguous DM waits as any other, and so does one that isn't ambiguous.
    @Test(arguments: [true, false])
    func anAnswerAndAnUnambiguousDMKeepTheUsualWait(_ isAmbiguous: Bool) async {
        let roomInfo = isAmbiguous ? Self.ambiguousDM(isInvitePending: true) : Self.dm()
        let members = Self.membersArriving(after: .milliseconds(150), isInvitePending: true)

        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(roomInfo, members: members),
                                                        timeout: .milliseconds(50),
                                                        ambiguousTimeout: isAmbiguous ? nil : .milliseconds(500))

        #expect(!NativeCallConfiguration.membersAreLoaded(members.value, joinedMembersCount: 2))
    }

    /// Members that never load: the longer wait ends at its bound, and the call goes on the SDK's count — in Alice and
    /// Bob's DM with the assistant only invited, and with a stale hint, that is still the assistant's call.
    @Test(arguments: [true, false])
    func anAmbiguousDMWhoseMembersNeverLoadCallsOnTheSDKsCount(_ isInvitePending: Bool) async {
        let roomInfo = Self.ambiguousDM(isInvitePending: isInvitePending)
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])

        let started = ContinuousClock.now
        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(roomInfo, members: members),
                                                        timeout: .milliseconds(50), ambiguousTimeout: .milliseconds(500))

        #expect(ContinuousClock.now - started >= .milliseconds(500))
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: [], ownUserID: Self.me).scope == .assistant)
    }

    /// AGENT-PLATFORM (1.0.4, lane AZ): since SDK spiral.8 a hinted id without a stored member event counts as active.
    /// Bob names a made-up agent in our DM's hint: dialled from a profile, the call waits for the members, and Bob is
    /// still the peer, not an assistant.
    @Test
    func aMadeUpAgentInTheHintDoesNotTurnADMIntoAnAssistantCall() async {
        let roomInfo = Self.dm()
        roomInfo.heroes = [Self.hero(Self.human)]
        roomInfo.activeServiceMembersCount = 1
        roomInfo.serviceMembers = ["@agent-madeup-1:localhost"]
        #expect(NativeCallConfiguration.isAgentCountAmbiguousBeforeMembersLoad(roomInfo: roomInfo, ownUserID: Self.me))

        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            members.send([Self.member(Self.me), Self.member(Self.human)])
        }
        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(roomInfo, members: members),
                                                        timeout: .milliseconds(50), ambiguousTimeout: .milliseconds(500))

        #expect(NativeCallConfiguration.membersAreLoaded(members.value, joinedMembersCount: 2), "the wait outlasted the usual one")
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members.value, ownUserID: Self.me) == 0)
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members.value, ownUserID: Self.me).scope == .direct)
    }

    /// AGENT-PLATFORM (1.0.4, lane AZ): a moderator names 25 made-up agents in a 30-person group's hint. Taken off the
    /// ring limit they would ring every phone; the call waits for the members, which say none of them joined.
    @Test
    func madeUpAgentsInTheHintDoNotMakeALargeGroupRing() async {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.isDirect = false
        roomInfo.isDM = false
        roomInfo.isSpace = false
        roomInfo.joinedMembersCount = 30
        roomInfo.invitedMembersCount = 0
        roomInfo.joinRule = .invite
        roomInfo.serviceMembers = Set((1...25).map { "@agent-madeup-\($0):localhost" })
        roomInfo.activeServiceMembersCount = 25
        #expect(NativeCallConfiguration.ringDependsOnAgentHints(roomInfo: roomInfo, ownUserID: Self.me))

        let people = [Self.member(Self.me)] + (1...29).map { Self.member("@person-\($0):localhost") }
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            members.send(people)
        }
        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(roomInfo, members: members), timeout: .seconds(5))

        #expect(NativeCallConfiguration.membersAreLoaded(members.value, joinedMembersCount: 30))
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members.value, ownUserID: Self.me).freshCallNotification == .notification)
    }

    /// Lane BA: a group whose members never load within the wait counts no hinted agent, made up or not, and
    /// notifies rather than rings: too few rings, never too many.
    @Test
    func aGroupWhoseMembersNeverLoadCountsNoHintedAgentAndNotifies() async {
        let roomInfo = Self.groupWithHintedAgents()
        #expect(NativeCallConfiguration.ringDependsOnAgentHints(roomInfo: roomInfo, ownUserID: Self.me))
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])

        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(roomInfo, members: members), timeout: .milliseconds(50))

        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members.value, ownUserID: Self.me) == 0)
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members.value, ownUserID: Self.me).freshCallNotification == .notification)
    }

    /// Lane BA: the same group whose full member list follows a partial one within the wait takes its two joined
    /// agents off, not the made-up one: 10 joined are 8 people, a ring.
    @Test
    func aGroupWhoseMembersLoadInTheWaitRingsWithItsJoinedAgentsOff() async {
        let roomInfo = Self.groupWithHintedAgents()
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([Self.member(Self.me)])
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            members.send([Self.member(Self.me)] + (1...7).map { Self.member("@person-\($0):localhost") }
                + [Self.member("@assistant-a:localhost"), Self.member("@agent-acme-1:localhost")])
        }

        await NativeCallConfiguration.awaitFirstMembers(of: Self.roomProxy(roomInfo, members: members), timeout: .seconds(5))

        #expect(NativeCallConfiguration.membersAreLoaded(members.value, joinedMembersCount: 10))
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members.value, ownUserID: Self.me) == 2)
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members.value, ownUserID: Self.me).freshCallNotification == .ring)
    }

    /// A private group of 10 joined whose hint names two of our agents and a made-up one.
    private static func groupWithHintedAgents() -> RoomInfoProxyMock {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.isDirect = false
        roomInfo.isDM = false
        roomInfo.isSpace = false
        roomInfo.joinedMembersCount = 10
        roomInfo.invitedMembersCount = 0
        roomInfo.joinRule = .invite
        roomInfo.serviceMembers = ["@assistant-a:localhost", "@agent-acme-1:localhost", "@agent-madeup-1:localhost"]
        roomInfo.activeServiceMembersCount = 3
        return roomInfo
    }

    /// A group whose ring doesn't turn on its hints calls at once, as before.
    @Test
    func aGroupWhoseRingDoesNotTurnOnItsHintsDoesNotWait() {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.isDM = false
        roomInfo.isSpace = false
        roomInfo.joinedMembersCount = 5
        roomInfo.joinRule = .invite
        roomInfo.serviceMembers = ["@assistant-a:localhost"]
        roomInfo.activeServiceMembersCount = 1
        #expect(!NativeCallConfiguration.ringDependsOnAgentHints(roomInfo: roomInfo, ownUserID: Self.me))
    }

    /// Alice (me) and Bob in a DM with an assistant only invited, or with a hint left by one that went.
    private static func ambiguousDM(isInvitePending: Bool) -> RoomInfoProxyMock {
        let roomInfo = dm()
        roomInfo.heroes = [hero(human)]
        roomInfo.activeServiceMembersCount = 1
        roomInfo.invitedMembersCount = isInvitePending ? 1 : 0
        roomInfo.serviceMembers = isInvitePending ? [assistant] : [assistant, human]
        return roomInfo
    }

    private static func membersArriving(after delay: Duration, isInvitePending: Bool) -> CurrentValueSubject<[RoomMemberProxyProtocol], Never> {
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])
        Task {
            try? await Task.sleep(for: delay)
            members.send([member(me), member(human),
                          RoomMemberProxyMock(with: .init(userID: assistant, membership: isInvitePending ? .invite : .leave))])
        }
        return members
    }

    /// A member list with fewer joined members than the room counts is not
    /// the room's members: the heroes decide, as with no list at all.
    @Test
    func aPartialMemberListFallsBackToTheHeroes() {
        let roomInfo = Self.dm()
        roomInfo.heroes = [Self.hero(Self.assistant)]
        let partial = [Self.member(Self.me)]

        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: partial, ownUserID: Self.me).scope == .assistant)
        roomInfo.heroes = []
        #expect(NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: partial, ownUserID: Self.me).scope == .direct)
    }

    private static func roomProxy(_ roomInfo: RoomInfoProxyMock,
                                  members: CurrentValueSubject<[RoomMemberProxyProtocol], Never>) -> JoinedRoomProxyMock {
        let roomProxy = JoinedRoomProxyMock(.init(id: "!dm:localhost"))
        roomProxy.ownUserID = me
        roomProxy.infoPublisher = CurrentValuePublisher(CurrentValueSubject<RoomInfoProxyProtocol, Never>(roomInfo))
        roomProxy.membersPublisher = CurrentValuePublisher(members)
        return roomProxy
    }

    private nonisolated static let me = "@walkb:localhost"
    private nonisolated static let assistant = "@assistant-walkb:localhost"
    private nonisolated static let human = "@walkowner:localhost"

    private static func hero(_ userID: String) -> RoomHero {
        RoomHero(userId: userID, displayName: nil, avatarUrl: nil, status: nil, call: nil)
    }

    private static func member(_ userID: String) -> RoomMemberProxyMock {
        RoomMemberProxyMock(with: .init(userID: userID, membership: .join))
    }

    /// A DM of two joined members without member hints.
    private static func dm() -> RoomInfoProxyMock {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.isDirect = true
        roomInfo.isDM = true
        roomInfo.isSpace = false
        roomInfo.joinedMembersCount = 2
        roomInfo.invitedMembersCount = 0
        roomInfo.activeServiceMembersCount = 0
        roomInfo.serviceMembers = []
        roomInfo.joinRule = .invite
        return roomInfo
    }
}
