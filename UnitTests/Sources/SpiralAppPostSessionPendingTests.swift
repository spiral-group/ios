//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane BW review): a post's write on its way leaves only
// when its own event, by id, is back on any read or redacted, kept by the fold
// or not. Never by its `seq`: a redacted action spends none, so the crate gives
// the same number out again.
//
// AGENT-PLATFORM (1.0.4, lane CD; operator 2026-12-06, «Повтор, інакше
// підказка»): what becomes of a write that lost its `seq` is the crate's
// (`settleOwnWrite`, W9 `own_write`): sent again once, or the person told their
// move didn't count; the lost event is redacted either way.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
@Suite
struct SpiralAppPostSessionPendingTests {
    private static let postEventID = "$post"

    private static func room(relations: [String] = []) -> JoinedRoomProxyMock {
        let room = JoinedRoomProxyMock(.init())
        room.loadSpiralAppRelationsForReturnValue = .success(relations)
        room.subscribeToSpiralEventsTypesListenerReturnValue = .failure(.sdkError(PendingTestError.noSubscription))
        return room
    }

    private enum PendingTestError: Error { case noSubscription }

    private static func session(_ room: JoinedRoomProxyMock) async -> SpiralAppPostSession {
        let session = SpiralAppPostSession(postEventID: postEventID,
                                           roomProxy: room,
                                           feed: SpiralAppActionFeed(roomProxy: room))
        await session.start()
        return session
    }

    /// The `content` of every action the session wrote, parsed.
    private static func written(_ room: JoinedRoomProxyMock) -> [[String: Any]] {
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations.compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.content.utf8)) as? [String: Any]
        }
    }

    /// Sends answer `$mine1`, `$mine2`… in turn.
    private static func numberingSends(_ room: JoinedRoomProxyMock) {
        var sent = 0
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            sent += 1
            return .success("$mine\(sent)")
        }
    }

    private static func ownAction(_ eventID: String, seq: Int, by sender: String, path: String = "count", incr: Int = 1) -> String {
        action(eventID, seq: seq, by: sender, op: #"{"incr":{"path":"\#(path)","by":\#(incr)}}"#)
    }

    private static func action(_ eventID: String, seq: Int, by sender: String, op: String, ts: Int? = nil) -> String {
        """
        {"type":"com.spiral.app.action","event_id":"\(eventID)","sender":"\(sender)","origin_server_ts":\(ts ?? seq),
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"\(postEventID)"},"seq":\(seq),"op":\(op)}}
        """
    }

    /// Waits a little for what a session does on its own task: a resend, a redaction.
    private static func eventually(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func redacted(_ eventID: String, by sender: String) -> String {
        """
        {"type":"com.spiral.app.action","event_id":"\(eventID)","sender":"\(sender)","origin_server_ts":1,"content":{},
         "unsigned":{"redacted_because":{"type":"m.room.redaction","redacts":"\(eventID)"}}}
        """
    }

    /// Someone else spent this write's `seq` first: the crate's echo leaves it out, and it stays on its way. A
    /// redaction then frees the `seq`, and the write is echoed again: nothing took it off by its number.
    @Test
    func aWriteWhoseSeqAnotherSpentFirstStaysAndAfterARedactionFreedItIsStillEchoed() async {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1))
        await session.ingestForTesting([Self.ownAction("$theirs", seq: 1, by: "@b:spiral.md", incr: 10)])
        #expect(session.snapshot.numbers == ["count": 10], "the fold keeps the first of a seq")
        #expect(session.pendingWriteCountForTesting == 1)

        await session.ingestForTesting([Self.redacted("$theirs", by: "@b:spiral.md")])

        #expect(session.pendingWriteCountForTesting == 1)
        #expect(session.snapshot.numbers == ["count": 1], "the write is echoed on the freed seq")
    }

    /// The defect: my own action was redacted, which spends no `seq`, so the crate numbers my next write with it
    /// again. That write stays on its way until its own event is back.
    @Test
    func aSeqReusedAfterMyOwnActionWasRedactedKeepsTheNewWriteOnItsWay() async {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)
        let me = room.ownUserID

        _ = await session.apply(.increment(path: ["count"], by: 1))
        await session.ingestForTesting([Self.ownAction("$mine1", seq: 1, by: me)])
        #expect(session.pendingWriteCountForTesting == 0)
        await session.ingestForTesting([Self.redacted("$mine1", by: me)])
        #expect(session.snapshot.numbers.isEmpty)

        _ = await session.apply(.increment(path: ["count"], by: 5))
        #expect(Self.written(room).last?["seq"] as? Int == 1, "the redacted action's seq is given out again")
        await session.ingestForTesting([Self.ownAction("$theirs", seq: 2, by: "@b:spiral.md", path: "other")])

        #expect(session.pendingWriteCountForTesting == 1, "the new write was taken off by its seq")
        #expect(session.snapshot.numbers == ["count": 5, "other": 1])

        await session.ingestForTesting([Self.ownAction("$mine2", seq: 1, by: me, incr: 5)])
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers == ["count": 5, "other": 1])
    }

    /// My own event back on the live feed takes the write off.
    @Test
    func aWriteLeavesWhenItsOwnEventComesBack() async {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1))
        #expect(session.pendingWriteCountForTesting == 1)
        await session.ingestForTesting([Self.ownAction("$mine1", seq: 1, by: room.ownUserID)])

        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers == ["count": 1])
    }

    /// Back only through a re-read of `/relations` (no live feed): it counts as back as well.
    @Test
    func aWriteLeavesWhenItsOwnEventComesBackThroughAReRead() async throws {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1))
        room.loadSpiralAppRelationsForReturnValue = .success([Self.ownAction("$mine1", seq: 1, by: room.ownUserID)])
        session.readIfStale()
        for _ in 0..<100 where session.pendingWriteCountForTesting > 0 {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers == ["count": 1])
    }

    /// Back before the send itself answered: noted while it was under way, so it leaves when the id comes.
    @Test
    func aWriteWhoseEventCameBackBeforeTheSendAnsweredLeaves() async {
        let room = Self.room()
        let session = await Self.session(room)
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { [weak session] _, _, _, _ in
            await session?.ingestForTesting([Self.ownAction("$mine1", seq: 1, by: room.ownUserID)])
            return .success("$mine1")
        }

        _ = await session.apply(.increment(path: ["count"], by: 1))

        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers == ["count": 1])
    }

    /// My own action from my other device, on the same `seq`, is not this write's event: this one stays until its
    /// own comes back. Back, it lost the `seq`; an `incr` means the same on the new state, so it goes again once.
    @Test
    func anOwnActionFromAnotherDeviceOnTheSameSeqDoesNotTakeThisWriteOff() async {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1))
        await session.ingestForTesting([Self.ownAction("$elsewhere", seq: 1, by: room.ownUserID, incr: 3)])
        #expect(session.pendingWriteCountForTesting == 1)

        await session.ingestForTesting([Self.ownAction("$mine1", seq: 1, by: room.ownUserID)])
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2 }
        #expect(Self.written(room).last?["seq"] as? Int == 2, "the lost write was not sent again at the next seq")
        #expect(session.pendingWriteCountForTesting == 1, "the resend is on its way")
        #expect(session.snapshot.numbers == ["count": 4], "the resend is echoed over the first of the seq")

        await session.ingestForTesting([Self.ownAction("$mine2", seq: 2, by: room.ownUserID)])
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers == ["count": 4])
    }

    /// Redacted before it was ever read back: it is on its way no more.
    @Test
    func aWriteRedactedBeforeItCameBackLeaves() async {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1))
        await session.ingestForTesting([Self.redacted("$mine1", by: room.ownUserID)])

        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers.isEmpty)
    }

    /// Back past the bound, which the fold leaves out: back is back, and it leaves.
    @Test
    func aWriteBackPastTheBoundLeaves() async {
        let bound = SpiralAppStateReader.maxKnownActions
        let room = Self.room(relations: (1..<bound).map { Self.ownAction("$a\($0)", seq: $0, by: "@a:spiral.md") })
        Self.numberingSends(room)
        let session = await Self.session(room)

        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1))
        #expect(Self.written(room).last?["seq"] as? Int == bound)
        await session.ingestForTesting([Self.ownAction("$b", seq: bound, by: "@b:spiral.md")])
        await session.ingestForTesting([Self.ownAction("$mine1", seq: bound, by: room.ownUserID)])

        #expect(session.pendingWriteCountForTesting == 0)
        #expect(told == 1, "a write the post cut was not told as not counted")
        await Self.eventually { room.redactLostSpiralWriteReasonCallsCount == 1 }
        #expect(room.redactLostSpiralWriteReasonReceivedInvocations.map(\.eventID) == ["$mine1"])
        #expect(room.redactLostSpiralWriteReasonReceivedArguments?.reason == spiralLostWriteRedactionReason(),
                "under Rust's reason, so every client hides it (Q4)")
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1, "a cut write was sent again")
    }

    // MARK: - A person's own lost write (W9 `own_write`)

    /// A vote, keyed by the voter, that lost its `seq`: sent again once, at the next `seq`, as the crate built it
    /// (marked a resend, no mentions), and the lost event redacted. Nothing is shown.
    @Test
    func aLostVoteIsSentAgainSilentlyAndTheLostEventRedacted() async throws {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)
        let me = room.ownUserID
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.set(path: ["by", me, "vote"], value: .string("lviv")))
        await session.ingestForTesting([Self.action("$theirs", seq: 1, by: "@b:spiral.md",
                                                    op: #"{"set":{"path":["by","@b:spiral.md","vote"],"value":"kyiv"}}"#)])
        await session.ingestForTesting([Self.action("$mine1", seq: 1, by: me, op: #"{"set":{"path":["by","\#(me)","vote"],"value":"lviv"}}"#, ts: 2)])

        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2 && room.redactLostSpiralWriteReasonCallsCount == 1 }
        let resent = try #require(Self.written(room).last)
        #expect(resent["seq"] as? Int == 2)
        #expect(resent["m.mentions"] == nil, "a resend pings nobody")
        #expect(room.redactLostSpiralWriteReasonReceivedInvocations.map(\.eventID) == ["$mine1"])
        #expect(told == 0, "a resend was shown")
        #expect(session.pendingWriteCountForTesting == 1)
        let votes = session.snapshot.object["by"] as? [String: [String: String]]
        #expect(votes?[me]?["vote"] == "lviv", "the resend is not echoed")

        // The resend lands: it counts, and asks nothing more.
        await session.ingestForTesting([Self.action("$mine2", seq: 2, by: me, op: #"{"set":{"path":["by","\#(me)","vote"],"value":"lviv"}}"#, ts: 3)])
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2)
    }

    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): a lost vote whose resend is refused for a security change. Its event was
    /// redacted and the resend never went out, so the move is known not to count: the person is told so, and the room's
    /// banner says why.
    @Test
    func aLostVoteWhoseResendIsRefusedIsToldItDidntCount() async {
        let room = Self.room()
        var sent = 0
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            sent += 1
            return sent == 1 ? .success("$mine1") : .failure(.verifiedUser(.changedIdentity(users: ["@b:spiral.md"])))
        }
        let session = await Self.session(room)
        let me = room.ownUserID
        var told = 0
        var heard: [String] = []
        session.onMoveNotCounted = { told += 1; heard.append("didn't count") }
        var paused: [SpiralMovesPaused] = []
        session.onMovesPaused = { paused.append($0); heard.append("paused") }

        _ = await session.apply(.set(path: ["by", me, "vote"], value: .string("lviv")))
        await session.ingestForTesting([Self.action("$theirs", seq: 1, by: "@b:spiral.md",
                                                    op: #"{"set":{"path":["by","@b:spiral.md","vote"],"value":"kyiv"}}"#)])
        await session.ingestForTesting([Self.action("$mine1", seq: 1, by: me, op: #"{"set":{"path":["by","\#(me)","vote"],"value":"lviv"}}"#, ts: 2)])
        await Self.eventually { sent == 2 && session.pendingWriteCountForTesting == 0 }

        #expect(sent == 2, "the lost vote wasn't sent again")
        #expect(room.redactLostSpiralWriteReasonReceivedInvocations.map(\.eventID) == ["$mine1"])
        #expect(session.pendingWriteCountForTesting == 0, "a refused resend was kept")
        #expect(paused == [.verifiedUser(.changedIdentity(users: ["@b:spiral.md"]))], "the room's banner wasn't told")
        #expect(told == 1, "a vote known not to count wasn't told")
        #expect(heard == ["paused", "didn't count"], "«didn't count» isn't the notice left showing")
    }

    /// The resend goes the crate's way: the lost event is redacted first, then the resend is sent under the crate's
    /// transaction ID, so a try whose answer was lost is one event at the server. The person's own write went under the
    /// prepared write's ID.
    @Test
    func aResendGoesAfterTheRedactionUnderItsOwnTransactionID() async throws {
        let room = Self.room()
        var steps: [String] = []
        var sent = 0
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, transactionID, _, _ in
            sent += 1
            steps.append("send \(transactionID ?? "nil")")
            return .success("$mine\(sent)")
        }
        room.redactLostSpiralWriteReasonClosure = { eventID, _ in
            steps.append("redact \(eventID)")
            return .success(())
        }
        let session = await Self.session(room)
        let me = room.ownUserID

        _ = await session.apply(.set(path: ["by", me, "vote"], value: .string("lviv")))
        await session.ingestForTesting([Self.action("$theirs", seq: 1, by: "@b:spiral.md",
                                                    op: #"{"set":{"path":["by","@b:spiral.md","vote"],"value":"kyiv"}}"#)])
        await session.ingestForTesting([Self.action("$mine1", seq: 1, by: me, op: #"{"set":{"path":["by","\#(me)","vote"],"value":"lviv"}}"#, ts: 2)])
        await Self.eventually { steps.count == 3 }

        try #require(steps.count == 3, "\(steps)")
        let first = try #require(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations.first?.transactionID)
        let resend = try #require(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations.last?.transactionID)
        #expect(first.hasPrefix("spiral-write-"), "the person's write went under no prepared ID: \(first)")
        #expect(resend.hasPrefix("spiral-resend-"), "the resend went under no ID of the crate's: \(resend)")
        #expect(steps == ["send \(first)", "redact $mine1", "send \(resend)"])
    }

    /// A post stopped while its resend was out tells nobody when the resend fails: the post is off the screen.
    @Test
    func aResendThatFailsAfterThePostStoppedTellsNobody() async {
        let room = Self.room()
        var sends = 0
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            sends += 1
            if sends == 1 { return .success("$mine1") }
            try? await Task.sleep(for: .milliseconds(100))
            return .failure(.sdkError(PendingTestError.noSubscription))
        }
        let session = await Self.session(room)
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1))
        await session.ingestForTesting([Self.ownAction("$a", seq: 1, by: "@b:spiral.md")])
        await session.ingestForTesting([Self.ownAction("$mine1", seq: 1, by: room.ownUserID)])
        await Self.eventually { sends == 2 }
        session.stop()
        try? await Task.sleep(for: .milliseconds(250))

        #expect(sends == 2)
        #expect(told == 0, "a stopped post told the person")
    }

    /// A game move sets what everyone shares: on the new state it may overwrite the move that came first, so it is
    /// not sent again. The person is told, once, the lost event is redacted, and they may move again.
    @Test
    func aLostGameMoveIsRefusedAndThePersonTold() async {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)
        let me = room.ownUserID
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.set(path: ["at"], value: .string("e4")))
        await session.ingestForTesting([Self.action("$theirs", seq: 1, by: "@b:spiral.md", op: #"{"set":{"path":"at","value":"d4"}}"#)])
        await session.ingestForTesting([Self.action("$mine1", seq: 1, by: me, op: #"{"set":{"path":"at","value":"e4"}}"#, ts: 2)])

        #expect(told == 1)
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.object["at"] as? String == "d4", "the move that didn't count is still shown")
        await Self.eventually { room.redactLostSpiralWriteReasonCallsCount == 1 }
        #expect(room.redactLostSpiralWriteReasonReceivedInvocations.map(\.eventID) == ["$mine1"])
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1, "a turn was sent again")

        if case .failure = await session.apply(.set(path: ["at"], value: .string("e5"))) {
            Issue.record("the person could not move again")
        }
        #expect(Self.written(room).last?["seq"] as? Int == 2)
    }

    /// A resend that loses too is not sent a third time: the person is told.
    @Test
    func aResendThatLosesAgainIsRefused() async {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)
        let me = room.ownUserID
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1))
        await session.ingestForTesting([Self.ownAction("$a", seq: 1, by: "@b:spiral.md")])
        await session.ingestForTesting([Self.ownAction("$mine1", seq: 1, by: me)])
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2 }
        #expect(Self.written(room).last?["seq"] as? Int == 2)

        await session.ingestForTesting([Self.ownAction("$b", seq: 2, by: "@b:spiral.md")])
        await session.ingestForTesting([Self.action("$mine2", seq: 2, by: me, op: #"{"incr":{"path":"count","by":1}}"#, ts: 3)])

        #expect(told == 1)
        #expect(session.pendingWriteCountForTesting == 0)
        await Self.eventually { room.redactLostSpiralWriteReasonCallsCount == 2 }
        #expect(Set(room.redactLostSpiralWriteReasonReceivedInvocations.map(\.eventID)) == ["$mine1", "$mine2"])
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2, "a write was sent a third time")
    }

    /// A resend whose send fails (the network, or the person declining the unverified-devices sheet) is a move that
    /// didn't count, as a refusal is: told once, the write leaves, the lost event still goes, and nothing is sent a
    /// third time.
    @Test
    func aResendThatCannotBeSentIsAMoveThatDidNotCount() async {
        let room = Self.room()
        var sends = 0
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            sends += 1
            return sends == 1 ? .success("$mine1") : .failure(.sdkError(PendingTestError.noSubscription))
        }
        let session = await Self.session(room)
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1))
        await session.ingestForTesting([Self.ownAction("$a", seq: 1, by: "@b:spiral.md")])
        await session.ingestForTesting([Self.ownAction("$mine1", seq: 1, by: room.ownUserID)])
        await Self.eventually { room.redactLostSpiralWriteReasonCallsCount == 1 }
        try? await Task.sleep(for: .milliseconds(50))

        #expect(told == 1, "a resend that never went out was not told")
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(room.redactLostSpiralWriteReasonReceivedInvocations.map(\.eventID) == ["$mine1"])
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2, "the write was sent a third time")
        #expect(session.snapshot.numbers == ["count": 1])
    }

    /// A lost vote the person changed since, with the newer one still on its way, is superseded: nothing is sent
    /// again and nothing shown, and the lost event is redacted.
    @Test
    func aLostVoteChangedSinceIsDroppedQuietly() async {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)
        let me = room.ownUserID
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.set(path: ["by", me, "vote"], value: .string("lviv")))
        _ = await session.apply(.set(path: ["by", me, "vote"], value: .string("kyiv")))
        await session.ingestForTesting([Self.action("$theirs", seq: 1, by: "@b:spiral.md",
                                                    op: #"{"set":{"path":["by","@b:spiral.md","vote"],"value":"odesa"}}"#)])
        await session.ingestForTesting([Self.action("$mine1", seq: 1, by: me, op: #"{"set":{"path":["by","\#(me)","vote"],"value":"lviv"}}"#, ts: 2)])
        await Self.eventually { room.redactLostSpiralWriteReasonCallsCount == 1 }

        #expect(told == 0, "a superseded write was shown")
        #expect(room.redactLostSpiralWriteReasonReceivedInvocations.map(\.eventID) == ["$mine1"])
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2, "a superseded write was sent again")
        #expect(session.pendingWriteCountForTesting == 1, "the newer vote is still on its way")
    }

    /// The echo is at the highest `seq` on the way: a resend, in its lost write's place, is numbered after a later
    /// write still on its way.
    @Test
    func theEchoIsAtTheResendsSeqWhenALaterWriteIsOnItsWay() async {
        let room = Self.room()
        Self.numberingSends(room)
        let session = await Self.session(room)

        _ = await session.apply(.increment(path: ["count"], by: 1))
        _ = await session.apply(.increment(path: ["count"], by: 1))
        await session.ingestForTesting([Self.ownAction("$a", seq: 1, by: "@b:spiral.md")])
        await session.ingestForTesting([Self.ownAction("$mine1", seq: 1, by: room.ownUserID)])

        #expect(session.pendingWriteCountForTesting == 2)
        #expect(session.snapshot.seq == 3, "the echo took its seq from the write last on the list, not the highest")
    }

    /// A redaction that fails is tried once more, then given up.
    @Test
    func aLostEventIsRedactedAtMostTwice() async {
        let room = Self.room()
        Self.numberingSends(room)
        room.redactLostSpiralWriteReasonReturnValue = .failure(.sdkError(PendingTestError.noSubscription))
        let session = await Self.session(room)

        _ = await session.apply(.set(path: ["at"], value: .string("e4")))
        await session.ingestForTesting([Self.action("$theirs", seq: 1, by: "@b:spiral.md", op: #"{"set":{"path":"at","value":"d4"}}"#)])
        await session.ingestForTesting([Self.action("$mine1", seq: 1, by: room.ownUserID, op: #"{"set":{"path":"at","value":"e4"}}"#, ts: 2)])

        await Self.eventually { room.redactLostSpiralWriteReasonCallsCount >= 2 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(room.redactLostSpiralWriteReasonCallsCount == 2)
    }
}
