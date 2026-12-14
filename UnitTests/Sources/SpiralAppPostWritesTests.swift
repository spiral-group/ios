//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, SDK spiral.25; agreed with Android 2026-12-09): a
// post's writes on the way are the post's in its room, for the person's
// session: shared by every live session of the post (a room, a thread and the
// pinned list each keep their own), inherited by the next one, and a write that
// may have reached the server (`RawSendError::MaybeSent`) is answered as sent
// and sent again under the same transaction id until it lands.
// AGENT-PLATFORM (1.0.4, SDK spiral.28; docs DESIGNS/posts-moves-simplified.md): a
// write refused for a security change is let go, answered `rejected`, never sent
// again, and the room shows its line; nobody is asked about the move.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
@Suite
struct SpiralAppPostWritesTests {
    private static let postEventID = "$post"

    private enum WritesTestError: Error { case noSubscription, failed }

    private static func room(membership: Membership = .joined) -> JoinedRoomProxyMock {
        let room = JoinedRoomProxyMock(.init(id: "!room:spiral.md", membership: membership))
        room.loadSpiralAppRelationsForReturnValue = .success([])
        room.subscribeToSpiralEventsTypesListenerReturnValue = .failure(.sdkError(WritesTestError.noSubscription))
        return room
    }

    /// What the owner was made with, and what it waited before each resend.
    final class Clock {
        var waits: [TimeInterval] = []
        /// While set, a resend's wait doesn't end.
        var holding = false
        var postIsGone = false
        /// Told each wait as it starts.
        var onWait: ((TimeInterval) -> Void)?
    }

    private static func owners(_ clock: Clock) -> SpiralAppPostWriteOwners {
        SpiralAppPostWriteOwners { postEventID, room in
            SpiralAppPostWrites(postEventID: postEventID, roomProxy: room,
                                wait: { seconds in
                                    clock.waits.append(seconds)
                                    clock.onWait?(seconds)
                                    while clock.holding, !Task.isCancelled {
                                        try? await Task.sleep(for: .milliseconds(1))
                                    }
                                },
                                isPostGone: { _, _ in clock.postIsGone })
        }
    }

    private static let refused = RoomProxyError.verifiedUser(.changedIdentity(users: ["@alice:matrix.org"]))

    /// - Parameter told: set as the session's `onMoveNotCounted` at once, as the registry does.
    private static func session(_ room: JoinedRoomProxyMock, owners: SpiralAppPostWriteOwners,
                                told: (() -> Void)? = nil) async -> SpiralAppPostSession {
        let session = SpiralAppPostSession(postEventID: postEventID, roomProxy: room, feed: SpiralAppActionFeed(roomProxy: room),
                                           pending: owners.owner(of: postEventID, in: room))
        session.onMoveNotCounted = told
        await session.start()
        return session
    }

    /// Sends answer in turn as `answers` says; past its end, `$mine<n>`.
    private static func sends(_ room: JoinedRoomProxyMock, _ answers: [Result<String, RoomProxyError>]) {
        var sent = 0
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            sent += 1
            return sent <= answers.count ? answers[sent - 1] : .success("$mine\(sent)")
        }
    }

    /// - Parameter transactionID: the transaction id it went under, as the server shows it to the device that sent it.
    /// - Parameter ts: its `origin_server_ts`, the seq when nil.
    private static func ownAction(_ eventID: String, seq: Int, by sender: String, transactionID: String? = nil, ts: Int? = nil) -> String {
        let unsigned = transactionID.map { #","unsigned":{"transaction_id":"\#($0)"}"# } ?? ""
        return """
        {"type":"com.spiral.app.action","event_id":"\(eventID)","sender":"\(sender)","origin_server_ts":\(ts ?? seq)\(unsigned),
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"\(postEventID)"},"seq":\(seq),"op":{"incr":{"path":"count","by":1}}}}
        """
    }

    /// The transaction id the `n`th send (from 1) went under.
    private static func transactionID(_ room: JoinedRoomProxyMock, _ n: Int = 1) -> String {
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations[n - 1].transactionID
    }

    private static func eventually(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func settle() async {
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: - `MaybeSent`

    /// A write that may have reached the server is answered as sent, kept and echoed, and sent again under the SAME
    /// transaction id, with no start (no shell waits on it), until it lands; its event back takes it off.
    @Test
    func aWriteThatMayHaveBeenSentIsAnsweredAsSentAndSentAgainUnderItsID() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent), .failure(.spiralMaybeSent)])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        let result = await session.apply(.increment(path: ["count"], by: 1), touched: true)

        guard case .success = result else {
            Issue.record("a write that may have been sent must answer the post as sent: \(result)")
            return
        }
        #expect(session.pendingWriteCountForTesting == 1)
        #expect(session.snapshot.numbers == ["count": 1], "the write that may have been sent isn't echoed")

        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 3 }
        let tries = room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations
        #expect(tries.count == 3)
        #expect(Set(tries.map(\.transactionID)).count == 1, "a resend went under another transaction id")
        #expect(tries.first?.start != nil, "the first send carried no start")
        #expect(tries.dropFirst().allSatisfy { $0.start == nil }, "a resend carried a start")
        #expect(tries.first?.mayHaveSent == false, "the first send said it may have been sent")
        #expect(tries.dropFirst().allSatisfy { $0.mayHaveSent }, "a resend of a write that may have been sent didn't say so")
        #expect(clock.waits == [SpiralAppPostWrites.firstResendDelay, SpiralAppPostWrites.firstResendDelay * 2])
        #expect(told == 0)

        await session.ingestForTesting([Self.ownAction("$mine3", seq: 1, by: room.ownUserID)])
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers == ["count": 1])
    }

    /// A resend that fails for good takes the write back with the «move didn't count» line.
    @Test
    func aResendThatFailsForGoodTakesTheWriteBackWithTheLine() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent), .failure(.sdkError(WritesTestError.failed))])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.eventually { told > 0 }

        #expect(told == 1)
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers.isEmpty, "a write taken back is still echoed")
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2)
    }

    /// The resend stops, with the write taken back and no line, when the room is left or the post is gone.
    @Test(arguments: ["roomLeft", "postGone"])
    func theResendStopsWhenTheRoomIsLeftOrThePostIsGone(_ why: String) async {
        let clock = Clock()
        clock.postIsGone = why == "postGone"
        let room = Self.room(membership: why == "roomLeft" ? .left : .joined)
        Self.sends(room, [.failure(.spiralMaybeSent)])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.eventually { session.pendingWriteCountForTesting == 0 }
        await Self.settle()

        #expect(session.pendingWriteCountForTesting == 0)
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1, "a write was sent again after \(why)")
        #expect(told == 0)
    }

    /// Signing out stops the resend and forgets the person's writes.
    @Test
    func signingOutStopsTheResend() async {
        let clock = Clock()
        clock.holding = true
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent)])
        let owners = Self.owners(clock)
        let session = await Self.session(room, owners: owners)

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.eventually { !clock.waits.isEmpty }
        owners.signedOut(userID: room.ownUserID)
        clock.holding = false
        await Self.settle()

        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1, "a write was sent again after signing out")
        #expect(owners.countForTesting == 0)
    }

    /// A failure to read the post's event (a transient failure to get it) is not «the post is gone».
    @Test
    func aFailureToReadThePostIsNotGone() async {
        let room = Self.room()
        room.loadOrFetchEventDetailsForReturnValue = .failure(.sdkError(WritesTestError.failed))

        #expect(await SpiralAppPostWrites.postEventIsRedacted(room, Self.postEventID) == false)
    }

    /// Signing out one person stops their resends only.
    @Test
    func signingOutOnePersonLeavesTheOthersResend() async {
        let clock = Clock()
        clock.holding = true
        let mine = Self.room()
        let theirs = JoinedRoomProxyMock(.init(id: "!room:spiral.md", ownUserID: "@other:spiral.md"))
        theirs.loadSpiralAppRelationsForReturnValue = .success([])
        theirs.subscribeToSpiralEventsTypesListenerReturnValue = .failure(.sdkError(WritesTestError.noSubscription))
        Self.sends(mine, [.failure(.spiralMaybeSent)])
        Self.sends(theirs, [.failure(.spiralMaybeSent)])
        let owners = Self.owners(clock)
        let me = await Self.session(mine, owners: owners)
        let them = await Self.session(theirs, owners: owners)
        _ = await me.apply(.increment(path: ["count"], by: 1), touched: true)
        _ = await them.apply(.increment(path: ["count"], by: 1), touched: true)

        owners.signedOut(userID: mine.ownUserID)
        clock.holding = false
        await Self.eventually { theirs.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2 }
        await Self.settle()

        #expect(theirs.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2, "the other person's resend stopped")
        #expect(mine.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1)
        #expect(owners.countForTesting == 1)
    }

    /// The resend's wait doubles from 2 s and stops growing at a minute.
    @Test
    func theResendsWaitStopsGrowingAtAMinute() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, Array(repeating: .failure(.spiralMaybeSent), count: 9))
        let session = await Self.session(room, owners: Self.owners(clock))

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 10 }

        #expect(clock.waits == [2, 4, 8, 16, 32, 60, 60, 60, 60])
        #expect(SpiralAppPostWrites.longestResendDelay == 60)
    }

    /// Left and joined again within one wait: the write goes once more under its transaction id, one event, and no
    /// line.
    @Test
    func leavingAndRejoiningWithinAWaitSendsOneEvent() async {
        let clock = Clock()
        let room = Self.room()
        let info = room.infoPublisher.value as? RoomInfoProxyMock
        clock.onWait = { _ in
            info?.membership = .left
            info?.membership = .joined
        }
        Self.sends(room, [.failure(.spiralMaybeSent)])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2 }
        await session.ingestForTesting([Self.ownAction("$mine2", seq: 1, by: room.ownUserID)])

        let tries = room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations
        #expect(tries.count == 2)
        #expect(Set(tries.map(\.transactionID)).count == 1)
        #expect(told <= 1)
        #expect(told == 0)
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers == ["count": 1])
    }

    /// The caller of the first send (the bridge's task) cancelled mid-send: the send isn't cancelled with it, so a
    /// send under way is not answered as failed.
    @Test
    func aCallerCancelledMidSendDoesNotFailTheWrite() async {
        let clock = Clock()
        let room = Self.room()
        var letGo = false
        var sent = 0
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            sent += 1
            while !letGo {
                try? await Task.sleep(for: .milliseconds(1))
            }
            // As a cancelled UniFFI call answers.
            return Task.isCancelled ? .failure(.sdkError(CancellationError())) : .success("$mine\(sent)")
        }
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        let write = Task { await session.apply(.increment(path: ["count"], by: 1), touched: true) }
        await Self.eventually { sent == 1 }
        write.cancel()
        letGo = true
        let result = await write.value

        guard case .success = result else {
            Issue.record("a send under way failed with its caller: \(result)")
            return
        }
        #expect(told == 0)
        #expect(session.pendingWriteCountForTesting == 1)
    }

    /// Signed out: a write made after it isn't added or sent.
    @Test
    func aWriteAfterSigningOutIsRefused() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [])
        let owners = Self.owners(clock)
        let session = await Self.session(room, owners: owners)
        owners.signedOut(userID: room.ownUserID)

        let result = await session.apply(.increment(path: ["count"], by: 1), touched: true)

        guard case .failure(.stateNotReady) = result else {
            Issue.record("a write after signing out: \(result)")
            return
        }
        #expect(!room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled)
        #expect(session.pendingWriteCountForTesting == 0)
    }

    // MARK: - A returned write, by its transaction id (SDK spiral.26)

    /// A write that may have been sent comes back by its transaction id before a resend answers: it is settled there,
    /// counts once, and is sent no more.
    @Test
    func aWriteThatMayHaveBeenSentIsSettledWhenItsEventComesBack() async {
        let clock = Clock()
        clock.holding = true
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent)])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.eventually { !clock.waits.isEmpty }
        await session.ingestForTesting([Self.ownAction("$landed", seq: 1, by: room.ownUserID, transactionID: Self.transactionID(room))])

        #expect(session.pendingWriteCountForTesting == 0, "a write whose event came back is still on the way")
        #expect(session.snapshot.numbers == ["count": 1])
        clock.holding = false
        await Self.settle()
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1, "a write back by its id was sent again")
        #expect(told == 0)
        #expect(!room.redactLostSpiralWriteReasonCalled)
    }

    /// The first send's event comes back before the send answers, and the send then says it may have been sent: the
    /// post is answered as sent, and nothing is sent again.
    @Test
    func aFirstSendWhoseEventCameBackFirstIsNotSentAgain() async {
        let clock = Clock()
        let room = Self.room()
        var letGo = false
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            while !letGo {
                try? await Task.sleep(for: .milliseconds(1))
            }
            return .failure(.spiralMaybeSent)
        }
        let session = await Self.session(room, owners: Self.owners(clock))

        let write = Task { await session.apply(.increment(path: ["count"], by: 1), touched: true) }
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1 }
        await session.ingestForTesting([Self.ownAction("$landed", seq: 1, by: room.ownUserID, transactionID: Self.transactionID(room))])
        letGo = true
        let result = await write.value
        await Self.settle()

        guard case .success = result else {
            Issue.record("a write whose event came back must answer the post as sent: \(result)")
            return
        }
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1, "a write back by its id was sent again")
        #expect(clock.waits.isEmpty, "a resend was scheduled for a write already back")
    }

    /// A send answered with a copy of an event that came first under the same transaction id and `seq` (the server
    /// had forgotten the id): the copy is no move, and is redacted.
    @Test
    func aCopyOfAWriteIsRedacted() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [.success("$copy")])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        let transactionID = Self.transactionID(room)
        await session.ingestForTesting([Self.ownAction("$first", seq: 1, by: room.ownUserID, transactionID: transactionID),
                                        Self.ownAction("$copy", seq: 1, by: room.ownUserID, transactionID: transactionID, ts: 9)])
        await Self.eventually { room.redactLostSpiralWriteReasonCalled }
        await Self.settle()

        #expect(room.redactLostSpiralWriteReasonReceivedArguments?.eventID == "$copy")
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers == ["count": 1], "the copy counted as a second move")
        #expect(told == 0)
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1)
    }

    /// A write on the way found by its transaction id that lost its `seq`, while a resend of it is still under way:
    /// one crate resend, no line, and the running send's answer changes nothing.
    @Test
    func aWriteFoundByItsIDThatLostItsSeqIsResentOnce() async {
        let clock = Clock()
        let room = Self.room()
        var letGo = false
        var sent = 0
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            sent += 1
            switch sent {
            case 1: return .failure(.spiralMaybeSent)
            case 2:
                while !letGo {
                    try? await Task.sleep(for: .milliseconds(1))
                }
                return .failure(.spiralMaybeSent)
            default: return .success("$mine\(sent)")
            }
        }
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.eventually { sent == 2 }
        await session.ingestForTesting([Self.ownAction("$theirs", seq: 1, by: "@bob:spiral.md"),
                                        Self.ownAction("$lost", seq: 1, by: room.ownUserID, transactionID: Self.transactionID(room), ts: 2)])
        await Self.eventually { sent == 3 }
        letGo = true
        await Self.settle()

        #expect(sent == 3, "a write found by its id was sent again more than once")
        #expect(room.redactLostSpiralWriteReasonReceivedArguments?.eventID == "$lost")
        #expect(told == 0)
        #expect(clock.waits.count == 1, "the running resend went on after its write was found")
        let tries = room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations
        #expect(tries.last?.transactionID != Self.transactionID(room), "the crate's resend went under the lost write's id")
    }

    /// A send still under way that answers after its write was settled by its transaction id: the same event changes
    /// nothing; a copy (another event id) is left as it is, unredacted — accepted: it needs the server to forget the
    /// id while the send runs.
    @Test(arguments: ["$landed", "$copy"])
    func aRunningSendThatAnswersAfterASettleChangesNothing(_ answer: String) async {
        let clock = Clock()
        let room = Self.room()
        var letGo = false
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            while !letGo {
                try? await Task.sleep(for: .milliseconds(1))
            }
            return .success(answer)
        }
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        let write = Task { await session.apply(.increment(path: ["count"], by: 1), touched: true) }
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1 }
        await session.ingestForTesting([Self.ownAction("$landed", seq: 1, by: room.ownUserID, transactionID: Self.transactionID(room))])
        letGo = true
        let result = await write.value
        await Self.settle()

        guard case .success = result else {
            Issue.record("a settled write's send must answer the post as sent: \(result)")
            return
        }
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(!room.redactLostSpiralWriteReasonCalled, "a running send's answer after the settle redacted \(answer)")
        #expect(told == 0)
        #expect(session.snapshot.numbers == ["count": 1])
    }

    /// A thread's session holds the post too: its reader settles a write by its transaction id for both.
    @Test
    func aSecondHoldersReaderSettlesByTransactionID() async {
        let clock = Clock()
        clock.holding = true
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent)])
        let owners = Self.owners(clock)
        let inRoom = await Self.session(room, owners: owners)
        let inThread = await Self.session(room, owners: owners)

        _ = await inRoom.apply(.increment(path: ["count"], by: 1), touched: true)
        await inThread.ingestForTesting([Self.ownAction("$landed", seq: 1, by: room.ownUserID, transactionID: Self.transactionID(room))])
        clock.holding = false
        await Self.settle()

        #expect(inRoom.pendingWriteCountForTesting == 0)
        #expect(inThread.pendingWriteCountForTesting == 0)
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1, "a write back by its id was sent again")
    }

    /// The crate's resend of a lost write says it may have been sent once it was answered `MaybeSent`.
    @Test
    func aCrateResendThatMayHaveBeenSentSaysSoWhenSentAgain() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [.success("$mine1"), .failure(.spiralMaybeSent)])
        let session = await Self.session(room, owners: Self.owners(clock))

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await session.ingestForTesting([Self.ownAction("$theirs", seq: 1, by: "@bob:spiral.md"),
                                        Self.ownAction("$mine1", seq: 1, by: room.ownUserID, ts: 2)])
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 3 }

        let tries = room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations
        #expect(tries.map(\.mayHaveSent) == [false, false, true])
        #expect(tries[1].transactionID == tries[2].transactionID)
    }

    // MARK: - A move refused for a security change (SDK spiral.28)

    /// A first send refused for a security change is answered `rejected`, let go and never sent again; the room shows
    /// its line, naming whom the refusal names, and no «didn't count» line is said.
    @Test
    func aFirstSendRefusedForSecurityIsRejectedWithTheRoomLine() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [.failure(Self.refused)])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }
        var lines: [SpiralMovesPaused] = []
        session.onMovesPaused = { lines.append($0) }

        let result = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.settle()

        guard case .failure(let error) = result else {
            Issue.record("a refused move must fail: \(result)")
            return
        }
        #expect(error.bridgeCode == .rejected)
        #expect(lines == [.verifiedUser(.changedIdentity(users: ["@alice:matrix.org"]))], "the room's line wasn't shown once")
        #expect(told == 0)
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(session.snapshot.numbers.isEmpty, "a refused move is still echoed")
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1, "a refused move was sent again")
        #expect(clock.waits.isEmpty, "a resend was scheduled for a refused move")
    }

    /// A move refused until this session is verified (`CrossVerificationRequired`) is one of the refusals: answered
    /// `rejected` at once, never sent again, and the room shows its line for this session.
    @Test
    func aMoveRefusedUntilThisSessionIsVerifiedShowsTheLine() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [.failure(.spiralCrossVerificationRequired)])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }
        var lines: [SpiralMovesPaused] = []
        session.onMovesPaused = { lines.append($0) }

        let result = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.settle()

        guard case .failure(let error) = result else {
            Issue.record("a move refused until this session is verified must fail: \(result)")
            return
        }
        #expect(error.bridgeCode == .rejected)
        #expect(lines == [.sessionNotVerified])
        #expect(told == 0)
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 1, "a refused move was sent again")
    }

    /// The post's code is untrusted: the bridge's answer to a refused move names nobody. A refusal's users and devices
    /// stay on the phone, and every refusal gets the same words.
    @Test(arguments: [0, 1, 2])
    func aRefusedMovesBridgeReplyNamesNobody(refusal: Int) async throws {
        let refusals: [RoomProxyError] = [.verifiedUser(.changedIdentity(users: ["@alice:matrix.org"])),
                                          .verifiedUser(.hasUnsignedDevice(devices: ["@alice:matrix.org": ["ALICEDEVICE"]])),
                                          .spiralCrossVerificationRequired]
        let room = Self.room()
        Self.sends(room, [.failure(refusals[refusal])])
        let session = await Self.session(room, owners: Self.owners(Clock()))

        let reply = await session.answer(method: SpiralAppCapability.stateSharedWrite.rawValue,
                                         args: Data(#"{"op":{"incr":{"path":["n"],"by":1}}}"#.utf8),
                                         activation: .touched())

        let answer = try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        #expect(answer["code"] as? String == "rejected")
        #expect(answer["message"] as? String == "refused for a security change in the room")
        #expect(!reply.contains("alice") && !reply.contains("ALICEDEVICE"), "the post was told whom the refusal names: \(reply)")
    }

    /// A send that failed tells the post it wasn't sent, in fixed words: an SDK error's text can carry ids.
    @Test
    func aFailedSendsBridgeReplyCarriesNoErrorText() async throws {
        let room = Self.room()
        let error = NSError(domain: "spiral", code: 1, userInfo: [NSLocalizedDescriptionKey: "event $abc:spiral.md for @alice:matrix.org in !room:spiral.md"])
        Self.sends(room, [.failure(.sdkError(error))])
        let session = await Self.session(room, owners: Self.owners(Clock()))

        let reply = await session.answer(method: SpiralAppCapability.stateSharedWrite.rawValue,
                                         args: Data(#"{"op":{"incr":{"path":["n"],"by":1}}}"#.utf8),
                                         activation: .touched())

        let answer = try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        #expect(answer["code"] as? String == "unavailable")
        #expect(answer["message"] as? String == "the write could not be sent")
        #expect(!reply.contains("alice") && !reply.contains("!room") && !reply.contains("$abc"), "the post was told the SDK's error: \(reply)")
    }

    /// Every refused move shows the line again: nothing said is remembered.
    @Test
    func everyRefusedMoveShowsTheLineAgain() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [.failure(Self.refused), .failure(.verifiedUser(.hasUnsignedDevice(devices: ["@bob:spiral.md": ["DEVICE"]])))])
        let session = await Self.session(room, owners: Self.owners(clock))
        var lines: [SpiralMovesPaused] = []
        session.onMovesPaused = { lines.append($0) }

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)

        #expect(lines == [.verifiedUser(.changedIdentity(users: ["@alice:matrix.org"])),
                          .verifiedUser(.hasUnsignedDevice(devices: ["@bob:spiral.md": ["DEVICE"]]))])
    }

    /// A write that may have been sent, then refused when sent again, stops being sent: its post was answered as sent,
    /// so no «didn't count» line is said; the room shows its line.
    @Test
    func aRefusedResendStopsWithNoDidntCountLine() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent), .failure(Self.refused)])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }
        var lines = 0
        session.onMovesPaused = { _ in lines += 1 }

        let result = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.eventually { session.pendingWriteCountForTesting == 0 }
        await Self.settle()

        guard case .success = result else {
            Issue.record("a write that may have been sent must answer the post as sent: \(result)")
            return
        }
        #expect(session.pendingWriteCountForTesting == 0)
        #expect(room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2, "a refused resend was sent again")
        #expect(clock.waits == [SpiralAppPostWrites.firstResendDelay])
        #expect(told == 0, "a refused resend said the «didn't count» line")
        #expect(lines == 1)
    }

    /// A refused resend's event that landed after all counts as the room holds it: it isn't asked about or redacted.
    @Test
    func aRefusedResendWhoseEventLandsCounts() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent), .failure(Self.refused)])
        let session = await Self.session(room, owners: Self.owners(clock))
        var told = 0
        session.onMoveNotCounted = { told += 1 }

        _ = await session.apply(.increment(path: ["count"], by: 1), touched: true)
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2 && session.pendingWriteCountForTesting == 0 }
        await session.ingestForTesting([Self.ownAction("$late", seq: 1, by: room.ownUserID, transactionID: Self.transactionID(room))])
        await Self.settle()

        #expect(session.snapshot.numbers == ["count": 1], "the event the room holds doesn't count")
        #expect(told == 0)
        #expect(!room.redactLostSpiralWriteReasonCalled)
    }

    /// A refused move with no session holding the post shows no line, and nothing is kept to show it later.
    @Test
    func aRefusedResendWithNoSessionIsQuiet() async {
        let clock = Clock()
        clock.holding = true
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent), .failure(Self.refused)])
        let owners = Self.owners(clock)
        let first = await Self.session(room, owners: owners)
        var lines = 0
        first.onMovesPaused = { _ in lines += 1 }
        _ = await first.apply(.increment(path: ["count"], by: 1), touched: true)
        first.stop()
        clock.holding = false
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 2 && owners.countForTesting == 0 }
        await Self.settle()

        #expect(lines == 0)
        #expect(owners.countForTesting == 0, "a refused write with no session was kept")
        var reopenedLines = 0
        let reopened = await Self.session(room, owners: owners)
        reopened.onMovesPaused = { _ in reopenedLines += 1 }
        await Self.settle()
        #expect(reopenedLines == 0, "a line was kept for the next session")
    }

    // MARK: - Several sessions of one post

    /// A room and a thread each hold a session of the post: a write sent from one is echoed by both at once, and its
    /// event back on either takes it off both.
    @Test
    func twoSessionsOfAPostShareItsWrites() async {
        let clock = Clock()
        let room = Self.room()
        Self.sends(room, [])
        let owners = Self.owners(clock)
        let inRoom = await Self.session(room, owners: owners)
        let inThread = await Self.session(room, owners: owners)

        _ = await inRoom.apply(.increment(path: ["count"], by: 1), touched: true)

        #expect(owners.countForTesting == 1)
        #expect(inThread.pendingWriteCountForTesting == 1)
        #expect(inThread.snapshot.numbers == ["count": 1], "the other session doesn't echo the write")

        await inThread.ingestForTesting([Self.ownAction("$mine1", seq: 1, by: room.ownUserID)])
        #expect(inRoom.pendingWriteCountForTesting == 0)
        #expect(inThread.pendingWriteCountForTesting == 0)

        inRoom.stop()
        inThread.stop()
        #expect(owners.countForTesting == 0, "an owner with no holders and no writes was kept")
    }

    /// A session stops while its write may have been sent: the write stays the post's, a new session of the post
    /// inherits it (echoed, and the next write numbered past it), and its event back settles it there.
    @Test
    func aNewSessionInheritsAWriteOnTheWay() async {
        let clock = Clock()
        clock.holding = true
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent)])
        let owners = Self.owners(clock)
        let first = await Self.session(room, owners: owners)

        _ = await first.apply(.increment(path: ["count"], by: 1), touched: true)
        first.stop()
        #expect(owners.countForTesting == 1, "a write on the way was forgotten with its session")

        let reopened = await Self.session(room, owners: owners)
        #expect(reopened.pendingWriteCountForTesting == 1)
        #expect(reopened.snapshot.numbers == ["count": 1], "the reopened post doesn't echo the write on the way")

        _ = await reopened.apply(.increment(path: ["count"], by: 1), touched: true)
        let seqs = room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations.compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.content.utf8)) as? [String: Any])?["seq"] as? Int
        }
        #expect(seqs == [1, 2], "the reopened post reused the seq of the write on the way")

        clock.holding = false
        await Self.eventually { room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCallsCount == 3 }
        await reopened.ingestForTesting([Self.ownAction("$mine2", seq: 2, by: room.ownUserID),
                                         Self.ownAction("$mine3", seq: 1, by: room.ownUserID)])
        #expect(reopened.pendingWriteCountForTesting == 0)
        #expect(reopened.snapshot.numbers == ["count": 2])
    }

    /// A first send whose session stops before it answers: its «may have been sent» is handed to the post, and sent
    /// again from there.
    @Test
    func aFirstSendCutOffByItsSessionStoppingIsHandedOver() async {
        let clock = Clock()
        let room = Self.room()
        var letGo = false
        var sent = 0
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentClosure = { _, _, _, _ in
            sent += 1
            guard sent == 1 else { return .success("$mine\(sent)") }
            while !letGo {
                await Task.yield()
            }
            return .failure(.spiralMaybeSent)
        }
        let owners = Self.owners(clock)
        let session = await Self.session(room, owners: owners)

        let write = Task { await session.apply(.increment(path: ["count"], by: 1), touched: true) }
        await Self.eventually { sent == 1 }
        session.stop()
        letGo = true
        _ = await write.value

        await Self.eventually { sent == 2 }
        #expect(sent == 2, "a write cut off with its session wasn't sent again")
        #expect(owners.countForTesting == 1, "the write on the way was forgotten")
        let reopened = await Self.session(room, owners: owners)
        #expect(reopened.pendingWriteCountForTesting == 1)
    }

    /// A resend that fails for good is told by the session opened last, the one the person most likely looks at;
    /// nothing is told twice.
    @Test
    func theLineGoesToTheNewestSession() async {
        let clock = Clock()
        clock.holding = true
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent), .failure(.sdkError(WritesTestError.failed))])
        let owners = Self.owners(clock)
        let inRoom = await Self.session(room, owners: owners)
        var toldRoom = 0
        inRoom.onMoveNotCounted = { toldRoom += 1 }
        _ = await inRoom.apply(.increment(path: ["count"], by: 1), touched: true)

        let pinned = await Self.session(room, owners: owners)
        var toldPinned = 0
        pinned.onMoveNotCounted = { toldPinned += 1 }
        clock.holding = false
        await Self.eventually { toldRoom + toldPinned > 0 }
        await Self.settle()

        #expect(toldPinned == 1)
        #expect(toldRoom == 0)
        #expect(inRoom.pendingWriteCountForTesting == 0 && pinned.pendingWriteCountForTesting == 0)
    }

    /// The newest session stops while a resend is on the way: a take-back after it tells the newest session still
    /// live, so the «didn't count» line isn't lost with the stopped one. (A session lets go of the writes in `stop`
    /// itself, on the main actor, so there is no moment when it is stopped and still holding.)
    @Test
    func theLineGoesToTheNewestLiveSessionAfterTheNewestStops() async {
        let clock = Clock()
        clock.holding = true
        let room = Self.room()
        Self.sends(room, [.failure(.spiralMaybeSent), .failure(.sdkError(WritesTestError.failed))])
        let owners = Self.owners(clock)
        let inRoom = await Self.session(room, owners: owners)
        var toldRoom = 0
        inRoom.onMoveNotCounted = { toldRoom += 1 }
        _ = await inRoom.apply(.increment(path: ["count"], by: 1), touched: true)

        let inThread = await Self.session(room, owners: owners)
        var toldThread = 0
        inThread.onMoveNotCounted = { toldThread += 1 }
        inThread.stop()
        clock.holding = false
        await Self.eventually { toldRoom + toldThread > 0 }
        await Self.settle()

        #expect(toldRoom == 1, "the line went with the stopped session")
        #expect(toldThread == 0)
    }

    /// Another person on the same phone, or another room, has an owner of its own.
    @Test
    func ownersAreByPersonRoomAndPost() {
        let owners = SpiralAppPostWriteOwners()
        let room = Self.room()
        let otherRoom = JoinedRoomProxyMock(.init(id: "!other:spiral.md"))
        let otherPerson = JoinedRoomProxyMock(.init(id: "!room:spiral.md", ownUserID: "@other:spiral.md"))

        let owner = owners.owner(of: Self.postEventID, in: room)
        #expect(owners.owner(of: Self.postEventID, in: room) === owner)
        #expect(owners.owner(of: Self.postEventID, in: otherRoom) !== owner)
        #expect(owners.owner(of: Self.postEventID, in: otherPerson) !== owner)
        #expect(owners.owner(of: "$another", in: room) !== owner)
    }
}
