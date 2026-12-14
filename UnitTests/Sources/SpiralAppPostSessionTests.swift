//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007): what an action is computed FROM.
//
// These exist because of something a device run showed and no unit test had:
// tapping twice inside one round trip produced one increment. Both actions
// were computed from the last CONFIRMED state, both claimed the same `seq`,
// and last-write-wins kept one.
//
// The fold is not at fault — an action carries the full state its sender
// computed, and a `seq` collision is exactly how the schema says to notice
// two senders working from the same base. The fault is that the second tap
// had no reason to be working from a stale base: we wrote the first one
// ourselves and knew about it.
//

import Combine
import Compound
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import SwiftUI
import Synchronization
import Testing

@MainActor
struct SpiralAppPostSessionTests {
    // MARK: - Helpers

    private static let postEventID = "$post"

    /// The bounds every reader holds an action to (the shared crate's limits).
    private static let maxSummaryLineScalars = 200
    private static let maxContentBytes = 32 * 1024
    private static let maxSeq = 100_000

    private static func numbers(ofJSON json: String) -> [String: Int] {
        let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        return object.compactMapValues { ($0 as? NSNumber)?.intValue }
    }

    /// A room that accepts every write and records what it was given, and
    /// whose relations never return anything — so the session is driven
    /// purely by what the test does, not by a fixture.
    private static func room(relations: [String] = []) -> JoinedRoomProxyMock {
        let room = JoinedRoomProxyMock(.init())
        room.loadSpiralAppRelationsForReturnValue = .success(relations)
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReturnValue = .success("$sent")
        room.subscribeToSpiralEventsTypesListenerReturnValue = .failure(.sdkError(SpiralTestError.noSubscription))
        return room
    }

    private enum SpiralTestError: Error { case noSubscription }

    /// The `content` of every action the session wrote, parsed.
    private static func written(_ room: JoinedRoomProxyMock) -> [[String: Any]] {
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations.compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.content.utf8)) as? [String: Any]
        }
    }

    /// The `by` of an action carrying a single `incr`, if that is what it is.
    ///
    /// Actions assert on their OPERATION rather than on a state blob: the
    /// blob left the wire when it turned out to be 85–90 % of an event that
    /// nothing read.
    private static func incrementBy(_ action: [String: Any]) -> Int? {
        ((action["op"] as? [String: Any])?["incr"] as? [String: Any])?["by"] as? Int
    }

    /// The appended item of an action carrying a single `listAppend`.
    private static func appendedItem(_ action: [String: Any]) -> String? {
        ((action["op"] as? [String: Any])?["listAppend"] as? [String: Any])?["item"] as? String
    }

    private static func session(_ room: JoinedRoomProxyMock) async -> SpiralAppPostSession {
        let session = SpiralAppPostSession(postEventID: postEventID,
                                           roomProxy: room,
                                           feed: SpiralAppActionFeed(roomProxy: room))
        await session.start()
        return session
    }

    // MARK: - The defect

    @Test
    func aSecondTapBeforeTheFirstComesBackStillCounts() async {
        // The device case, reduced: two operations with nothing arriving in
        // between. Before the fix both wrote count 1 and seq 1.
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1))
        _ = await session.apply(.increment(path: ["count"], by: 1))

        let actions = Self.written(room)
        #expect(actions.count == 2)
        #expect(actions[0]["seq"] as? Int == 1)
        #expect(actions[1]["seq"] as? Int == 2)
        // Both carry the increment itself, not a computed total: what the
        // room folds is the operations, and a second `incr 1` is what makes
        // the count two even though neither action says "two".
        #expect(Self.incrementBy(actions[0]) == 1)
        #expect(Self.incrementBy(actions[1]) == 1)
    }

    /// An action is its operation. The whole state used to ride along beside
    /// it and was 85–90 % of the event — 11.5 KB on a drawing fifteen strokes
    /// old, carrying 900 bytes of new fact, growing with every stroke for
    /// everyone in the room. The fold never read it: a blob is a checkpoint
    /// only when an action has no operation, and none did.
    @Test
    func anActionCarriesItsOperationAndNotTheWholeState() async {
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.apply(.set(path: ["title"], value: .string("Обід")))

        let written = Self.written(room)
        #expect(written.count == 1)
        #expect(written[0]["op"] != nil, "the operation is the point of the action")
        #expect(written[0]["state"] == nil, "the state blob is back on the wire")
    }

    @Test
    func aBurstNumbersItselfInOrder() async {
        let room = Self.room()
        let session = await Self.session(room)

        for _ in 0..<5 {
            _ = await session.apply(.increment(path: ["count"], by: 1))
        }

        #expect(Self.written(room).compactMap { $0["seq"] as? Int } == [1, 2, 3, 4, 5])
    }

    @Test
    func operationsOtherThanCountersAlsoStack() async {
        // `incr` is the obvious victim, but anything reading the previous
        // value is: a list would append to the same empty array twice.
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.apply(.listAppend(path: ["items"], item: .string("a")))
        _ = await session.apply(.listAppend(path: ["items"], item: .string("b")))

        let written = Self.written(room)
        #expect(written.count == 2)
        #expect(Self.appendedItem(written[0]) == "a")
        #expect(Self.appendedItem(written[1]) == "b")
    }

    // MARK: - Not replaying what was never written

    @Test
    func aRefusedWriteIsNotReplayed() async {
        // A send that failed left nothing in the room, so replaying it would
        // invent a change no other client will ever see.
        let room = Self.room()
        let session = await Self.session(room)

        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReturnValue = .failure(.sdkError(SpiralTestError.noSubscription))
        _ = await session.apply(.increment(path: ["count"], by: 1))

        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReturnValue = .success("$sent")
        _ = await session.apply(.increment(path: ["count"], by: 1))

        let actions = Self.written(room)
        #expect(actions.count == 2)
        // The second write is the first SURVIVING one, so it starts again at 1.
        #expect(actions[1]["seq"] as? Int == 1)
        #expect(Self.incrementBy(actions[1]) == 1)
    }

    /// 6.11 A2 — the LOCAL ECHO. The app is shown the working state the
    /// moment an operation is pending, at the pending seq, so the fold it
    /// adopts when `apply` resolves already holds the tap and nothing
    /// flickers back. It does not double: the SDK's `adopt` replaces its own
    /// optimistic copy with the pushed state rather than stacking on it.
    @Test
    func aPendingOperationIsEchoedToTheAppBeforeTheRoomConfirmsIt() async {
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1))

        #expect(Self.numbers(ofJSON: session.workingStateJSON) == ["count": 1])
        #expect(session.snapshot.numbers == ["count": 1])
        #expect(session.snapshot.seq == 1)
    }

    @Test
    func aFailedSendTakesItsEchoBack() async {
        let room = Self.room()
        let session = await Self.session(room)
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReturnValue = .failure(.sdkError(SpiralTestError.noSubscription))

        _ = await session.apply(.increment(path: ["count"], by: 1))

        #expect(session.snapshot.stateJSON == "{}")
        #expect(session.snapshot.seq == 0)
    }

    // MARK: - What the post says where its code is not running

    @Test
    func aSummaryRidesAlongWithTheAction() async {
        // The only thing a client can show without executing the app: the
        // timeline card, a push, a search snapshot.
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1),
                                summary: ["line": "1 tap", "notify": "badge"])

        let written = Self.written(room).first
        let summary = written?["summary"] as? [String: Any]
        #expect(summary?["line"] as? String == "1 tap")
        #expect(summary?["notify"] as? String == "badge")
    }

    /// Every reader cuts a line past 200 code points; the app cuts its own
    /// before it leaves, with an ellipsis, so what it wrote is what is shown.
    @Test
    func aLongSummaryLineIsCutBeforeItIsSent() async {
        let room = Self.room()
        let session = await Self.session(room)
        let long = String(repeating: "ї", count: 300)

        _ = await session.apply(.increment(path: ["n"], by: 1), summary: ["line": long])
        _ = await session.apply(.increment(path: ["n"], by: 1), summary: ["line": ["uk": long, "en": "ok"]])

        let written = Self.written(room).map { $0["summary"] as? [String: Any] }
        let plain = written[0]?["line"] as? String
        let byLanguage = written[1]?["line"] as? [String: String]
        #expect(plain?.unicodeScalars.count == Self.maxSummaryLineScalars)
        #expect(plain?.hasSuffix("…") == true)
        #expect(byLanguage?["uk"]?.unicodeScalars.count == Self.maxSummaryLineScalars)
        #expect(byLanguage?["en"] == "ok")
    }

    /// M4: an action past the bound every reader holds it to is not sent.
    @Test
    func anActionPastTheContentBoundIsRefusedRatherThanWritten() async {
        let room = Self.room()
        let session = await Self.session(room)

        let result = await session.apply(.increment(path: ["n"], by: 1),
                                         summary: ["padding": String(repeating: "x", count: Self.maxContentBytes)])

        if case .failure(.actionTooLarge) = result { } else {
            Issue.record("an action past the content bound was written")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    #if DEBUG
    /// The debug build stamps when an action left (`dbg`), after the crate
    /// measured it: an action just within the bound goes without the stamp
    /// rather than past it (review of lane BO).
    @Test
    func theDebugStampNeverCarriesAnActionPastTheBound() async throws {
        let room = Self.room()
        let session = try SpiralAppPostSession(postEventID: Self.postEventID,
                                               roomProxy: room,
                                               feed: SpiralAppActionFeed(roomProxy: room),
                                               bucket: SpiralTokenBucket(capacity: 1000, refillIntervalS: 0.001))
        await session.start()

        // The largest padding the crate takes, within 8 bytes: too close to
        // the bound for the stamp to fit.
        var padding = Self.maxContentBytes
        while padding > 0 {
            if case .success = await session.apply(.increment(path: ["n"], by: 1),
                                                   summary: ["padding": String(repeating: "x", count: padding)]) {
                break
            }
            padding -= 8
        }

        let sent = room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations.map(\.content)
        #expect(sent.count == 1)
        #expect(sent.allSatisfy { $0.utf8.count <= Self.maxContentBytes }, "an action went out past the bound")
    }
    #endif

    @Test
    func anActionWithoutASummaryCarriesNoSummaryKey() async {
        // An app that says nothing must not write an empty object that a
        // native card would then try to render.
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1))

        #expect(Self.written(room).first?["summary"] == nil)
    }

    // MARK: - What an app is allowed to know

    @Test
    func contextNamesTheViewerTheRoomAndThePost() async {
        let room = Self.room()
        let session = await Self.session(room)

        let context = session.context
        #expect(context["postId"] as? String == Self.postEventID)
        #expect(context["roomId"] as? String == room.id)
        #expect(context["userId"] as? String == room.ownUserID)
    }

    @Test
    func membersAreOnlyPeopleActuallyInTheRoom() async {
        // An app counting "3 of 5" must not count someone who left or was
        // only invited.
        let room = Self.room()
        room.membersPublisher = CurrentValueSubject([
            RoomMemberProxyMock(with: .init(userID: "@joined:spiral.md",
                                            displayName: "Joined",
                                            membership: .join)),
            RoomMemberProxyMock(with: .init(userID: "@left:spiral.md",
                                            displayName: "Left",
                                            membership: .leave)),
            RoomMemberProxyMock(with: .init(userID: "@invited:spiral.md",
                                            displayName: "Invited",
                                            membership: .invite))
        ]).asCurrentValuePublisher()

        let session = await Self.session(room)
        let members = await session.members()["members"] as? [[String: Any]]

        #expect(members?.count == 1)
        #expect(members?.first?["userId"] as? String == "@joined:spiral.md")
    }

    @Test
    func anAppThatAsksBeforeTheRosterLoadsGetsTheRoster() async {
        // A room shows its posts before its roster loads, and
        // `useRoomMembers` asks once: answered with nobody but us, an app
        // showed an empty room for good (2026-09-22).
        let room = Self.room()
        let me = RoomMemberProxyMock(with: .init(userID: "@me:spiral.md", displayName: "Me", membership: .join))
        let anya = RoomMemberProxyMock(with: .init(userID: "@anya:spiral.md", displayName: "Anya", membership: .join))
        let roster = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([me])
        room.membersPublisher = roster.asCurrentValuePublisher()
        room.updateMembersClosure = {
            roster.send([me, anya])
            return .success(())
        }

        let session = await Self.session(room)
        let members = await session.members()["members"] as? [[String: Any]]

        #expect(room.updateMembersCallsCount == 1)
        #expect(members?.count == 2)
    }

    @Test
    func aLoadedRosterIsNotFetchedAgain() async {
        // Every post in a room asks; a roster already there must not send
        // each of them to the server.
        let room = Self.room()
        room.membersPublisher = CurrentValueSubject([
            RoomMemberProxyMock(with: .init(userID: "@me:spiral.md", displayName: "Me", membership: .join)),
            RoomMemberProxyMock(with: .init(userID: "@anya:spiral.md", displayName: "Anya", membership: .join))
        ]).asCurrentValuePublisher()

        let session = await Self.session(room)
        let members = await session.members()["members"] as? [[String: Any]]

        #expect(room.updateMembersCallsCount == 0)
        #expect(members?.count == 2)
    }

    // MARK: - People, not agents; avatars as the messenger has them (§ 5.64)

    @Test
    func theAgentIsNotAPersonInTheRoom() async {
        let room = Self.room()
        room.ownUserID = "@me:spiral.md" // AGENT-PLATFORM (1.0.4): this server's agents.
        room.membersPublisher = CurrentValueSubject([
            RoomMemberProxyMock(with: .init(userID: "@me:spiral.md", displayName: "Me", membership: .join)),
            RoomMemberProxyMock(with: .init(userID: "@anya:spiral.md", displayName: "Anya", membership: .join)),
            // AGENT-PLATFORM (1.0.4, lane AZ): the agents the room's member hint names.
            RoomMemberProxyMock(with: .init(userID: "@assistant-me:spiral.md", displayName: "Assistant Me 2", membership: .join, isServiceMember: true)),
            RoomMemberProxyMock(with: .init(userID: "@agent-sales-1:spiral.md", displayName: "Sales", membership: .join, isServiceMember: true))
        ]).asCurrentValuePublisher()

        let session = await Self.session(room)
        let members = await session.members()["members"] as? [[String: Any]]

        #expect(members?.map { $0["userId"] as? String } == ["@me:spiral.md", "@anya:spiral.md"])
        #expect(room.updateMembersCallsCount == 0, "two people is a roster; the agent did not make it look empty")
        #expect(SpiralAppPostSession.isAgent("@agentsmith:spiral.md") == false, "a person whose name starts with agent")
        #expect(SpiralAppPostSession.isAgent("assistant-x:spiral.md") == false)
    }

    /// AGENT-PLATFORM (1.0.4, lane AZ): who plays is who «People» lists (`SpiralRoomPeople`): the agents the room's
    /// member hint names are left out; another server's `@agent-…` the hint doesn't name is a person.
    @Test("An unhinted agent of another server plays; the hinted agents are left out")
    func anotherServersAgentIsAPersonInThePost() async {
        let room = Self.room()
        room.ownUserID = "@me:spiral.md"
        room.membersPublisher = CurrentValueSubject([
            RoomMemberProxyMock(with: .init(userID: "@me:spiral.md", displayName: "Me", membership: .join)),
            RoomMemberProxyMock(with: .init(userID: "@agent-x:example.org", displayName: "X", membership: .join)),
            RoomMemberProxyMock(with: .init(userID: "@assistant-me:spiral.md", displayName: "Assistant Me 2", membership: .join, isServiceMember: true))
        ]).asCurrentValuePublisher()

        let session = await Self.session(room)
        let members = await session.members()["members"] as? [[String: Any]]

        #expect(members?.map { $0["userId"] as? String } == ["@me:spiral.md", "@agent-x:example.org"])
    }

    /// AGENT-PLATFORM (1.0.4, lane AZ): where this server's agent couldn't write its member hint, «People» counts it,
    /// but it still doesn't play.
    @Test("An unhinted agent of this server doesn't play")
    func anUnhintedLocalAgentDoesNotPlay() async {
        let room = Self.room()
        room.ownUserID = "@me:spiral.md"
        room.membersPublisher = CurrentValueSubject([
            RoomMemberProxyMock(with: .init(userID: "@me:spiral.md", displayName: "Me", membership: .join)),
            RoomMemberProxyMock(with: .init(userID: "@anya:spiral.md", displayName: "Anya", membership: .join)),
            RoomMemberProxyMock(with: .init(userID: "@assistant-me:spiral.md", displayName: "Assistant Me 2", membership: .join))
        ]).asCurrentValuePublisher()

        let session = await Self.session(room)
        let members = await session.members()["members"] as? [[String: Any]]

        #expect(members?.map { $0["userId"] as? String } == ["@me:spiral.md", "@anya:spiral.md"])
    }

    /// The frame has no network, so an avatar travels as the messenger's own
    /// thumbnail in a `data:` URL; one that does not load is simply absent.
    @Test
    func anAvatarIsHandedOverAsAThumbnail() async throws {
        let media = MediaProviderMock(.init())
        media.loadThumbnailForSourceSourceSizeClosure = { source, size in
            #expect(size == SpiralAppPostSession.avatarSize)
            return source.url == .mockMXCUserAvatar ? .success(Data([0xFF, 0xD8, 0xFF])) : .failure(.failedRetrievingImage)
        }
        let members: [RoomMemberProxyProtocol] = [
            RoomMemberProxyMock(with: .init(userID: "@a:spiral.md", displayName: "A", avatarURL: .mockMXCUserAvatar, membership: .join)),
            RoomMemberProxyMock(with: .init(userID: "@b:spiral.md", displayName: "B", avatarURL: .mockMXCImage, membership: .join)),
            RoomMemberProxyMock(with: .init(userID: "@c:spiral.md", displayName: "C", membership: .join))
        ]

        let payload = await SpiralAppPostSession.membersPayload(members, ownUserID: "@me:spiral.md", mediaProvider: media)
        let entries = try #require(payload["members"] as? [[String: Any]])

        #expect(entries[0]["avatarUrl"] as? String == "data:image/jpeg;base64,/9j/")
        #expect(entries[1]["avatarUrl"] == nil, "a thumbnail that did not load leaves the placeholder")
        #expect(entries[2]["avatarUrl"] == nil)
        #expect(media.loadThumbnailForSourceSourceSizeCallsCount == 2, "no fetch for a member without an avatar")
    }

    /// The kit colours a placeholder avatar by Compound's own hash so a post
    /// shows the same colour the room list shows for the same person; this
    /// pins the number the kit's test pins (`decorativeIndex`).
    @Test
    func thePlaceholderColourIsTheMessengers() {
        // Compound's `String.hashCode`: the sum of the code points, mod the six
        // decorative colours. Pinned here as the same number the kit pins.
        let sum = "@emmm:spiral.md".unicodeScalars.reduce(0) { $0 + Int($1.value) }
        #expect(sum % 6 + 1 == 5)
        // And the id with that sum lands on the same colour as one whose sum
        // is 4 — i.e. the messenger reads the same slot.
        #expect(Color.compound.decorativeColor(for: "@emmm:spiral.md") == Color.compound.decorativeColor(for: "\u{04}"))
    }

    // MARK: - The roster follows the room (§ 5.67)

    /// Someone joining while the post is mounted is published as a new
    /// roster; a name changing is not; the agent joining is not.
    @Test
    func theRosterIsPublishedWhenThePeopleChange() async throws {
        let room = Self.room()
        room.ownUserID = "@me:spiral.md" // AGENT-PLATFORM (1.0.4): this server's agents.
        let me = RoomMemberProxyMock(with: .init(userID: "@me:spiral.md", displayName: "Me", membership: .join))
        let roster = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([me])
        room.membersPublisher = roster.asCurrentValuePublisher()
        let session = await Self.session(room)

        var published: [[String]] = []
        let cancellable = session.membersPublisher.sink { payload in
            published.append((payload["members"] as? [[String: Any]])?.compactMap { $0["userId"] as? String } ?? [])
        }
        defer { cancellable.cancel() }

        roster.send([me, RoomMemberProxyMock(with: .init(userID: "@me:spiral.md", displayName: "Me!", membership: .join))].suffix(1).map { $0 })
        // AGENT-PLATFORM (1.0.4, lane AZ): the agent joins named by the room's member hint.
        roster.send([me, RoomMemberProxyMock(with: .init(userID: "@assistant-me:spiral.md", displayName: "Assistant", membership: .join, isServiceMember: true))])
        roster.send([me, RoomMemberProxyMock(with: .init(userID: "@anya:spiral.md", displayName: "Anya", membership: .join))])
        try await Task.sleep(for: .milliseconds(200))

        #expect(published == [["@me:spiral.md", "@anya:spiral.md"]])
    }

    // MARK: - «Your move» (§ 5.73, § 5.74)

    /// One raw action by `sender` that pinged `mentions`.
    private static func rawAction(_ eventID: String, ts: UInt64, sender: String, mentions: [String] = []) -> String {
        let pinged = mentions.isEmpty ? "" : #","m.mentions":{"user_ids":["\#(mentions.joined(separator: "\",\""))"]}"#
        return """
        {"type":"com.spiral.app.action","event_id":"\(eventID)","sender":"\(sender)","origin_server_ts":\(ts),
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(ts),
                    "op":{"incr":{"path":"n","by":1}}\(pinged)}}
        """
    }

    /// An action that names someone carries the mention itself: the mention
    /// rule reads `m.mentions` whatever the event's type, so the named person
    /// is pushed and nobody else is (§ 5.73). Never oneself or an agent, and
    /// no message beside the move.
    @Test
    func namingSomeoneInASummaryMentionsThemOnTheActionItself() async {
        let room = Self.room()
        let session = await Self.session(room)
        let me = room.ownUserID
        let bob = RoomMemberProxyMock.mockBob.userID

        _ = await session.apply(.increment(path: ["n"], by: 1), summary: ["line": "e2–e4", "notify_users": [bob, bob, me, "@assistant-me:spiral.md"]])
        _ = await session.apply(.increment(path: ["n"], by: 1), summary: ["line": "quiet"])

        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2, "no message beside the move")
        let actions = Self.written(room)
        #expect(actions.count == 2)
        #expect((actions[0]["m.mentions"] as? [String: Any])?["user_ids"] as? [String] == [bob], "once each, never oneself or an agent")
        #expect(actions[1]["m.mentions"] == nil)
    }

    /// AGENT-PLATFORM (1.0.4): this server's agent, joined to the room, is still never pinged.
    @Test("A joined agent of this server is never pinged")
    func aJoinedAgentIsNeverPinged() async {
        let room = Self.room()
        let bob = RoomMemberProxyMock.mockBob
        let assistant = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", displayName: "Assistant", membership: .join))
        room.membersPublisher = CurrentValueSubject([RoomMemberProxyMock.mockMe, bob, assistant]).asCurrentValuePublisher()
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["n"], by: 1), summary: ["notify_users": [assistant.userID, bob.userID]])

        #expect((Self.written(room)[0]["m.mentions"] as? [String: Any])?["user_ids"] as? [String] == [bob.userID])
    }

    /// F5: a ping names only people joined to the room — not someone who
    /// left, was only invited, or was never here.
    @Test
    func aPingNamesOnlyPeopleInTheRoom() async {
        let room = Self.room()
        let session = await Self.session(room)
        let bob = RoomMemberProxyMock.mockBob.userID

        _ = await session.apply(.increment(path: ["n"], by: 1),
                                summary: ["notify_users": ["@stranger:elsewhere.test", RoomMemberProxyMock.mockInvited.userID, bob]])

        #expect((Self.written(room)[0]["m.mentions"] as? [String: Any])?["user_ids"] as? [String] == [bob])
    }

    /// Pinged and not answered: not pinged again — however many actions name
    /// them, and however fast. It was once a minute per person per session,
    /// and in a quick game of chess that swallowed three replies in five
    /// (§ 5.74). Our own action still on its way counts as a ping already.
    @Test
    func someonePingedIsNotPingedAgainUntilTheyAct() async {
        let bob = RoomMemberProxyMock.mockBob.userID
        let me = JoinedRoomProxyMock(.init()).ownUserID

        // We pinged Bob, and he has not touched the post since.
        let waiting = Self.room(relations: [Self.rawAction("$1", ts: 1, sender: me, mentions: [bob])])
        let quiet = await Self.session(waiting)
        _ = await quiet.apply(.increment(path: ["n"], by: 1), summary: ["notify_users": [bob]])
        #expect(Self.written(waiting)[0]["m.mentions"] == nil, "Bob has not answered the last ping")

        // Bob moved after it: he has answered, and this move is news again.
        let answered = Self.room(relations: [Self.rawAction("$1", ts: 1, sender: me, mentions: [bob]),
                                             Self.rawAction("$2", ts: 2, sender: bob, mentions: [me])])
        let quick = await Self.session(answered)
        _ = await quick.apply(.increment(path: ["n"], by: 1), summary: ["notify_users": [bob]])
        _ = await quick.apply(.increment(path: ["n"], by: 1), summary: ["notify_users": [bob]])
        let written = Self.written(answered)
        #expect((written[0]["m.mentions"] as? [String: Any])?["user_ids"] as? [String] == [bob], "a reply a second ago still counts")
        #expect(written[1]["m.mentions"] == nil, "our first ping is still on its way")
    }

    // MARK: - Not flooding the room (H2)

    @Test
    func aFloodOfWritesIsRefusedPastTheBucketAndResumesAtItsRate() async {
        final class Clock { var now: TimeInterval = 0 }
        let clock = Clock()
        let room = Self.room()
        let session = SpiralAppPostSession(postEventID: Self.postEventID,
                                           roomProxy: room,
                                           feed: SpiralAppActionFeed(roomProxy: room),
                                           now: { clock.now })
        await session.start()

        for _ in 0..<10 {
            guard case .success = await session.apply(.increment(path: ["n"], by: 1)) else {
                Issue.record("a burst inside the bucket was refused")
                return
            }
        }
        if case .failure(.rateLimited) = await session.apply(.increment(path: ["n"], by: 1)) { } else {
            Issue.record("the eleventh write at once went out")
        }
        #expect(Self.written(room).count == 10)

        clock.now += 0.3
        if case .failure = await session.apply(.increment(path: ["n"], by: 1)) {
            Issue.record("the bucket did not refill")
        }
        #expect(Self.written(room).compactMap { $0["seq"] as? Int } == Array(1...11), "a refused write must not use up a seq")
    }

    // MARK: - Refusing to brick the post

    /// H1: the next `seq` never goes past the bound every reader holds an
    /// action to, and is never computed as `Int.max + 1`.
    @Test
    func aPostAtTheLastSeqRefusesTheNextWriteInsteadOfOverflowing() async {
        let room = Self.room(relations: [Self.rawAction("$last", ts: UInt64(Self.maxSeq), sender: "@a:spiral.md")])
        let session = await Self.session(room)
        #expect(session.snapshot.seq == Self.maxSeq)

        let result = await session.apply(.increment(path: ["n"], by: 1))

        if case .failure(.sequenceExhausted) = result { } else {
            Issue.record("wrote past the last seq a reader accepts")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    @Test
    func aStatePastTheBudgetIsRefusedRatherThanWritten() async {
        // Every action carries the whole state and a Matrix event caps at
        // 64 KB, so an app that only grows would one day write a state no
        // event can hold — and from then on nothing could be written at all,
        // including whatever would shrink it back.
        let room = Self.room()
        let session = await Self.session(room)

        let huge = String(repeating: "x", count: 20 * 1024)
        let result = await session.apply(.set(path: ["blob"], value: .string(huge)))

        if case .failure(.stateTooLarge) = result { } else {
            Issue.record("a state past the budget was written")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    /// The number rule (W9 § 6.8): an action whose content holds a number that
    /// isn't an integer within ±(2^53−1) is no action to any reader, so the
    /// host refuses it rather than answer «ok» for a write nobody applies.
    /// The runtime sends a fraction as a tagged string; what reaches here as a
    /// number is an app's raw write.
    @Test
    func aWriteThatBreaksTheNumberRuleIsRefusedRatherThanSent() async {
        let room = Self.room()
        let session = await Self.session(room)

        let refused: [(SpiralAppTestOperation, [String: Any]?)] = [
            (.set(path: ["a"], value: .number(0.5)), nil),
            (.set(path: ["a"], value: .number(9_007_199_254_740_992)), nil),
            (.set(path: ["a"], value: .number(-9_007_199_254_740_992)), nil),
            (.set(path: ["a"], value: .number(-0.0)), nil),
            (.set(path: ["a"], value: .number(1e308)), nil),
            (.increment(path: ["n"], by: 1e308), nil),
            (.listAppend(path: ["l"], item: .array([.object(["x": .number(1.5)])])), nil),
            (.batch([.increment(path: ["n"], by: 1), .increment(path: ["n"], by: 0.25)]), nil),
            (.increment(path: ["n"], by: 1), ["line": "score", "score": 0.5])
        ]
        for (operation, summary) in refused {
            let result = await session.apply(operation, summary: summary)
            if case .failure(.notApplicable) = result { } else {
                Issue.record("a write against the number rule was not refused: \(operation.json)")
            }
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)

        for operation in [SpiralAppTestOperation.set(path: ["a"], value: .number(9_007_199_254_740_991)),
                          .set(path: ["b"], value: .number(-9_007_199_254_740_991)),
                          .increment(path: ["n"], by: 3)] {
            if case .failure(let error) = await session.apply(operation) {
                Issue.record("an integer write was refused: \(operation.json) — \(error)")
            }
        }
        let written = Self.written(room)
        #expect(written.count == 3)
        #expect(((written[0]["op"] as? [String: Any])?["set"] as? [String: Any])?["value"] as? Int == 9_007_199_254_740_991)
        #expect(SpiralAppPostError.notApplicable.bridgeCode == .rejected)
    }

    /// A summary is the app's own object. One holding a number no JSON can
    /// carry raised an exception `try?` does not catch when the action was
    /// encoded; it is refused before anything encodes it.
    @Test
    func aSummaryHoldingANonFiniteNumberIsRefusedNotEncoded() async {
        let room = Self.room()
        let session = await Self.session(room)

        let result = await session.apply(.increment(path: ["n"], by: 1), summary: ["line": "far", "x": [[Double.infinity]]])

        if case .failure(.notApplicable) = result { } else {
            Issue.record("a summary holding infinity was not refused")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    /// An `incr` whose sum passes 2^53 stays a double in the state, the same on
    /// every reader. Written back raw it would be no action, so it isn't.
    @Test
    func aSumPastTheIntegersStaysADoubleAndIsNotWrittenBack() async {
        let big = { (seq: Int) in
            """
            {"type":"com.spiral.app.action","event_id":"$big\(seq)","sender":"@a:spiral.md","origin_server_ts":\(seq),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(seq),
                        "op":{"incr":{"path":"n","by":9007199254740991}}}}
            """
        }
        let room = Self.room(relations: [big(1), big(2)])
        let session = await Self.session(room)
        let sum = (session.snapshot.object["n"] as? NSNumber)?.doubleValue
        #expect(sum == 18_014_398_509_481_982)

        let copied = await session.apply(.set(path: ["m"], value: sum.map(SpiralAppTestValue.number) ?? .null))
        if case .failure(.notApplicable) = copied { } else {
            Issue.record("a number past the integers was written back raw")
        }
        if case .failure(let error) = await session.apply(.increment(path: ["n"], by: 1)) {
            Issue.record("an integer incr on a large sum was refused: \(error)")
        }
        #expect(Self.written(room).count == 1)
    }

    @Test
    func aSummaryNestedPastTheBoundIsRefusedRatherThanSent() async {
        let room = Self.room()
        let session = await Self.session(room)
        // The crate's summary bound is 32 levels (`MAX_VALUE_DEPTH`), the
        // summary itself the first: this is one past it.
        let maxDepth = 32
        var deep: Any = 1
        for _ in 0..<maxDepth { deep = [deep] }

        let refused = await session.apply(.increment(path: ["n"], by: 1), summary: ["line": "hi", "x": deep])
        if case .failure(.notApplicable) = refused { } else {
            Issue.record("a summary nested past the bound was sent")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)

        // At the bound it goes: the outer summary object is a level too.
        var atBound: Any = 1
        for _ in 0..<(maxDepth - 1) { atBound = [atBound] }
        let sent = await session.apply(.increment(path: ["n"], by: 1), summary: ["line": "hi", "x": atBound])
        if case .failure(let error) = sent { Issue.record("a summary at the bound was refused: \(error)") }
        #expect(Self.written(room).count == 1)
    }

    @Test
    func aRefusedOversizeDoesNotPoisonTheNextWrite() async {
        // The refusal happens before the operation joins `pending`, so the
        // app can carry on rather than being stuck behind its own mistake.
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.apply(.set(path: ["blob"], value: .string(String(repeating: "x", count: 20 * 1024))))
        _ = await session.apply(.increment(path: ["count"], by: 1))

        let written = Self.written(room)
        // The oversized write never left, so the only action is the one that
        // followed it — and it carries its own operation, nothing of the
        // state that was refused.
        #expect(written.count == 1)
        #expect(Self.incrementBy(written[0]) == 1)
        #expect(written[0]["seq"] as? Int == 1)
    }

    /// The second open check of W9 § 6.8 («Writing follows reading»): the
    /// write check looked only at the final state, while every reader measures
    /// it every 64 operations. After 63 actions a batch `[set 17 KB, del it]`
    /// ends small, but its `set` is the 64th operation: every reader's fold
    /// stops there, over the budget, and the post stayed partial for everyone,
    /// with nothing anyone could write to undo it.
    @Test
    func aBatchThatOvershootsTheBudgetBetweenItsMembersIsRefused() async {
        let actions = (1...63).map { seq in
            """
            {"type":"com.spiral.app.action","event_id":"$k\(seq)","sender":"@a:spiral.md","origin_server_ts":\(seq),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(seq),
                        "op":{"set":{"path":"k\(seq)","value":1}}}}
            """
        }
        let blob = SpiralAppTestValue.string(String(repeating: "x", count: 17 * 1024))
        let overshoot = SpiralAppTestOperation.batch([.set(path: ["blob"], value: blob), .delete(path: ["blob"])])

        // What every reader would make of it, had it gone out.
        let everyReader = SpiralAppPostState(postEventId: "$post", ownUserId: "@b:spiral.md")
        _ = everyReader.absorb(rawEvents: actions + ["""
        {"type":"com.spiral.app.action","event_id":"$write","sender":"@me:matrix.org","origin_server_ts":64,
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":64,"op":\(overshoot.json)}}
        """])
        #expect(everyReader.snapshot(language: "en").isOverBudget, "the case this guards against")

        let room = Self.room(relations: actions)
        let session = await Self.session(room)
        #expect(session.snapshot.readiness == .ready)

        let result = await session.apply(overshoot)

        if case .failure(.stateTooLarge) = result { } else {
            Issue.record("a write every reader's fold stops at was sent")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)

        // The same set alone, small enough, still goes.
        if case .failure(let error) = await session.apply(.set(path: ["note"], value: .string("ok"))) {
            Issue.record("an ordinary write was refused: \(error)")
        }
    }

    /// A post others have already pushed past the budget applies nothing after
    /// the point where it stopped, so a small write on top of it — which fits
    /// on the state the reader shows — is applied by nobody, and is refused.
    @Test
    func aWriteOnAPostAlreadyPastTheBudgetIsRefused() async {
        let filler = String(repeating: "y", count: 16 * 1024 - 100)
        let action = { (seq: Int, path: String, value: String) in
            """
            {"type":"com.spiral.app.action","event_id":"$big\(seq)","sender":"@a:spiral.md","origin_server_ts":\(seq),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(seq),
                        "op":{"set":{"path":"\(path)","value":"\(value)"}}}}
            """
        }
        let room = Self.room(relations: [action(1, "f", filler), action(2, "g", String(repeating: "z", count: 200))])
        let session = await Self.session(room)
        #expect(session.snapshot.readiness == .partial(missing: []), "over the budget, and still vouched")

        let result = await session.apply(.set(path: ["h"], value: .string("hi")))

        if case .failure(.stateTooLarge) = result { } else {
            Issue.record("a write no reader applies was sent: \(result)")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    /// A reader keeps the first 2,000 actions of a post in room order, so a
    /// 2,001st is applied by nobody.
    @Test
    func aWritePastTheActionsAReaderKeepsIsRefused() async {
        let actions = (1...SpiralAppStateReader.maxKnownActions).map { seq in
            """
            {"type":"com.spiral.app.action","event_id":"$a\(seq)","sender":"@a:spiral.md","origin_server_ts":\(seq),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(seq),"op":{"incr":{"path":"n","by":1}}}}
            """
        }
        let room = Self.room(relations: actions)
        let session = await Self.session(room)

        let result = await session.apply(.increment(path: ["n"], by: 1))

        if case .failure(.tooManyActions) = result { } else {
            Issue.record("a write no reader keeps was not refused as such: \(result)")
        }
        // Its own code, not `rejected`: the one refusal a post tells its
        // reader about (plan item for 1.0.4, shell README § Pushes).
        #expect(SpiralAppPostError.tooManyActions.bridgeCode == .full)
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    /// The cut is made the moment an action past the bound arrives, as the
    /// shared Rust crate's reader makes it (`read`), not at the end of the
    /// batch: a batch carrying the 2,001st action and then a redaction of a
    /// kept one leaves the 2,001st out, and the post cut.
    @Test
    func anActionPastTheBoundCutsThePostAtOnce() async {
        let action = { (seq: Int) in
            """
            {"type":"com.spiral.app.action","event_id":"$a\(seq)","sender":"@a:spiral.md","origin_server_ts":\(seq),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(seq),"op":{"set":{"path":"n","value":\(seq)}}}}
            """
        }
        let bound = SpiralAppStateReader.maxKnownActions
        let room = Self.room(relations: (1...bound).map(action))
        let session = await Self.session(room)
        #expect(session.snapshot.readiness == .ready)

        await session.ingestForTesting([action(bound + 1), """
        {"type":"com.spiral.app.action","event_id":"$a1","sender":"@a:spiral.md","origin_server_ts":1,"content":{},
         "unsigned":{"redacted_because":{"type":"m.room.redaction"}}}
        """])

        #expect(session.snapshot.seq == bound, "the 2,001st is out")
        #expect(session.snapshot.numbers == ["n": bound])
        #expect(session.snapshot.readiness == .partial(missing: []), "and the post is cut")

        let result = await session.apply(.set(path: ["n"], value: .number(0)))
        if case .failure(.tooManyActions) = result { } else {
            Issue.record("a write on a post cut inside one batch was not refused as such: \(result)")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    /// A post that was cut keeps its first actions on every reader, for good,
    /// even once a redaction makes room below the bound: a new action, the
    /// newest, is cut by every reader that holds them all. So nothing is
    /// written on it at all (decided 2026-12-03; the shared Rust crate's
    /// `prepare_write`).
    @Test
    func noWriteOnAPostThatWasCut() async {
        let count = SpiralAppStateReader.maxKnownActions + 10
        let actions = (1...count).map { seq in
            """
            {"type":"com.spiral.app.action","event_id":"$a\(seq)","sender":"@a:spiral.md","origin_server_ts":\(seq),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(seq),"op":{"incr":{"path":"n","by":1}}}}
            """
        }
        let room = Self.room(relations: actions)
        let session = await Self.session(room)
        #expect(session.snapshot.numbers == ["n": SpiralAppStateReader.maxKnownActions])

        // Ten of the kept ones redacted: the reader holds fewer than the bound,
        // and the post is still the one that was cut. That room below the bound
        // is a read the reader wants (the crate's `wants_reading`): the read
        // takes in the ten cut before, and the post stays cut.
        let redactions = (1...10).map { seq in
            """
            {"type":"com.spiral.app.action","event_id":"$a\(seq)","sender":"@a:spiral.md","origin_server_ts":\(seq),"content":{},
             "unsigned":{"redacted_because":{"type":"m.room.redaction"}}}
            """
        }
        room.loadSpiralAppRelationsForReturnValue = .success(redactions + actions.dropFirst(10))
        await session.ingestForTesting(redactions)
        #expect(room.loadSpiralAppRelationsForCallsCount == 2, "the room the redactions made was not read")
        #expect(session.snapshot.numbers == ["n": SpiralAppStateReader.maxKnownActions])
        #expect(session.snapshot.readiness == .partial(missing: []), "cut, and still vouched")

        let result = await session.apply(.increment(path: ["n"], by: 1))

        if case .failure(.tooManyActions) = result { } else {
            Issue.record("a write on a post that was cut was not refused as such: \(result)")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    /// D16: a reader takes more than 50 mentions, or one past 255 bytes, as no
    /// mentions at all, so a write names at most 50 and none past 255 bytes.
    @Test
    func aPingNamesAtMostFiftyPeopleOfAReadableLength() async {
        let long = "@" + String(repeating: "l", count: 300) + ":x"
        // 130 characters, 257 bytes: the bound is in bytes.
        let wide = "@" + String(repeating: "é", count: 127) + ":x"
        let people = (0..<60).map { String(format: "@p%02d:x", $0) }
        let members = (people + [long, wide]).map { RoomMemberProxyMock(with: .init(userID: $0, membership: .join)) } + [.mockMe]
        let room = JoinedRoomProxyMock(.init(members: members))
        room.loadSpiralAppRelationsForReturnValue = .success([])
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReturnValue = .success("$sent")
        room.subscribeToSpiralEventsTypesListenerReturnValue = .failure(.sdkError(SpiralTestError.noSubscription))
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["n"], by: 1), summary: ["notify_users": [long, wide] + people])

        let named = (Self.written(room).first?["m.mentions"] as? [String: Any])?["user_ids"] as? [String]
        #expect(named == Array(people.prefix(50)))
    }

    /// The first open check of W9 § 6.8: a redacted action has no relation left,
    /// so the subscription had no post to hand it to, and on a phone that never
    /// decrypted it, it is an undecryptable `m.room.encrypted`. It used to be
    /// dropped, so the action stayed folded in.
    @Test
    func aRedactionHeardOnTheSubscriptionTakesTheActionOut() async throws {
        let room = Self.room(relations: [Self.action(seq: 1), Self.action(seq: 2), Self.action(seq: 3)])
        let session = await Self.session(room)
        #expect(session.snapshot.numbers == ["n": 3])

        guard let listener = room.subscribeToSpiralEventsTypesListenerReceivedArguments?.listener else {
            Issue.record("the post never subscribed")
            return
        }
        let reverted = deferFulfillment(session.snapshotPublisher) { $0.numbers == ["n": 2] && $0.readiness == .ready }
        listener.onEvents(events: [SpiralObservedEvent(eventId: "$action3", eventType: "m.room.encrypted",
                                                       eventJson: Self.redactedUndecrypted("$action3"),
                                                       timestamp: 3, origin: .sync, isUtd: true)])
        try await reverted.fulfill()
    }

    /// Round 2, H2: `/relations` lists a redacted action no more, but a cache
    /// may still hand a post a copy. A post that mounts after the redaction
    /// went by hears of it from the room's feed all the same.
    @Test
    func aPostThatMountsAfterARedactionStillTakesTheActionOut() async throws {
        let room = Self.room()
        let other = { (seq: Int) in
            """
            {"type":"com.spiral.app.action","event_id":"$other\(seq)","sender":"@a:spiral.md","origin_server_ts":\(seq),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$other"},"seq":\(seq),"op":{"set":{"path":"n","value":\(seq)}}}}
            """
        }
        room.loadSpiralAppRelationsForClosure = { eventID in
            .success(eventID == Self.postEventID ? [Self.action(seq: 1), Self.action(seq: 2), Self.action(seq: 3)] : [other(1)])
        }
        let feed = SpiralAppActionFeed(roomProxy: room)
        let first = SpiralAppPostSession(postEventID: "$other", roomProxy: room, feed: feed)
        await first.start()
        guard let listener = room.subscribeToSpiralEventsTypesListenerReceivedArguments?.listener else {
            Issue.record("the first post never subscribed")
            return
        }
        // The first post's own next action rides in the same delivery, so its
        // arrival says the feed has handled the redaction too.
        let heard = deferFulfillment(first.snapshotPublisher) { $0.numbers == ["n": 2] }
        listener.onEvents(events: [SpiralObservedEvent(eventId: "$action3", eventType: "m.room.encrypted",
                                                       eventJson: Self.redactedUndecrypted("$action3"),
                                                       timestamp: 3, origin: .sync, isUtd: true),
                                   SpiralObservedEvent(eventId: "$other2", eventType: SpiralAppPostSession.actionEventType, eventJson: other(2),
                                                       timestamp: 2, origin: .sync, isUtd: false)])
        try await heard.fulfill()

        let later = SpiralAppPostSession(postEventID: Self.postEventID, roomProxy: room, feed: feed)
        let reverted = deferFulfillment(later.snapshotPublisher) { $0.numbers == ["n": 2] && $0.readiness == .ready }
        await later.start()
        try await reverted.fulfill()
    }

    /// Round 2, H1: a redaction heard before `/relations` answers publishes no
    /// verdict: «not read yet» must not look like «nothing there».
    @Test
    func aRedactionBeforeTheFirstReadLeavesThePostLoading() async {
        let room = Self.room()
        let isReleased = Mutex(false)
        room.loadSpiralAppRelationsForClosure = { _ in
            while !isReleased.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return .success([Self.action(seq: 1), Self.action(seq: 2)])
        }
        let session = SpiralAppPostSession(postEventID: Self.postEventID, roomProxy: room, feed: SpiralAppActionFeed(roomProxy: room))
        let starting = Task { await session.start() }
        await session.ingestForTesting([Self.redactedUndecrypted("$action2"), """
        {"type":"com.spiral.app.action","event_id":"$gone","sender":"@a:spiral.md","origin_server_ts":9,"content":{},
         "unsigned":{"redacted_because":{"type":"m.room.redaction"}}}
        """])

        #expect(session.snapshot.readiness == .loading, "a redaction alone published a verdict")

        isReleased.withLock { $0 = true }
        await starting.value
        #expect(session.snapshot.readiness == .ready)
        #expect(session.snapshot.numbers == ["n": 1])
    }

    private static func redactedUndecrypted(_ eventID: String) -> String {
        """
        {"type":"m.room.encrypted","event_id":"\(eventID)","sender":"@a:spiral.md","origin_server_ts":2,"content":{},
         "unsigned":{"redacted_because":{"type":"m.room.redaction","redacts":"\(eventID)"}}}
        """
    }

    // MARK: - Owned paths

    @Test
    func aWriteIntoSomeoneElsesNamespaceIsRefusedBeforeItIsSent() async {
        // `by.<userId>` is that user's. The fold would drop the action on
        // every phone anyway; refusing here tells the app now.
        let room = Self.room()
        let session = await Self.session(room)

        let result = await session.apply(.set(path: ["by", "@other:spiral.md", "vote"], value: .string("A")))

        if case .failure(.notOwner) = result { } else {
            Issue.record("a write into another user's namespace was sent")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
        #expect(SpiralAppPostError.notOwner.bridgeCode == .rejected)
    }

    /// Both wrong: the summary is read before the write is prepared (P6, the
    /// crate's order and Android's), so the refusal is the summary's on both
    /// apps, not the operation's.
    @Test
    func aWriteWhoseOperationAndSummaryAreBothWrongIsRefusedForItsSummary() async {
        let room = Self.room()
        let session = await Self.session(room)

        let result = await session.apply(operationJSON: #"{"set":{"path":["by","@other:spiral.md","vote"],"value":"A"}}"#,
                                         summaryJSON: "[1]", touched: true)

        if case .failure(.notApplicable) = result { } else {
            Issue.record("refused for its operation, not its summary: \(result)")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    /// Only a wait for the roster, never a rule: a summary naming people at
    /// its top level, nothing else.
    @Test
    func theRosterIsWaitedForOnlyWhenTheSummaryNamesPeopleAtItsTop() {
        #expect(SpiralAppPostSession.namesPeople(#"{"line":"your move","notify":"ping","notify_users":["@b:spiral.md"]}"#))
        #expect(!SpiralAppPostSession.namesPeople(#"{"line":"x","extra":{"notify_users":["@b:spiral.md"]}}"#), "nested only")
        #expect(!SpiralAppPostSession.namesPeople(#"{"line":"\"notify_users\":[\"@b:spiral.md\"]"}"#), "a string holding the text")
        #expect(!SpiralAppPostSession.namesPeople(nil))
    }

    @Test
    func aWriteIntoOnesOwnNamespaceGoesThrough() async {
        let room = Self.room()
        let session = await Self.session(room)

        let result = await session.apply(.set(path: ["by", room.ownUserID, "vote"], value: .string("A")))

        if case .failure = result {
            Issue.record("a write into the sender's own namespace was refused")
        }
        #expect(Self.written(room).count == 1)
    }

    @Test
    func aBatchWithOneForeignMemberIsRefusedWhole() async {
        let room = Self.room()
        let session = await Self.session(room)

        let result = await session.apply(.batch([
            .increment(path: ["count"], by: 1),
            .set(path: ["by", "@other:spiral.md", "vote"], value: .string("A"))
        ]))

        if case .failure(.notOwner) = result { } else {
            Issue.record("a batch carrying a foreign write was sent")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    // MARK: - Time

    @Test
    func theClockIsNeverEarlierThanTheNewestAction() async {
        // A phone whose clock is behind must not make a deadline that has
        // passed look open: the room's newest event is a floor.
        let farFuture: UInt64 = 4_102_444_800_000 // 2100-01-01
        let room = Self.room(relations: ["""
        {"type":"com.spiral.app.action","event_id":"$late","sender":"@a:spiral.md",
         "origin_server_ts":\(farFuture),
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},
                    "seq":1,"op":{"set":{"path":"n","value":1}},"state":{"n":1}}}
        """])
        let session = await Self.session(room)

        let time = await session.answer(method: "time.read", args: Data("null".utf8), activation: SpiralAppActivation())
        #expect(session.timeFloor == farFuture)
        #expect(time == #"{"ok":true,"data":{"now":\#(farFuture),"floor":\#(farFuture)}}"#, "the clock was allowed to run behind the room")
    }

    @Test
    func theClockIsTheWallClockWhenTheRoomIsQuiet() async throws {
        let room = Self.room()
        let session = await Self.session(room)
        let before = UInt64(Date().timeIntervalSince1970 * 1000)

        let reply = await session.answer(method: "time.read", args: Data("null".utf8), activation: SpiralAppActivation())
        let time = try #require((try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])?["data"] as? [String: Any])

        #expect(session.timeFloor == 0)
        #expect(time["floor"] as? UInt64 == 0)
        #expect((time["now"] as? UInt64 ?? 0) >= before)
        #expect((time["now"] as? UInt64 ?? 0) <= before + 5000)
    }

    // MARK: - An app mounts alongside the read

    /// The SDK takes the first answer for a state the host vouched for, so
    /// the empty fold of a read still running would draw an untouched post.
    @Test
    func anAppsFirstReadWaitsForTheVerdictRatherThanAnsweringEmpty() async throws {
        let room = Self.room()
        let isReleased = Mutex(false)
        room.loadSpiralAppRelationsForClosure = { _ in
            while !isReleased.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return .success([Self.action(seq: 4)])
        }
        let session = SpiralAppPostSession(postEventID: Self.postEventID, roomProxy: room, feed: SpiralAppActionFeed(roomProxy: room))
        let starting = Task { await session.start() }

        let reply = Task { await session.answer(method: SpiralAppCapability.stateSharedRead.rawValue, args: Data(), activation: SpiralAppActivation()) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.snapshot.readiness == .loading)

        isReleased.withLock { $0 = true }
        let answer = await reply.value
        await starting.value

        #expect(answer.contains(#""seq":4"#), "the app was answered before the read: \(answer)")
    }

    /// Not `{}`: that is a post nobody touched, and this one may be full.
    @Test
    func aReadThatFailedIsRefusedToTheAppRatherThanAnsweredEmpty() async {
        let room = Self.room()
        room.loadSpiralAppRelationsForReturnValue = .failure(.sdkError(SpiralTestError.noSubscription))
        let session = await Self.session(room)

        let answer = await session.answer(method: SpiralAppCapability.stateSharedRead.rawValue, args: Data(), activation: SpiralAppActivation())

        #expect(answer.contains("unavailable"), "a failed read reached the app as a state: \(answer)")
    }

    /// A kept session is what makes a remount cheap, and the subscription is
    /// what lets it trust what it has.
    @Test
    func aKeptSessionReadsAgainOnlyWhenItHasReasonTo() async {
        let room = Self.room(relations: [Self.action(seq: 1)])
        room.subscribeToSpiralEventsTypesListenerReturnValue = .success(TaskHandleSDKMock())
        var clock: TimeInterval = 100
        let session = SpiralAppPostSession(postEventID: Self.postEventID,
                                           roomProxy: room,
                                           feed: SpiralAppActionFeed(roomProxy: room),
                                           now: { clock })
        await session.start()
        #expect(room.loadSpiralAppRelationsForCallsCount == 1)

        session.readIfStale()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(room.loadSpiralAppRelationsForCallsCount == 1, "a fresh session read everything again")

        clock += 61
        session.readIfStale()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(room.loadSpiralAppRelationsForCallsCount == 2, "the authority was never asked again")
    }

    /// With no subscription nothing has been delivered since the last read.
    @Test
    func aSessionThatCannotHearActionsAlwaysReadsAgain() async {
        let room = Self.room(relations: [Self.action(seq: 1)])
        let session = await Self.session(room)

        session.readIfStale()
        try? await Task.sleep(for: .milliseconds(50))

        #expect(room.loadSpiralAppRelationsForCallsCount == 2)
    }

    /// Heard while asleep, unfolded: a write must still number past it.
    @Test
    func aWriteFromASleepingSessionNumbersPastWhatItHeard() async {
        let room = Self.room(relations: [Self.action(seq: 1)])
        let session = await Self.session(room)
        session.sleep()
        await session.ingestForTesting([Self.action(seq: 2)])

        _ = await session.apply(.increment(path: ["count"], by: 1))

        #expect(Self.written(room).last?["seq"] as? Int == 3, "the write reused a number the room already has")
    }

    /// A post nobody sees is not read for its session's start or for a write from its app on the way out: the row
    /// may have left before the start ran, and a read (or a failed read's retries) would run for nobody.
    @Test
    func aSleepingSessionReadsNothingToStartOrToWrite() async {
        let room = Self.room(relations: [Self.action(seq: 1)])
        let session = SpiralAppPostSession(postEventID: Self.postEventID, roomProxy: room, feed: SpiralAppActionFeed(roomProxy: room))
        session.sleep()

        await session.start()
        #expect(room.loadSpiralAppRelationsForCallsCount == 0, "a post nobody sees was read to start")

        let result = await session.apply(.increment(path: ["count"], by: 1))
        try? await Task.sleep(for: .milliseconds(50))

        #expect(room.loadSpiralAppRelationsForCallsCount == 0, "a post nobody sees was read for a write")
        if case .failure(.stateNotReady) = result { } else {
            Issue.record("a write on a post never read was not refused: \(result)")
        }

        session.wake()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(room.loadSpiralAppRelationsForCallsCount == 1, "seen again, the post was not read")
    }

    /// A read that ended while nobody looked counts for a write from the app on its way out, and for the verdict:
    /// the post is read, whatever was last published.
    @Test
    func aWriteAfterAReadThatEndedAsleepIsAccepted() async {
        let room = Self.room()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let found = [Self.action(seq: 1)]
        room.loadSpiralAppRelationsForClosure = { _ in
            for await _ in gate {
                break
            }
            return .success(found)
        }
        let session = SpiralAppPostSession(postEventID: Self.postEventID, roomProxy: room, feed: SpiralAppActionFeed(roomProxy: room))
        let started = Task { await session.start() }
        for _ in 0..<200 where room.loadSpiralAppRelationsForCallsCount == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        session.sleep()
        open.yield()
        await started.value
        #expect(session.snapshot.readiness == .loading, "a post nobody sees was published")
        #expect(await session.hasReadableState(), "the verdict missed the read that ended while nobody looked")

        let result = await session.apply(.increment(path: ["count"], by: 1))

        if case .failure(let error) = result { Issue.record("the write was refused: \(error)") }
        #expect(Self.written(room).last?["seq"] as? Int == 2)
        #expect(room.loadSpiralAppRelationsForCallsCount == 1)
    }

    /// A stopped session stays asleep: a write from its app, still running, reads nothing.
    @Test
    func aStoppedSessionReadsNothingForAWrite() async {
        let room = Self.room()
        room.loadSpiralAppRelationsForReturnValue = .failure(.sdkError(SpiralTestError.noSubscription))
        let session = await Self.session(room)
        #expect(room.loadSpiralAppRelationsForCallsCount == 1)

        session.stop()
        _ = await session.apply(.increment(path: ["count"], by: 1))
        try? await Task.sleep(for: .milliseconds(50))

        #expect(room.loadSpiralAppRelationsForCallsCount == 1, "a stopped session was read for a write")
    }

    private static func action(seq: Int) -> String {
        """
        {"type":"com.spiral.app.action","event_id":"$action\(seq)","sender":"@a:spiral.md","origin_server_ts":\(seq),
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"\(postEventID)"},
                    "op":{"set":{"path":"n","value":\(seq)}},"seq":\(seq)}}
        """
    }

    // MARK: - Refusing to build on a hole

    @Test
    func nothingIsWrittenOnAStateThatCouldNotBeRead() async {
        // Publishing a full-state snapshot computed from an incomplete read
        // would make every other client adopt the hole.
        let room = JoinedRoomProxyMock(.init())
        room.loadSpiralAppRelationsForReturnValue = .failure(.sdkError(SpiralTestError.noSubscription))
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReturnValue = .success("$sent")
        room.subscribeToSpiralEventsTypesListenerReturnValue = .failure(.sdkError(SpiralTestError.noSubscription))

        let session = await Self.session(room)
        let result = await session.apply(.increment(path: ["count"], by: 1))

        #expect(session.snapshot.readiness == .failed)
        if case .failure(.stateNotReady) = result { } else {
            Issue.record("a write was allowed from a state the reader could not vouch for")
        }
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled == false)
    }

    // MARK: - Catching up is not happening (plan item for 1.0.4)

    /// What the opening read folded is history: pushed marked, so the post
    /// takes it as its base. A live action heard after it is not.
    @Test
    func aReadIsPushedAsCatchingUpAndALiveActionIsNot() async {
        let action = { (seq: Int) in
            """
            {"type":"com.spiral.app.action","event_id":"$a\(seq)","sender":"@b:spiral.md","origin_server_ts":\(seq),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(seq),"op":{"incr":{"path":"n","by":1}}}}
            """
        }
        let room = Self.room(relations: [action(1)])
        let session = await Self.session(room)
        #expect(session.snapshot.catchUp, "the read was not marked as catching up")

        await session.ingestForTesting([action(2)])

        #expect(session.snapshot.seq == 2)
        #expect(!session.snapshot.catchUp, "a live action was marked as catching up")
    }

    /// This phone's own write, shown before the round trip, is live too.
    @Test
    func anOwnWriteIsNotCatchingUp() async {
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["n"], by: 1))

        #expect(!session.snapshot.catchUp)
    }

    /// A re-read that recovers history while this phone's own write is still
    /// on its way: the push is marked, and still carries the write.
    @Test
    func aCatchUpWithAWriteOnItsWayKeepsTheWriteAndTheMark() async throws {
        let action = { (seq: Int) in
            """
            {"type":"com.spiral.app.action","event_id":"$a\(seq)","sender":"@b:spiral.md","origin_server_ts":\(seq),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(seq),"op":{"incr":{"path":"n","by":1}}}}
            """
        }
        let room = Self.room(relations: [action(1), action(3)])
        let session = await Self.session(room)
        #expect(session.snapshot.readiness == .partial(missing: [2]))

        _ = await session.apply(.increment(path: ["mine"], by: 1))
        #expect(!session.snapshot.catchUp)

        // The hole fills on the read the person asks for: history, recovered.
        room.loadSpiralAppRelationsForReturnValue = .success([action(1), action(2), action(3)])
        session.personAsked()
        for _ in 0..<200 where session.snapshot.readiness != .ready {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(session.snapshot.readiness == .ready)
        #expect(session.snapshot.catchUp, "a recovering re-read lost its mark under a pending write")
        #expect(session.snapshot.seq == 4, "the write on its way is not numbered over")
        #expect(session.snapshot.numbers["n"] == 3)
        #expect(session.snapshot.numbers["mine"] == 1, "the write on its way was dropped")
    }
}

// MARK: - The roster wait (1.0.4, the write path's costs)

extension SpiralAppPostSessionTests {
    /// AGENT-PLATFORM (1.0.4, the write path's costs): pinned before a summary
    /// naming nobody was spared its parse. The key is read as JSON reads it,
    /// escapes and spacing included, whatever it holds.
    @Test
    func theRosterWaitReadsTheSummaryAsJSONReadsIt() {
        #expect(SpiralAppPostSession.namesPeople(#"{"line":"x","notify\u005fusers":["@b:spiral.md"]}"#), "an escaped key")
        #expect(SpiralAppPostSession.namesPeople(#"{ "line" : "x" , "notify_users" : [ ] }"#), "spaced, and empty")
        #expect(SpiralAppPostSession.namesPeople(#"{"notify_users":null}"#), "there, whatever it holds")
        #expect(!SpiralAppPostSession.namesPeople(#"{"notify_users_later":["@b:spiral.md"]}"#), "a longer key")
        #expect(!SpiralAppPostSession.namesPeople(#"{"notify_users":["@b:spiral.md"]"#), "not JSON")
        #expect(!SpiralAppPostSession.namesPeople(#"[{"notify_users":["@b:spiral.md"]}]"#), "not an object")
        #expect(!SpiralAppPostSession.namesPeople(#"{"line":"quiet","notify":"badge"}"#), "naming nobody")
        #expect(!SpiralAppPostSession.namesPeople(""))
    }

    /// A write naming people waits for a roster that hasn't loaded and pings
    /// whom it names; one naming nobody never asks the room for its roster.
    @Test
    func onlyAWriteNamingPeopleWaitsForTheRoster() async {
        let room = Self.room()
        let bob = RoomMemberProxyMock.mockBob
        let roster = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([RoomMemberProxyMock.mockMe])
        room.membersPublisher = roster.asCurrentValuePublisher()
        room.updateMembersClosure = {
            roster.send([RoomMemberProxyMock.mockMe, bob])
            return .success(())
        }
        let session = await Self.session(room)
        let asked = room.updateMembersCallsCount

        _ = await session.apply(.increment(path: ["n"], by: 1), summary: ["line": "quiet", "notify": "badge"])
        #expect(room.updateMembersCallsCount == asked, "a write naming nobody doesn't wait for the roster")

        _ = await session.apply(.increment(path: ["n"], by: 1), summary: ["line": "your move", "notify": "ping", "notify_users": [bob.userID]])
        #expect(room.updateMembersCallsCount == asked + 1)

        let written = Self.written(room)
        #expect(written.count == 2)
        #expect(written.first?["m.mentions"] == nil)
        #expect((written.last?["m.mentions"] as? [String: Any])?["user_ids"] as? [String] == [bob.userID])
    }

    /// A key written with escapes is `notify_users` to Rust too: the roster is
    /// waited for, and whom it names is pinged.
    @Test
    func aSummaryNamingPeopleUnderAnEscapedKeyStillPings() async {
        let room = Self.room()
        let bob = RoomMemberProxyMock.mockBob
        let roster = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([RoomMemberProxyMock.mockMe])
        room.membersPublisher = roster.asCurrentValuePublisher()
        room.updateMembersClosure = {
            roster.send([RoomMemberProxyMock.mockMe, bob])
            return .success(())
        }
        let session = await Self.session(room)

        let result = await session.apply(operationJSON: SpiralAppTestOperation.increment(path: ["n"], by: 1).json,
                                         summaryJSON: #"{"line":"your move","notify":"ping","notify\u005fusers":["\#(bob.userID)"]}"#,
                                         touched: true)

        if case .failure(let error) = result {
            Issue.record("refused: \(error)")
        }
        #expect((Self.written(room).first?["m.mentions"] as? [String: Any])?["user_ids"] as? [String] == [bob.userID])
    }
}
