//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 5.16): one subscription, and each
// post hearing only itself.
//
// Both properties are invisible from a session: it cannot tell whether it is
// the only subscriber, nor whether the actions it was handed were filtered for
// it or merely happened to match. So they are asserted here.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralAppActionFeedTests {
    @Test
    func manyPostsOpenOneSubscription() async {
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        for index in 0..<4 {
            _ = await feed.listen(toPost: "$post\(index)") { _ in }
        }

        #expect(room.subscribeToSpiralEventsTypesListenerCallsCount == 1)
        #expect(feed.listenedPostCount == 4)
    }

    @Test
    func theRoomIsNotSubscribedUntilSomeoneListens() async {
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        #expect(feed.isSubscribed == false)
        _ = await feed.listen(toPost: "$post") { _ in }
        #expect(feed.isSubscribed == true)
    }

    @Test
    func theLastListenerToLeaveClosesTheSubscription() async {
        // A room nobody is watching should cost nothing — otherwise every room
        // ever opened keeps a live handle for the session's lifetime.
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        let first = await feed.listen(toPost: "$a") { _ in }
        let second = await feed.listen(toPost: "$b") { _ in }

        feed.stopListening(first)
        #expect(feed.isSubscribed == true, "closed while someone was still listening")

        feed.stopListening(second)
        #expect(feed.isSubscribed == false)
    }

    @Test
    func anActionReachesOnlyThePostItNames() async {
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        var mine: [SpiralObservedEvent] = []
        var theirs: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$mine") { mine += $0 }
        _ = await feed.listen(toPost: "$theirs") { theirs += $0 }

        await Self.deliver([Self.action(on: "$mine", seq: 1),
                            Self.action(on: "$theirs", seq: 1),
                            Self.action(on: "$mine", seq: 2)],
                           to: room)

        #expect(mine.count == 2)
        #expect(theirs.count == 1)
    }

    @Test
    func anActionForAPostNobodyIsWatchingIsDropped() async {
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        var mine: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$mine") { mine += $0 }

        await Self.deliver([Self.action(on: "$somewhere-else", seq: 1)], to: room)

        #expect(mine.isEmpty)
    }

    @Test
    func aStoppedListenerHearsNothingMore() async {
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        var heard: [SpiralObservedEvent] = []
        let token = await feed.listen(toPost: "$mine") { heard += $0 }
        feed.stopListening(token)

        await Self.deliver([Self.action(on: "$mine", seq: 1)], to: room)

        #expect(heard.isEmpty)
    }

    // MARK: - Redactions (W9 § 6.8, the first open check)

    @Test
    func theFeedListensForEncryptedEventsToo() async {
        // A redacted action in an encrypted room is an `m.room.encrypted` with
        // no content: listening for the action type alone, nobody heard it.
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        _ = await feed.listen(toPost: "$post") { _ in }

        #expect(room.subscribeToSpiralEventsTypesListenerReceivedArguments?.types.contains(SpiralAppPostSession.actionEventType) == true)
        #expect(room.subscribeToSpiralEventsTypesListenerReceivedArguments?.types.contains("m.room.encrypted") == true)
    }

    @Test
    func aRedactedActionReachesEveryPost() async {
        // Its relation went with its content, so it can't name its post; each
        // post counts it, which can only make a post more forgiving of a hole.
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        var mine: [SpiralObservedEvent] = []
        var theirs: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$mine") { mine += $0 }
        _ = await feed.listen(toPost: "$theirs") { theirs += $0 }

        await Self.deliver([Self.redacted(type: SpiralAppPostSession.actionEventType, id: "$gone1"),
                            Self.redacted(type: "m.room.encrypted", id: "$gone2", isUtd: true)],
                           to: room)

        #expect(mine.map(\.eventId) == ["$gone1", "$gone2"])
        #expect(theirs.map(\.eventId) == ["$gone1", "$gone2"])
    }

    @Test
    func aRedactionOfAnActionHeardHereGoesOnlyToItsPost() async {
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        var mine: [SpiralObservedEvent] = []
        var theirs: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$mine") { mine += $0 }
        _ = await feed.listen(toPost: "$theirs") { theirs += $0 }

        let action = Self.action(on: "$mine", seq: 1)
        await Self.deliver([action], to: room)
        await Self.deliver([Self.redacted(type: "m.room.encrypted", id: action.eventId, isUtd: true)], to: room)

        #expect(mine.map(\.eventId) == [action.eventId, action.eventId])
        #expect(theirs.isEmpty, "a post that never had the action heard of its redaction")
    }

    @Test
    func aRedactionStillTypedAsAnActionGoesToEveryPostWhateverRoutedIt() async {
        // Counted for every post, as the shared Rust fold counts it, so the
        // answer doesn't depend on which post was mounted when its action came
        // by: A, B, and C mounted later all hear it the same way.
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        var a: [SpiralObservedEvent] = []
        var b: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$a") { a += $0 }
        _ = await feed.listen(toPost: "$b") { b += $0 }

        let action = Self.action(on: "$b", seq: 1)
        await Self.deliver([action], to: room)
        await Self.deliver([Self.redacted(type: SpiralAppPostSession.actionEventType, id: action.eventId)], to: room)

        var c: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$c") { c += $0 }

        #expect(a.map(\.eventId) == [action.eventId])
        #expect(b.map(\.eventId) == [action.eventId, action.eventId])
        #expect(c.map(\.eventId) == [action.eventId])
    }

    @Test
    func aFullFeedForgetsAnUndecryptedRedactionBeforeAnAction() async {
        // A redacted `m.room.encrypted` counts only for a post that knows it;
        // one still typed as an action counts everywhere, so it is kept longer.
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)
        _ = await feed.listen(toPost: "$first") { _ in }

        let kept = 2000 // `SpiralAppActionFeed`'s bound
        let encrypted = (0...kept).map { Self.redacted(type: "m.room.encrypted", id: "$enc\($0)", isUtd: true) }
        await Self.deliver([Self.redacted(type: SpiralAppPostSession.actionEventType, id: "$action")] + encrypted, to: room)

        var later: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$later") { later += $0 }

        #expect(later.count == kept)
        #expect(later.first?.eventId == "$action", "the action-typed redaction was forgotten first")
        #expect(!later.contains { $0.eventId == "$enc0" } && !later.contains { $0.eventId == "$enc1" })
        #expect(later.last?.eventId == "$enc\(kept)")
    }

    @Test
    func aPostThatMountsLaterHearsTheRoomsRedactions() async {
        // `/relations` no longer lists a redacted action, so a post that mounts
        // after the redaction went by would never hear of it.
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)
        _ = await feed.listen(toPost: "$first") { _ in }
        await Self.deliver([Self.redacted(type: "m.room.encrypted", id: "$gone", isUtd: true),
                            Self.redacted(type: SpiralAppPostSession.actionEventType, id: "$gone2")],
                           to: room)

        var later: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$later") { later += $0 }

        #expect(later.map(\.eventId) == ["$gone", "$gone2"])
    }

    /// The shared crate reads a redaction by its type, `event_id` and
    /// `unsigned.redacted_because`, not by the numbers left in it
    /// (`spiralRedaction`), and every post's reader counts it so on iOS and
    /// Android alike. iOS's own fold refused one against the number rule; the
    /// crate's rule stands (the operator, 2026-12-07).
    @Test
    func aRedactionAgainstTheNumberRuleIsReadAsTheCrateReadsIt() async {
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        var mine: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$mine") { mine += $0 }

        let json = """
        {"type":"com.spiral.app.action","event_id":"$forged","sender":"@a:spiral.md","origin_server_ts":1,"content":{"x":0.5},
         "unsigned":{"redacted_because":{"type":"m.room.redaction"}}}
        """
        await Self.deliver([SpiralObservedEvent(eventId: "$forged", eventType: SpiralAppPostSession.actionEventType, eventJson: json,
                                                timestamp: 1, origin: .sync, isUtd: false)],
                           to: room)

        #expect(mine.map(\.eventId) == ["$forged"], "a redaction still typed as an action reaches every post")
    }

    @Test
    func anUndecryptedEventThatIsNotRedactedReachesNoPost() async {
        let room = Self.room()
        let feed = SpiralAppActionFeed(roomProxy: room)

        var mine: [SpiralObservedEvent] = []
        _ = await feed.listen(toPost: "$mine") { mine += $0 }

        let json = """
        {"type":"m.room.encrypted","event_id":"$utd","sender":"@a:spiral.md","origin_server_ts":1,
         "content":{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AAAA",
                    "m.relates_to":{"rel_type":"m.reference","event_id":"$mine"}}}
        """
        await Self.deliver([SpiralObservedEvent(eventId: "$utd", eventType: "m.room.encrypted", eventJson: json,
                                                timestamp: 1, origin: .sync, isUtd: true)],
                           to: room)

        #expect(mine.isEmpty)
    }

    // MARK: - Reading the envelope (the shared crate's `spiralActionPostId`, I2 on iOS)

    @Test
    func theEnvelopeNamesThePostAnActionBelongsTo() {
        let json = Self.actionJSON(on: "$post", seq: 7)
        #expect(spiralActionPostId(rawEvent: json) == "$post")
    }

    @Test
    func somethingThatIsNotAReferenceNamesNoPost() {
        // A thread reply carries `m.relates_to` too. Routing on the presence of
        // the key alone would hand app state to a post that never asked.
        let json = """
        {"type":"com.spiral.app.action","event_id":"$a","sender":"@a:s.md","origin_server_ts":1,
         "content":{"m.relates_to":{"rel_type":"m.thread","event_id":"$post"}}}
        """
        #expect(spiralActionPostId(rawEvent: json) == nil)
    }

    @Test
    func anEventOfAnotherTypeNamesNoPost() {
        let json = """
        {"type":"m.room.message","event_id":"$a","sender":"@a:s.md","origin_server_ts":1,
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"}}}
        """
        #expect(spiralActionPostId(rawEvent: json) == nil)
    }

    // MARK: - Helpers

    private static func room() -> JoinedRoomProxyMock {
        let room = JoinedRoomProxyMock(.init(id: "!room:spiral.md"))
        room.loadSpiralAppRelationsForReturnValue = .success([])
        room.subscribeToSpiralEventsTypesListenerReturnValue = .failure(.sdkError(FeedTestError.noHandle))
        return room
    }

    /// Hand a batch to whatever listener the feed registered with the room.
    ///
    /// `SDKListener.onMainActor` delivers through an `AsyncStream` consumed by a
    /// task, so the caller has to give that task its turn before looking.
    private static func deliver(_ events: [SpiralObservedEvent], to room: JoinedRoomProxyMock) async {
        guard let listener = room.subscribeToSpiralEventsTypesListenerReceivedArguments?.listener else {
            Issue.record("the feed never subscribed")
            return
        }
        listener.onEvents(events: events)
        try? await Task.sleep(for: .milliseconds(50))
    }

    private static func action(on postEventID: String, seq: Int) -> SpiralObservedEvent {
        SpiralObservedEvent(eventId: "$action-\(postEventID)-\(seq)",
                            eventType: SpiralAppPostSession.actionEventType,
                            eventJson: actionJSON(on: postEventID, seq: seq),
                            timestamp: 1,
                            origin: .sync,
                            isUtd: false)
    }

    private static func redacted(type: String, id: String, isUtd: Bool = false) -> SpiralObservedEvent {
        let json = """
        {"type":"\(type)","event_id":"\(id)","sender":"@a:spiral.md","origin_server_ts":1,"content":{},
         "unsigned":{"redacted_because":{"type":"m.room.redaction","redacts":"\(id)"}}}
        """
        return SpiralObservedEvent(eventId: id, eventType: type, eventJson: json, timestamp: 1, origin: .sync, isUtd: isUtd)
    }

    private static func actionJSON(on postEventID: String, seq: Int) -> String {
        """
        {"type":"com.spiral.app.action","event_id":"$action\(seq)","sender":"@a:spiral.md",
         "origin_server_ts":1,
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"\(postEventID)"},
                    "seq":\(seq),"state":{"count":\(seq)}}}
        """
    }

    private enum FeedTestError: Error {
        case noHandle
    }
}
