//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4): the window hands Rust each timeline event once, reads an item again when the timeline
// replaces it, lets an event go once it leaves, and keeps the timeline's order. A membership the timeline redacted
// live, with no JSON left, is read by the room, once per item (lane CG).
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralToolsTimelineWindowTests {
    private let roomReads = RoomReads()
    private let window: SpiralToolsTimelineWindow

    init() {
        let reads = roomReads
        window = SpiralToolsTimelineWindow(ownUserID: "@me:example.org") { eventID, userID, timestamp in
            reads.read(eventID, userID, timestamp)
        }
    }

    @Test
    func anUnchangedItemIsReadOnce() async {
        let item = Self.message("$a", ts: 10)

        let first = await window.events(of: [item])
        let second = await window.events(of: [item])

        #expect(first.count == 1)
        #expect(first[0] === second[0])
    }

    /// An edit or a redaction comes as a new item under the same event id: it is read again, and the old reading goes.
    @Test
    func anItemReplacedUnderItsEventIDIsReadAgain() async {
        let first = await window.events(of: [Self.message("$a", ts: 10)])

        let replaced = await window.events(of: [Self.message("$a", ts: 20)])

        #expect(replaced.count == 1)
        #expect(replaced[0] !== first[0])
        #expect(replaced[0].originServerTs() == 20)
    }

    /// An event that left the window is let go: the same item back is read afresh.
    @Test
    func anEventThatLeftTheWindowIsLetGo() async {
        let item = Self.message("$a", ts: 10)
        let first = await window.events(of: [item])

        #expect(await window.events(of: [Self.message("$b", ts: 11)]).count == 1)
        let back = await window.events(of: [item])

        #expect(back[0] !== first[0])
    }

    @Test
    func theTimelinesOrderIsKept() async {
        let items = [Self.message("$c", ts: 3), Self.message("$a", ts: 1), Self.message("$b", ts: 2)]

        #expect(await window.events(of: items).map { $0.originServerTs() } == [3, 1, 2])
        #expect(await window.events(of: Array(items.reversed())).map { $0.originServerTs() } == [2, 1, 3])
    }

    /// The same event twice in one window (a timeline glitch) is handed over once.
    @Test
    func anEventIsHandedOverOnce() async {
        let item = Self.message("$a", ts: 1)

        #expect(await window.events(of: [item, item]).count == 1)
    }

    /// A membership redacted live has no JSON: the room reads it, with the item's event id, member and time, and
    /// its answer is the window's event in the item's place.
    @Test
    func aRedactedMembershipIsReadByTheRoom() async {
        let items = [Self.message("$a", ts: 1), Self.redactedMembership("$l", user: "@assistant-a:example.org"), Self.message("$b", ts: 3)]

        let events = await window.events(of: items)

        #expect(roomReads.calls == [RoomReads.Call(eventID: "$l", userID: "@assistant-a:example.org",
                                                   timestamp: Int64(Date.mock.timeIntervalSince1970 * 1000))])
        #expect(events.count == 3)
        #expect(events[1] === roomReads.answers[0])
    }

    /// The room's answer is kept for the item's life in the window; a new item for the event is read again.
    @Test
    func aRedactedMembershipIsReadOncePerItem() async {
        let item = Self.redactedMembership("$l", user: "@assistant-a:example.org")

        let first = await window.events(of: [item])
        let second = await window.events(of: [item])
        let replaced = await window.events(of: [Self.redactedMembership("$l", user: "@assistant-a:example.org")])

        #expect(roomReads.calls.count == 2)
        #expect(first[0] === second[0])
        #expect(replaced[0] !== first[0])
    }

    /// Every membership with no JSON goes to the room, whoever's: the rules decide what it says. Any other item
    /// without JSON (a local echo) waits for the server's.
    @Test
    func everyMembershipWithoutJSONIsReadAndNothingElse() async {
        let items = [Self.redactedMembership("$p", user: "@bob:example.org"), Self.withoutJSON("$e")]

        let events = await window.events(of: items)

        #expect(roomReads.calls.map(\.userID) == ["@bob:example.org"])
        #expect(events.count == 1)
    }

    /// Two windows in flight with the same redacted membership share one room read: the second call finds the
    /// first one's reading, though the room hasn't answered yet, and both get the same answer.
    @Test
    func overlappingCallsShareOneRoomRead() async throws {
        let held = HeldRoomReads(ownUserID: "@me:example.org")
        let window = SpiralToolsTimelineWindow(ownUserID: "@me:example.org") { await held.read($0, $1, $2) }
        let item = Self.redactedMembership("$l", user: "@assistant-a:example.org")

        let first = Task { await window.events(of: [item]) }
        let second = Task { await window.events(of: [item]) }
        try await held.waitUntilRead()
        try await Task.sleep(for: .milliseconds(100))
        #expect(held.readCount == 1)

        held.release()
        let firstEvents = await first.value
        let secondEvents = await second.value

        #expect(held.readCount == 1)
        #expect(firstEvents.count == 1)
        #expect(firstEvents[0] === secondEvents[0])
    }

    /// The room's store couldn't be read (SDK spiral.23): the membership is unsettled in this window, never «no
    /// membership», and it isn't kept, so the next window asks the room again; its answer is then kept.
    @Test
    func aRedactedMembershipTheStoreCantReadIsAskedAgainNextTime() async {
        let leave = #"{"type":"m.room.member","state_key":"@assistant-a:example.org","sender":"@assistant-a:example.org","#
            + #""event_id":"$l","origin_server_ts":1,"content":{"membership":"leave"}}"#
        let reads = FailingRoomReads(failures: 1, ownUserID: "@me:example.org", memberState: ["@assistant-a:example.org": leave])
        let window = SpiralToolsTimelineWindow(ownUserID: "@me:example.org") { reads.read($0, $1, $2) }
        let item = Self.redactedMembership("$l", user: "@assistant-a:example.org")

        let failed = await window.events(of: [item])
        let unsettled = spiralToolsRedactedMembershipEvent(eventId: "$l", userId: "@assistant-a:example.org",
                                                           originServerTsMs: Int64(Date.mock.timeIntervalSince1970 * 1000),
                                                           memberStateJson: nil, ownUserId: "@me:example.org")
        #expect(reads.readCount == 1)
        #expect(failed.count == 1)
        #expect(Self.banner(armedThen: failed[0]) == Self.banner(armedThen: unsettled), "the window's unsettled membership")

        let answered = await window.events(of: [item])
        let kept = await window.events(of: [item])

        #expect(reads.readCount == 2, "asked again after the failure, then kept")
        #expect(answered[0] === kept[0])
        #expect(Self.banner(armedThen: answered[0]).isEmpty, "the leave the store then gives takes the tools out")
    }

    /// The banner's ids when the agent armed a tool and `event` came after.
    private static func banner(armedThen event: SpiralToolsTimelineEvent) -> [String] {
        let armed = #"{"type":"com.spiral.tools","state_key":"@assistant-a:example.org","sender":"@assistant-a:example.org","#
            + #""event_id":"$t","origin_server_ts":0,"content":{"by":"@me:example.org","at":0,"tools":[{"tool_id":"t1","tool":"simplify"}]}}"#
        return spiralToolsBanner(events: [spiralToolsTimelineEvent(rawJson: armed, ownUserId: "@me:example.org"), event], seed: [], seedAtMs: 0)
            .map(\.id)
    }

    private static func message(_ eventID: String, ts: Int) -> TimelineItemProxy {
        let json = #"{"type":"m.room.message","event_id":"\#(eventID)","sender":"@bob:example.org","origin_server_ts":\#(ts),"content":{"msgtype":"m.text","body":"hi"}}"#
        return .event(.init(item: EventTimelineItem(configuration: .init(eventID: eventID, originalJSON: json)), uniqueID: .init(eventID)))
    }

    private static func redactedMembership(_ eventID: String, user: String) -> TimelineItemProxy {
        let content = TimelineItemContent.roomMembership(userId: user, userDisplayName: nil, change: nil, reason: nil)
        return .event(.init(item: EventTimelineItem(configuration: .init(eventID: eventID, content: content)), uniqueID: .init(eventID)))
    }

    private static func withoutJSON(_ eventID: String) -> TimelineItemProxy {
        .event(.init(item: EventTimelineItem(configuration: .init(eventID: eventID)), uniqueID: .init(eventID)))
    }
}

/// The room's reads of redacted memberships, each answered with a fresh event read from that membership alone.
private nonisolated final class RoomReads: @unchecked Sendable {
    struct Call: Equatable {
        let eventID: String
        let userID: String
        let timestamp: Int64
    }

    private let lock = NSLock()
    private var recorded: [(Call, SpiralToolsTimelineEvent)] = []

    var calls: [Call] {
        lock.withLock { recorded.map(\.0) }
    }

    var answers: [SpiralToolsTimelineEvent] {
        lock.withLock { recorded.map(\.1) }
    }

    func read(_ eventID: String, _ userID: String, _ timestamp: Int64) -> Result<SpiralToolsTimelineEvent, SpiralToolsRedactedMembershipError> {
        let answer = spiralToolsRedactedMembershipEvent(eventId: eventID, userId: userID, originServerTsMs: timestamp,
                                                        memberStateJson: nil, ownUserId: "@me:example.org")
        lock.withLock { recorded.append((Call(eventID: eventID, userID: userID, timestamp: timestamp), answer)) }
        return .success(answer)
    }
}

/// The room's reads of redacted memberships, held until the test releases them, so a test can overlap calls with a
/// read in flight. `memberState`: a user's member state event, as JSON, each read answers with.
nonisolated final class HeldRoomReads: @unchecked Sendable {
    private let ownUserID: String
    private let memberState: [String: String]
    private let lock = NSLock()
    private var reads = 0
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(ownUserID: String, memberState: [String: String] = [:]) {
        self.ownUserID = ownUserID
        self.memberState = memberState
    }

    var readCount: Int {
        lock.withLock { reads }
    }

    func read(_ eventID: String, _ userID: String, _ timestamp: Int64) async -> Result<SpiralToolsTimelineEvent, SpiralToolsRedactedMembershipError> {
        await withCheckedContinuation { continuation in
            let goOn = lock.withLock {
                reads += 1
                if released { return true }
                waiting.append(continuation)
                return false
            }
            if goOn { continuation.resume() }
        }
        return .success(spiralToolsRedactedMembershipEvent(eventId: eventID, userId: userID, originServerTsMs: timestamp,
                                                           memberStateJson: memberState[userID], ownUserId: ownUserID))
    }

    /// Answers every read waiting and every read to come.
    func release() {
        let held = lock.withLock {
            released = true
            defer { waiting = [] }
            return waiting
        }
        held.forEach { $0.resume() }
    }

    func waitUntilRead(timeout: Duration = .seconds(3)) async throws {
        let deadline = ContinuousClock.now + timeout
        while readCount == 0 {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for the room read")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// The room's reads of redacted memberships: the first `failures` fail as a store that can't be read, the rest answer
/// with `memberState`'s state event of the user.
nonisolated final class FailingRoomReads: @unchecked Sendable {
    private let ownUserID: String
    private let memberState: [String: String]
    private let lock = NSLock()
    private var failuresLeft: Int
    private var reads = 0

    init(failures: Int, ownUserID: String, memberState: [String: String]) {
        failuresLeft = failures
        self.ownUserID = ownUserID
        self.memberState = memberState
    }

    var readCount: Int {
        lock.withLock { reads }
    }

    func read(_ eventID: String, _ userID: String, _ timestamp: Int64) -> Result<SpiralToolsTimelineEvent, SpiralToolsRedactedMembershipError> {
        let fails = lock.withLock {
            reads += 1
            defer { failuresLeft -= 1 }
            return failuresLeft > 0
        }
        if fails {
            return .failure(.StoreUnavailable(reason: "store busy"))
        }
        return .success(spiralToolsRedactedMembershipEvent(eventId: eventID, userId: userID, originServerTsMs: timestamp,
                                                           memberStateJson: memberState[userID], ownUserId: ownUserID))
    }
}
