//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 4.7): completeness before
// correctness.
// AGENT-PLATFORM (1.0.4, I2 on iOS, W9 § 7): the fold, the gaps and the
// bounds are the shared Rust crate's (its rules run against the W9 vectors in
// `SpiralAppStateVectorsTests`); these test the reader's I/O around it.
//
// The fold's tests prove two clients compute the same state from the same
// events. These prove the step before it — that the reader notices when it
// does NOT have the same events, because the relations read path can hand it
// a short set and raise nothing (design § 3.15).
//
// The two that matter most are the last pair: a gap that closes must end in
// the app, and a gap that never closes must end somewhere, rather than
// spinning on a key that is never going to arrive.
//
// AGENT-PLATFORM (1.0.4, lane CD): when the relations are read is the crate's
// schedule (`nextRead`; its own vectors run in `SpiralAppStateVectorsTests`);
// these drive it as the app does, its waits run at once.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Synchronization
import Testing

struct SpiralAppStateReaderTests {
    // MARK: - Helpers

    /// One raw action as the relations FFI delivers it, setting `n` so a fold
    /// of several is checkable.
    private static func rawAction(_ eventID: String, ts: UInt64, seq: Int?, n: Int) -> String {
        let sequence = seq.map { "\"seq\":\($0)," } ?? ""
        return """
        {"type":"com.spiral.app.action","event_id":"\(eventID)","sender":"@a:spiral.md",
         "origin_server_ts":\(ts),
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},
                    \(sequence)"op":{"set":{"path":"n","value":\(n)}}}}
        """
    }

    /// A batch of raw actions whose `seq` values are `sequences`, each setting
    /// `n` to its own `seq` so the folded state names the winner.
    private static func batch(_ sequences: [Int]) -> [String] {
        sequences.map { rawAction("$e\($0)", ts: UInt64(100 * $0), seq: $0, n: $0) }
    }

    /// A relations loader that replays a script: attempt *n* gets batch *n*,
    /// and the last batch repeats — which is exactly what a gap that never
    /// closes looks like from this side. Counts its reads so a policy that
    /// must terminate can be shown to terminate.
    private final nonisolated class Relations: Sendable {
        private let batches: [[String]]
        private let reads = Mutex(0)

        init(_ batches: [[String]]) {
            self.batches = batches
        }

        var readCount: Int {
            reads.withLock { $0 }
        }

        var load: SpiralAppStateReader.LoadRelations {
            { [self] _ in
                let index = reads.withLock { value in
                    value += 1
                    return value - 1
                }
                return batches[min(index, batches.count - 1)]
            }
        }
    }

    /// The schedule's timer never fires by itself: a test runs its waits at
    /// once (`runScheduleForTesting`), so nothing happens behind its back.
    private static let never: (TimeInterval) async -> Void = { _ in try? await Task.sleep(for: .seconds(3600)) }

    private static let ownUserID = "@me:spiral.md"

    private static func reader(_ relations: Relations) -> SpiralAppStateReader {
        SpiralAppStateReader(postEventID: "$post", ownUserID: ownUserID, load: relations.load, wait: never)
    }

    /// The published state, as the bridge hands it to the app.
    private static func state(_ reader: SpiralAppStateReader) -> [String: Any] {
        reader.snapshot.state as? [String: Any] ?? [:]
    }

    /// The state of a post whose every value is a whole number.
    private static func numbers(_ reader: SpiralAppStateReader) -> [String: Int] {
        state(reader).compactMapValues { ($0 as? NSNumber)?.intValue }
    }

    private static func numbers(ofJSON json: String) -> [String: Int] {
        let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        return object.compactMapValues { ($0 as? NSNumber)?.intValue }
    }

    /// The `seq` this user's next write would take.
    private static func nextSeq(_ reader: SpiralAppStateReader) throws -> Int {
        try Int(reader.post.prepareWrite(opJson: #"{"set":{"path":"x","value":1}}"#, pending: []).seq)
    }

    // MARK: - Completeness, as the reader publishes it

    @Test
    func duplicateSequenceNumbersAreNotAGap() async {
        // Two clients computing from the same base legitimately emit the same
        // `seq`. Treating that as incomplete would show a loader for a set
        // that is in fact whole.
        let reader = Self.reader(Relations([Self.batch([1, 2]) + [Self.rawAction("$e1b", ts: 150, seq: 1, n: 1)]]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .ready)
    }

    @Test
    func aSetStartingAboveOneIsMissingEverythingBelowIt() async {
        // The event cache short-circuit (§ 3.15 H1) looks like this: the tail
        // of the conversation with the beginning of it missing.
        let reader = Self.reader(Relations([Self.batch([3, 4])]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: [1, 2]))
    }

    @Test
    func gapsArePublishedInAscendingOrder() async {
        let reader = Self.reader(Relations([Self.batch([5, 2])]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: [1, 3, 4]))
    }

    // MARK: - Reading

    @Test
    func aCompleteSetIsReadyAndFolded() async {
        let reader = Self.reader(Relations([Self.batch([1, 2, 3])]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .ready)
        #expect(Self.numbers(reader)["n"] == 3)
        #expect(reader.snapshot.seq == 3)
    }

    @Test
    func anEmptyPostIsReady() async {
        let reader = Self.reader(Relations([[]]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .ready)
        #expect(reader.snapshot.stateJSON == "{}")
        #expect(reader.snapshot.seq == 0)
    }

    @Test
    func anActionWithoutASequenceNumberIsNotOneOfThePosts() async {
        // Every action this app writes carries a `seq`, and the homeserver
        // refuses one without; a reader that folded it would disagree with
        // the server about what the post holds.
        let reader = Self.reader(Relations([[Self.rawAction("$e1", ts: 100, seq: nil, n: 7)]]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .ready)
        #expect(Self.numbers(reader)["n"] == nil)
    }

    // MARK: - Bounds (M4)

    @Test
    func aPostPastTheActionCapKeepsTheFirstActionsAndSaysItIsPartial() async {
        let count = SpiralAppStateReader.maxKnownActions + 10
        let all = (1...count).map { Self.rawAction("$e\($0)", ts: UInt64($0), seq: $0, n: $0) }
        let reader = Self.reader(Relations([all.reversed()]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: []))
        #expect(reader.snapshot.seq == SpiralAppStateReader.maxKnownActions, "the first ones in room order, whatever order they came in")
        #expect(Self.numbers(reader)["n"] == SpiralAppStateReader.maxKnownActions)
    }

    /// A long batch of older actions arriving at a full reader, newest first:
    /// each is checked against the last kept, which an insert can only raise,
    /// so it is found by walking the kept actions once, not once per action
    /// (review round 3: 20,000 such actions took 1.4 s on the main actor).
    @Test
    func aLongBatchPastTheBoundWalksTheKeptActionsOnce() async {
        let count = SpiralAppStateReader.maxKnownActions * 2
        let all = (1...count).map { Self.rawAction("$e\($0)", ts: UInt64($0), seq: $0, n: $0) }
        let reader = Self.reader(Relations([Array(all.reversed())]))

        await reader.refresh()

        #expect(reader.knownActionCount == SpiralAppStateReader.maxKnownActions)
        #expect(reader.snapshot.seq == SpiralAppStateReader.maxKnownActions, "the first ones in room order")
        #expect(reader.snapshot.readiness == .partial(missing: []))
    }

    /// Rust's interleaved shape (`hostile.rs`): a full reader, then one batch
    /// where two older actions come in and one of them is redacted, again and
    /// again. Each redaction takes out an action the reader holds, and each
    /// older action is still compared with the newest kept: never by walking
    /// every kept action again (review round 4).
    @Test
    func redactionsBetweenOlderActionsPastTheBoundWalkNothingAgain() async {
        let bound = SpiralAppStateReader.maxKnownActions
        let reader = Self.reader(Relations([(1...bound).reversed().map { Self.rawAction("$e\($0)", ts: UInt64(1_000_000 + $0), seq: $0, n: $0) }]))
        await reader.refresh()
        #expect(reader.knownActionCount == bound)

        var batch: [String] = []
        for at in 0..<bound {
            batch.append(Self.rawAction("$o\(2 * at)", ts: 0, seq: at % 1000 + 1, n: 0))
            batch.append(Self.rawAction("$o\(2 * at + 1)", ts: 0, seq: at % 1000 + 1, n: 0))
            batch.append(Self.redactedAction("$o\(2 * at)"))
        }
        await reader.ingest(rawEventJSONs: batch)

        #expect(reader.knownActionCount == bound)
    }

    /// The newest kept action redacted: the next newest is the last kept, and
    /// an action after it but before the redacted one is past the bound. With
    /// a redaction behind it in the same batch, the post ends cut.
    @Test
    func redactingTheNewestKeptActionMovesTheBound() async {
        let bound = SpiralAppStateReader.maxKnownActions
        let reader = Self.reader(Relations([(1...bound).map { Self.rawAction("$e\($0)", ts: UInt64(10 * $0), seq: $0, n: $0) }]))
        await reader.refresh()

        await reader.ingest(rawEventJSONs: [Self.redactedAction("$e\(bound)")])
        await reader.ingest(rawEventJSONs: [Self.rawAction("$a", ts: UInt64(10 * bound - 5), seq: bound + 1, n: -1)])
        #expect(reader.knownActionCount == bound)

        await reader.ingest(rawEventJSONs: [Self.rawAction("$b", ts: UInt64(10 * bound - 3), seq: bound + 2, n: -2), Self.redactedAction("$e1")])

        #expect(reader.knownActionCount == bound - 1, "$b is after the last kept, $a")
        #expect(reader.snapshot.seq == bound + 1)
        #expect(Self.numbers(reader) == ["n": -1])
        #expect(reader.snapshot.readiness == .partial(missing: []), "and the post is cut")
    }

    /// Copies of one action that move it back and forth in room order: the
    /// copy held is the one the bound is measured against.
    @Test
    func movedCopiesOfOneActionKeepThePositionsBounded() async {
        let bound = SpiralAppStateReader.maxKnownActions
        let reader = Self.reader(Relations([(1..<bound).map { Self.rawAction("$e\($0)", ts: UInt64($0), seq: $0, n: $0) }]))
        await reader.refresh()

        // Last at 10, far below the newest kept, `$e1999` at 1999.
        let copies = (0..<5000).map { Self.rawAction("$m", ts: $0.isMultiple(of: 2) ? 5000 : 10, seq: bound, n: 7) }
        await reader.ingest(rawEventJSONs: copies)

        #expect(reader.knownActionCount == bound)

        // 3000 is after the last kept, so it is cut, and the post with it.
        await reader.ingest(rawEventJSONs: [Self.rawAction("$x", ts: 3000, seq: bound + 1, n: -3), Self.redactedAction("$e1")])
        #expect(reader.knownActionCount == bound - 1, "$x is past the bound: $m stands at 10, not 5000")
        #expect(reader.isTruncated)
        #expect(Self.numbers(reader) == ["n": bound - 1])
    }

    /// After every original and one older action are taken out, the newest
    /// of what is held is the last kept from then on.
    @Test
    func theBoundFollowsWhatIsHeldAfterRemovals() async {
        let bound = SpiralAppStateReader.maxKnownActions
        let reader = Self.reader(Relations([(1...bound).map { Self.rawAction("$e\($0)", ts: UInt64(1_000_000 + $0), seq: $0, n: $0) }]))
        await reader.refresh()

        // 2,001 older actions in, then every original and one of them out.
        let older = (1...(bound + 1)).map { Self.rawAction("$o\($0)", ts: UInt64($0), seq: bound + $0, n: $0) }
        let redactions = (1...bound).map { Self.redactedAction("$e\($0)") } + [Self.redactedAction("$o1")]
        await reader.ingest(rawEventJSONs: older + redactions)

        #expect(reader.knownActionCount == bound)
        #expect(Self.numbers(reader) == ["n": bound + 1])

        // `$o2001` is the last kept: 5000 is after it.
        await reader.ingest(rawEventJSONs: [Self.rawAction("$y", ts: 5000, seq: 1, n: -9), Self.redactedAction("$o2")])
        #expect(reader.knownActionCount == bound - 1, "$y is past the bound")
        #expect(reader.isTruncated)
        #expect(Self.numbers(reader) == ["n": bound + 1])
    }

    @Test
    func aStatePastTheBudgetIsPartial() async {
        let big = String(repeating: "x", count: 10 * 1024)
        let raw = (1...2).map { index in
            """
            {"type":"com.spiral.app.action","event_id":"$b\(index)","sender":"@a:spiral.md","origin_server_ts":\(index),
             "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":\(index),
                        "op":{"set":{"path":"k\(index)","value":"\(big)"}}}}
            """
        }
        let reader = Self.reader(Relations([raw]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: []))
        #expect(Self.state(reader)["k1"] != nil)
        #expect(Self.state(reader)["k2"] == nil)
    }

    // MARK: - The loader policy

    @Test
    func aGapThatClosesOnARefetchEndsReady() async {
        // The common case: the cache handed over a short set, the server has
        // the rest.
        let relations = Relations([Self.batch([1, 3]), Self.batch([1, 2, 3])])
        let reader = Self.reader(relations)

        await reader.refresh()

        #expect(reader.snapshot.readiness == .ready)
        #expect(Self.numbers(reader)["n"] == 3)
        #expect(relations.readCount == 2)
    }

    @Test
    func aGapIsPartialFromTheFirstAttemptAndImprovesAfter() async {
        // A hole used to hold the post on its card through every retry, up to
        // five seconds per mount (question 359). What the first attempt found
        // goes out at once, and the retries go on behind it.
        let reader = Self.reader(Relations([Self.batch([1, 3]), Self.batch([1, 2, 3])]))
        let readiness = Mutex<[SpiralAppStateReader.Readiness]>([])
        let cancellable = reader.snapshotPublisher.sink { snapshot in
            readiness.withLock { $0.append(snapshot.readiness) }
        }

        await reader.refresh()
        cancellable.cancel()

        #expect(readiness.withLock { $0 } == [.loading, .partial(missing: [2]), .ready])
    }

    @Test
    func aGapThatNeverClosesEndsPartial() async {
        // § 3.15 H3: an action whose key never arrives. The gap is permanent,
        // so the reader must settle rather than wait for it.
        let relations = Relations([Self.batch([1, 3])])
        let reader = Self.reader(relations)

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: [2]))
        // Two reads: one that found the gap, one that proved it was not
        // filling in. Bounded by progress, not by patience.
        #expect(relations.readCount == 2)
    }

    @Test
    func aPermanentGapStillPublishesTheBestKnownState() async {
        // Partial is a marker on a render, not a refusal to render: the app
        // still gets the best state this client can compute.
        let reader = Self.reader(Relations([Self.batch([1, 3])]))

        await reader.refresh()

        #expect(Self.numbers(reader)["n"] == 3)
        #expect(reader.snapshot.seq == 3)
    }

    @Test
    func aSetThatKeepsGrowingWithoutClosingIsCappedByAttempts() async {
        // Progress alone would let this run forever — every attempt reads one
        // more action and the hole at 1 survives all of them.
        let relations = Relations([Self.batch([2]), Self.batch([2, 3]), Self.batch([2, 3, 4]),
                                   Self.batch([2, 3, 4, 5]), Self.batch([2, 3, 4, 5, 6]),
                                   Self.batch([2, 3, 4, 5, 6, 7])])
        let reader = Self.reader(relations)

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: [1]))
        #expect(relations.readCount == 5)
    }

    @Test
    func aFailedReadDoesNotClaimAnEmptyPostIsReady() async {
        // The failure mode this type exists to prevent: an unread set and a
        // rendered zero are indistinguishable unless the reader says so.
        struct LoadFailure: Error { }
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID,
                                          load: { _ in throw LoadFailure() },
                                          wait: Self.never)

        await reader.refresh()

        #expect(reader.snapshot.readiness == .failed)
        #expect(!reader.snapshot.readiness.isVouched)
    }

    /// The crate's schedule reads a post that could not be read again by
    /// itself, after a wait, while it is shown; until a read succeeds it says
    /// failed, never loading again and never ready.
    @Test
    func aPostThatCouldNotBeReadIsReadAgainAfterAWait() async {
        struct LoadFailure: Error { }
        let calls = Mutex(0)
        let seen = Mutex<[SpiralAppStateReader.Readiness]>([])
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID,
                                          load: { _ in
                                              let call = calls.withLock { value in
                                                  value += 1
                                                  return value
                                              }
                                              guard call > 1 else { throw LoadFailure() }
                                              return []
                                          },
                                          wait: Self.never)
        let cancellable = reader.snapshotPublisher.dropFirst().sink { snapshot in
            seen.withLock { $0.append(snapshot.readiness) }
        }
        reader.wake()
        await reader.reading?.value
        #expect(reader.wakeAt != nil, "a failed read was not read again")

        await reader.runScheduleForTesting(waitingAtMost: 2)
        cancellable.cancel()

        #expect(seen.withLock { $0 } == [.failed, .ready])
        #expect(calls.withLock { $0 } == 2)
    }

    /// A read that ends while nobody looks is kept, and what it said is published the moment the post is seen
    /// again: the schedule asks for no second read of a post already read, so nothing else would publish it.
    @Test
    func aReadThatEndsWhileAsleepIsPublishedOnWaking() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let found = Self.batch([1, 2])
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID,
                                          load: { _ in
                                              for await _ in gate {
                                                  break
                                              }
                                              return found
                                          },
                                          wait: Self.never)
        reader.wake()
        let read = reader.reading
        #expect(read != nil)
        reader.sleep()
        open.yield()
        await read?.value
        #expect(reader.snapshot.readiness == .loading, "a post nobody sees was folded and published")

        reader.wake()

        #expect(reader.reading == nil, "the post was read a second time")
        #expect(reader.snapshot.readiness == .ready, "the card stayed on its loader after the read")
        #expect(Self.numbers(reader) == ["n": 2])
    }

    /// A post already shown, whose read that ends while nobody looks brings new actions but leaves what the reads
    /// say of it as it was: the actions are published once it is seen again, not lost.
    @Test
    func newActionsAReadBroughtWhileAsleepArePublishedOnWaking() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let calls = Mutex(0)
        let first = Self.batch([1, 3])
        let later = Self.batch([1, 3, 4])
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID,
                                          load: { _ in
                                              let call = calls.withLock { value in
                                                  value += 1
                                                  return value
                                              }
                                              if call == 1 { return first }
                                              if call == 2 {
                                                  for await _ in gate {
                                                      break
                                                  }
                                              }
                                              return later
                                          },
                                          wait: Self.never)
        reader.wake()
        await reader.reading?.value
        #expect(reader.snapshot.readiness == .partial(missing: [2]))
        #expect(Self.numbers(reader) == ["n": 3])

        // The person asks between two reads of the refresh: the next one is now, and nobody looks by the time
        // it ends. What the reads say of the post doesn't change: 2 is still missing.
        let read = reader.tell(.personAsked)
        #expect(read != nil)
        reader.sleep()
        open.yield()
        await read?.value
        #expect(Self.numbers(reader) == ["n": 3], "a post nobody sees was published")

        reader.wake()
        await reader.reading?.value

        #expect(reader.snapshot.readiness == .partial(missing: [2]))
        #expect(Self.numbers(reader) == ["n": 4], "what the read brought while nobody looked was never published")
    }

    /// The same for a read that failed while nobody looked: the card says so when seen again.
    @Test
    func aReadThatFailsWhileAsleepIsShownOnWaking() async {
        struct LoadFailure: Error { }
        let (gate, open) = AsyncStream<Void>.makeStream()
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID,
                                          load: { _ in
                                              for await _ in gate {
                                                  break
                                              }
                                              throw LoadFailure()
                                          },
                                          wait: Self.never)
        reader.wake()
        let read = reader.reading
        reader.sleep()
        open.yield()
        await read?.value

        reader.wake()

        // The schedule's answer to the post shown again: the failed read's wait, not a read.
        #expect(reader.reading == nil)
        #expect(reader.wakeAt != nil)
        #expect(reader.snapshot.readiness == .failed)
    }

    /// A stopped reader leaves no timer behind and reads nothing more.
    @Test
    func aStoppedReaderReadsNothingMore() async {
        struct LoadFailure: Error { }
        let calls = Mutex(0)
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID,
                                          load: { _ in
                                              calls.withLock { $0 += 1 }
                                              throw LoadFailure()
                                          },
                                          wait: Self.never)
        reader.wake()
        await reader.reading?.value
        #expect(reader.wakeAt != nil, "no retry was waiting to be cancelled")

        reader.stop()

        #expect(reader.wakeAt == nil, "the schedule's timer outlived the session")
        await reader.runScheduleForTesting(waitingAtMost: 600)
        #expect(calls.withLock { $0 } == 1)
    }

    /// The person's Retry reads at once, and a verdict waited for waits for it.
    @Test
    func aRetryReadsAtOnceAndTheVerdictWaitsForIt() async {
        struct LoadFailure: Error { }
        let calls = Mutex(0)
        let found = Self.batch([1])
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID,
                                          load: { _ in
                                              let call = calls.withLock { value in
                                                  value += 1
                                                  return value
                                              }
                                              guard call > 1 else { throw LoadFailure() }
                                              return found
                                          },
                                          wait: Self.never)
        await reader.refresh()
        #expect(reader.snapshot.readiness == .failed)

        reader.tell(.personAsked)
        let isVouched = await reader.verdict(within: .seconds(5))

        #expect(isVouched, "the verdict did not wait for the person's read")
        #expect(calls.withLock { $0 } == 2)
    }

    @Test
    func aVerdictIsWaitedForAndTheWaitIsBounded() async {
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID,
                                          load: { _ in
                                              try await Task.sleep(for: .seconds(3600))
                                              return []
                                          },
                                          wait: Self.never)
        reader.wake()

        let isVouched = await reader.verdict(within: .milliseconds(30))

        #expect(!isVouched, "a read that never answered was taken for a state")
    }

    @Test
    func aSleepingReaderKeepsActionsAndFoldsThemOnWaking() async {
        let relations = Relations([Self.batch([1])])
        let reader = Self.reader(relations)
        await reader.refresh()
        let published = Mutex(0)
        let cancellable = reader.snapshotPublisher.dropFirst().sink { _ in
            published.withLock { $0 += 1 }
        }

        reader.sleep()
        await reader.ingest(rawEventJSONs: Self.batch([1, 2]))
        #expect(published.withLock { $0 } == 0, "a post nobody can see was folded")

        reader.wake()
        cancellable.cancel()

        #expect(published.withLock { $0 } == 1)
        #expect(reader.snapshot.seq == 2)
        #expect(relations.readCount == 1, "waking read what the subscription had already delivered")
    }

    @Test
    func aReadThatFailsAfterFindingAGapKeepsWhatItFound() async {
        struct LoadFailure: Error { }
        let calls = Mutex(0)
        let batch = Self.batch([1, 3])
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID,
                                          load: { _ in
                                              let index = calls.withLock { value in
                                                  value += 1
                                                  return value - 1
                                              }
                                              guard index == 0 else { throw LoadFailure() }
                                              return batch
                                          },
                                          wait: Self.never)

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: [2]))
        #expect(Self.numbers(reader)["n"] == 3)
    }

    // MARK: - Writing

    @Test
    func nextSeqStartsAtOneOnAnUntouchedPost() async throws {
        let reader = Self.reader(Relations([[]]))

        await reader.refresh()

        #expect(try Self.nextSeq(reader) == 1)
    }

    @Test
    func nextSeqFollowsTheHighestSeen() async throws {
        let reader = Self.reader(Relations([Self.batch([1, 2, 3])]))

        await reader.refresh()

        #expect(try Self.nextSeq(reader) == 4)
    }

    @Test
    func nextSeqCountsFromTheHighestSeenNotTheCount() async throws {
        // After a permanent gap the next action must not reuse a number that
        // an unread action already holds, so it follows the highest `seq`
        // rather than how many actions were read.
        let reader = Self.reader(Relations([Self.batch([1, 3])]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: [2]))
        #expect(try Self.nextSeq(reader) == 4)
    }

    @Test
    func nextSeqIsOneBeforeAnythingIsRead() throws {
        let reader = Self.reader(Relations([Self.batch([1, 2])]))
        #expect(try Self.nextSeq(reader) == 1)
    }

    // MARK: - Live ingestion

    @Test
    func aLiveActionIsFoldedWithoutARefetch() async {
        let relations = Relations([Self.batch([1, 2])])
        let reader = Self.reader(relations)
        await reader.refresh()

        await reader.ingest(rawEventJSONs: Self.batch([3]))

        #expect(reader.snapshot.readiness == .ready)
        #expect(reader.snapshot.seq == 3)
        // Still one read: the subscription carried the action itself, so
        // there was nothing to go and fetch.
        #expect(relations.readCount == 1)
    }

    @Test
    func aRepeatedDeliveryDoesNotRepublish() async {
        // Deliveries repeat — after a lag reset, and when a late key lets an
        // event decrypt. Republishing an identical snapshot would redraw the
        // app for no reason.
        let reader = Self.reader(Relations([Self.batch([1])]))
        await reader.refresh()

        var published = 0
        let cancellable = reader.snapshotPublisher.dropFirst().sink { _ in published += 1 }
        defer { cancellable.cancel() }

        await reader.ingest(rawEventJSONs: Self.batch([1]))

        #expect(published == 0)
    }

    @Test
    func aLiveActionThatOpensAGapTriggersTheAuthoritativeRead() async {
        // Receiving seq 4 while holding only 1 does not mean 4 is wrong — it
        // means 2 and 3 exist and were never read. Folding without them would
        // publish a state built on a hole.
        let relations = Relations([Self.batch([1]), Self.batch([1, 2, 3, 4])])
        let reader = Self.reader(relations)
        await reader.refresh()
        #expect(relations.readCount == 1)

        await reader.ingest(rawEventJSONs: Self.batch([4]))

        #expect(relations.readCount == 2)
        #expect(reader.snapshot.readiness == .ready)
        #expect(reader.snapshot.seq == 4)
    }

    // MARK: - Redaction

    /// One action as the relations FFI delivers it AFTER redaction: the type
    /// survives, the content — and with it `seq` and the relation — does not.
    private static func redactedAction(_ eventID: String) -> String {
        """
        {"type":"com.spiral.app.action","event_id":"\(eventID)","sender":"@a:spiral.md",
         "origin_server_ts":100,"content":{},
         "unsigned":{"redacted_because":{"type":"m.room.redaction","sender":"@a:spiral.md"}}}
        """
    }

    @Test
    func aRedactedActionExplainsTheHoleItLeaves() async {
        // Redaction strips the content, and `seq` lived there. Without
        // counting it the post would load for ever, waiting on an event that
        // is provably gone.
        let batch = Self.batch([1, 3]) + [Self.redactedAction("$gone")]
        let reader = Self.reader(Relations([batch]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .ready)
    }

    @Test
    func oneRedactionDoesNotExplainTwoHoles() async {
        let batch = Self.batch([1, 4]) + [Self.redactedAction("$gone")]
        let reader = Self.reader(Relations([batch]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: [2, 3]))
    }

    /// The reader remembers and counts at most 2,000 redacted actions, as the
    /// shared Rust crate's `MAX_REDACTED_ACTIONS`: a send-then-redact loop
    /// must not grow a reader for good. Past the bound a redaction still takes
    /// its action out, but explains no hole.
    @Test
    func aReaderCountsAtMost2000Redactions() async {
        let bound = 2000
        let redactions = { (count: Int) in (1...count).map { Self.redactedAction("$gone\($0)") } }

        // A hole of 2,000 numbers: 2,000 redactions explain it.
        let within = Self.reader(Relations([Self.batch([1, bound + 2])]))
        await within.refresh()
        await within.ingest(rawEventJSONs: redactions(bound))
        #expect(within.snapshot.readiness == .ready)

        // A hole of 2,001: the 2,001st redaction is neither counted nor kept.
        // `/relations` lists a redacted action no more: the reads after the
        // first leave `$newest` out.
        let newest = Self.rawAction("$newest", ts: 1_000_000, seq: 2, n: -1)
        let past = Self.reader(Relations([Self.batch([1, bound + 4]) + [newest], Self.batch([1, bound + 4])]))
        await past.refresh()
        await past.ingest(rawEventJSONs: redactions(bound + 1))
        #expect(past.snapshot.readiness == .partial(missing: Array(3...66)))
        #expect(Self.numbers(past) == ["n": -1])

        // Past the bound a redaction still takes its action out.
        await past.ingest(rawEventJSONs: [Self.redactedAction("$newest")])
        #expect(Self.numbers(past) == ["n": bound + 4])
    }

    /// With 2,000 redactions already counted, a redacted `m.room.encrypted`
    /// that arrives before its action still takes the action out when it
    /// comes, but is neither counted nor kept (the crate's `count_redaction`).
    @Test
    func aRedactionThatCameFirstAtTheBoundIsNotCounted() async {
        let bound = 2000
        let reader = Self.reader(Relations([Self.batch([1, bound + 4])]))
        await reader.refresh()
        await reader.ingest(rawEventJSONs: (1...bound).map { Self.redactedAction("$gone\($0)") })

        await reader.ingest(rawEventJSONs: [Self.redactedUndecrypted("$late")])
        #expect(reader.knownActionCount == 2)
        await reader.ingest(rawEventJSONs: [Self.rawAction("$late", ts: 1_000_000, seq: 2, n: -7)])

        #expect(reader.knownActionCount == 2, "its redaction came first, so it is not let in")
        #expect(Self.numbers(reader) == ["n": bound + 4], "its redaction came first, so it is out")
    }

    @Test
    func thesameRedactionDeliveredTwiceCountsOnce() async {
        // Deliveries repeat. Counting a redaction twice would forgive a hole
        // that nothing explains.
        let redaction = Self.redactedAction("$gone")
        let reader = Self.reader(Relations([Self.batch([1, 4]) + [redaction, redaction]]))

        await reader.refresh()

        #expect(reader.snapshot.readiness == .partial(missing: [2, 3]))
    }

    @Test
    func redactingTheNewestActionRevertsIt() async {
        // The newest action is the fold's base, so honouring its redaction is
        // what makes "delete my action" mean anything.
        let reader = Self.reader(Relations([Self.batch([1, 2])]))
        await reader.refresh()
        #expect(Self.numbers(reader) == ["n": 2])

        await reader.ingest(rawEventJSONs: [Self.redactedAction("$e2")])

        #expect(Self.numbers(reader) == ["n": 1])
    }

    @Test
    func redactingAnOlderActionChangesNothing() async {
        // Later actions already carry a state that includes its effect, so
        // there is nothing left to undo.
        let reader = Self.reader(Relations([Self.batch([1, 2])]))
        await reader.refresh()

        await reader.ingest(rawEventJSONs: [Self.redactedAction("$e1")])

        #expect(Self.numbers(reader) == ["n": 2])
    }

    @Test
    func aLaterShortReadDoesNotUndoACompletePicture() async {
        // The cache can answer a second read from a subset (design § 3.15).
        // Knowledge accumulates so that a short answer cannot walk a complete
        // post backwards into a gap.
        let relations = Relations([Self.batch([1, 2, 3]), Self.batch([1])])
        let reader = Self.reader(relations)
        await reader.refresh()
        #expect(reader.snapshot.readiness == .ready)

        await reader.refresh()

        #expect(reader.snapshot.readiness == .ready)
        #expect(reader.snapshot.seq == 3)
    }

    // MARK: - D14: a redaction is for good (W9 § 6.8, decided 2026-12-02)

    struct RedactionVector {
        var name: String
        var events: [String]
        var state: String
        /// Empty for complete.
        var gaps: [Int]
        /// Absorbed in the order listed only (`in_order`), not in every order.
        var inOrder = false
    }

    /// `decided` D14: a reader that absorbs these one by one, in any order,
    /// ends with this state and these gaps. (The vectors' `known` is not
    /// asserted: the state and the gaps already say which actions are held.)
    private static let redactionVectors: [RedactionVector] = [
        RedactionVector(name: "D14 a redaction is for good: a copy from before it changes nothing",
              events: [#"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":1,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,"op":{"set":{"path":"a","value":1}}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$2","sender":"@a:x","origin_server_ts":2,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":2,"op":{"set":{"path":"b","value":1}}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":1,"content":{},"unsigned":{"redacted_because":{}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":1,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,"op":{"set":{"path":"a","value":1}}}}"#],
              state: #"{"b":1}"#,
              gaps: []),
        RedactionVector(name: "D14 a redacted action's copy hides no other hole",
              events: [#"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":1,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,"op":{"set":{"path":"a","value":1}}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":1,"content":{},"unsigned":{"redacted_because":{}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":1,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,"op":{"set":{"path":"a","value":1}}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$2","sender":"@a:x","origin_server_ts":2,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":2,"op":{"set":{"path":"b","value":1}}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$4","sender":"@a:x","origin_server_ts":4,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":4,"op":{"set":{"path":"c","value":1}}}}"#],
              state: #"{"b":1,"c":1}"#,
              gaps: [1, 3]),
        RedactionVector(name: "D14 a redacted event that is not an action (an undecrypted m.room.encrypted) forgives no hole",
              events: [#"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":1,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,"op":{"set":{"path":"a","value":1}}}}"#,
               #"{"type":"m.room.encrypted","event_id":"$2","sender":"@a:x","origin_server_ts":2,"content":{},"unsigned":{"redacted_because":{}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$3","sender":"@a:x","origin_server_ts":3,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":3,"op":{"set":{"path":"c","value":1}}}}"#],
              state: #"{"a":1,"c":1}"#,
              gaps: [2]),
        RedactionVector(name: "D14 an action known, then redacted as m.room.encrypted, is taken out",
              events: [#"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":1,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,"op":{"set":{"path":"a","value":1}}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$2","sender":"@a:x","origin_server_ts":2,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":2,"op":{"set":{"path":"b","value":1}}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$3","sender":"@a:x","origin_server_ts":3,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":3,"op":{"set":{"path":"c","value":1}}}}"#,
               #"{"type":"m.room.encrypted","event_id":"$2","sender":"@a:x","origin_server_ts":2,"content":{},"unsigned":{"redacted_because":{}}}"#],
              state: #"{"a":1,"c":1}"#,
              gaps: [],
              inOrder: true),
        RedactionVector(name: "D14 redacted as m.room.encrypted first, the action known later, is taken out",
              events: [#"{"type":"m.room.encrypted","event_id":"$2","sender":"@a:x","origin_server_ts":2,"content":{},"unsigned":{"redacted_because":{}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":1,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,"op":{"set":{"path":"a","value":1}}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$2","sender":"@a:x","origin_server_ts":2,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":2,"op":{"set":{"path":"b","value":1}}}}"#,
               #"{"type":"com.spiral.app.action","event_id":"$3","sender":"@a:x","origin_server_ts":3,"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":3,"op":{"set":{"path":"c","value":1}}}}"#],
              state: #"{"a":1,"c":1}"#,
              gaps: [],
              inOrder: true)
    ]

    @Test
    func aRedactionIsForGoodInAnyArrivalOrder() async {
        // A copy of an action read after its redaction — a relations read from
        // before it, a cache, a re-delivery — brought it back, and its `seq`
        // then hid another hole while the redaction was still counted.
        for vector in Self.redactionVectors {
            let state = Self.numbers(ofJSON: vector.state)
            for order in vector.inOrder ? [vector.events] : Self.permutations(of: vector.events) {
                let reader = Self.reader(Relations([[]]))
                await reader.refresh()
                for event in order {
                    await reader.ingest(rawEventJSONs: [event])
                }
                #expect(Self.numbers(reader) == state, "\(vector.name)")
                #expect(reader.snapshot.readiness == (vector.gaps.isEmpty ? .ready : .partial(missing: vector.gaps)), "\(vector.name)")
            }
        }
    }

    private static func permutations(of items: [String]) -> [[String]] {
        guard items.count > 1 else { return [items] }
        return items.indices.flatMap { index in
            var rest = items
            let first = rest.remove(at: index)
            return permutations(of: rest).map { [first] + $0 }
        }
    }

    // MARK: - A redacted action in an encrypted room (open check, 2026-12-02)

    /// A redacted action in an encrypted room is `m.room.encrypted` with no
    /// content on a phone that never decrypted it (dev stack, 2026-12-02).
    private static func redactedUndecrypted(_ eventID: String) -> String {
        """
        {"type":"m.room.encrypted","event_id":"\(eventID)","sender":"@a:spiral.md",
         "origin_server_ts":100,"content":{},
         "unsigned":{"redacted_because":{"type":"m.room.redaction","sender":"@a:spiral.md"}}}
        """
    }

    @Test
    func aRedactedUndecryptedEventCountsOnlyOnceItsActionIsKnown() async {
        // It may have been any message, so it forgives no hole by itself, as
        // the shared Rust fold reads it (W9 § 6.8, round 2). Against an action
        // this post knows, it is that action's redaction, in either order.
        let reader = Self.reader(Relations([Self.batch([1, 3])]))
        await reader.refresh()

        await reader.ingest(rawEventJSONs: [Self.redactedUndecrypted("$e2")])
        #expect(reader.snapshot.readiness == .partial(missing: [2]), "a redacted UTD forgave a hole")

        await reader.ingest(rawEventJSONs: [Self.rawAction("$e2", ts: 200, seq: 2, n: 2)])
        #expect(reader.snapshot.readiness == .ready)
        #expect(Self.numbers(reader) == ["n": 3])
        #expect(reader.snapshot.seq == 3)
    }

    @Test
    func aRedactedUndecryptedEventOfAKnownActionTakesItOut() async {
        let reader = Self.reader(Relations([Self.batch([1, 2, 3])]))
        await reader.refresh()

        await reader.ingest(rawEventJSONs: [Self.redactedUndecrypted("$e3")])

        #expect(Self.numbers(reader) == ["n": 2])
        #expect(reader.snapshot.readiness == .ready)
    }

    // MARK: - No verdict before a read (round 2, H1)

    @Test
    func aRedactionBeforeTheFirstReadPublishesNoVerdict() async {
        // «No actions yet» and «not read yet» must never look the same: a
        // redaction heard while `/relations` is still answering said `ready`
        // on an empty state, and an app could write on it.
        let reader = Self.reader(Relations([Self.batch([1, 2])]))

        await reader.ingest(rawEventJSONs: [Self.redactedAction("$gone"), Self.redactedUndecrypted("$e1")])
        #expect(reader.snapshot.readiness == .loading)

        await reader.refresh()
        #expect(reader.snapshot.readiness == .ready)
        #expect(Self.numbers(reader) == ["n": 2])
    }

    @Test
    func aRedactionAfterAFailedReadPublishesNoVerdict() async {
        let reader = SpiralAppStateReader(postEventID: "$post", ownUserID: Self.ownUserID, load: { _ in throw ReadTestError.unreachable }, wait: Self.never)
        await reader.refresh()
        #expect(reader.snapshot.readiness == .failed)

        await reader.ingest(rawEventJSONs: [Self.redactedAction("$gone")])

        #expect(reader.snapshot.readiness == .failed)
    }

    private enum ReadTestError: Error { case unreachable }

    // MARK: - Catching up (plan item for 1.0.4)

    /// A hole, then the fuller fold the retry finds: both from re-reading the
    /// post's history, so both are marked, and the post moves to them without
    /// playing the moves as if they happened now.
    @Test
    func aRetryAfterAPartialReadPublishesAsCatchingUp() async {
        let reader = Self.reader(Relations([Self.batch([1, 3]), Self.batch([1, 2, 3])]))
        let seen = Mutex<[(SpiralAppStateReader.Readiness, Bool)]>([])
        let cancellable = reader.snapshotPublisher.dropFirst().sink { snapshot in
            seen.withLock { $0.append((snapshot.readiness, snapshot.catchUp)) }
        }

        await reader.refresh()
        cancellable.cancel()

        let published = seen.withLock { $0 }
        #expect(published.map(\.0) == [.partial(missing: [2]), .ready])
        let allMarked = published.allSatisfy { $0.1 }
        #expect(allMarked, "a re-read was pushed as if it were happening now")
    }

    /// One action heard while the post is on screen: live, unmarked.
    @Test
    func aLiveActionPublishesUnmarked() async {
        let reader = Self.reader(Relations([Self.batch([1])]))
        await reader.refresh()
        #expect(reader.snapshot.catchUp)

        await reader.ingest(rawEventJSONs: Self.batch([2]))

        #expect(reader.snapshot.seq == 2)
        #expect(!reader.snapshot.catchUp)
    }

    /// What came while nobody was looking is folded on waking: it happened
    /// before the reader looked again, so it is marked.
    @Test
    func actionsFoldedOnWakingPublishAsCatchingUp() async {
        let reader = Self.reader(Relations([Self.batch([1])]))
        await reader.refresh()
        await reader.ingest(rawEventJSONs: Self.batch([2]))
        #expect(!reader.snapshot.catchUp)

        reader.sleep()
        await reader.ingest(rawEventJSONs: Self.batch([3]))
        reader.wake()

        #expect(reader.snapshot.seq == 3)
        #expect(reader.snapshot.catchUp)
    }

    /// A live action whose `seq` opens a hole sends the reader back to the
    /// relations; what that re-read folds is history, so it is marked.
    @Test
    func aGapFilledByAReReadPublishesAsCatchingUp() async {
        let relations = Relations([Self.batch([1]), Self.batch([1, 2, 3])])
        let reader = Self.reader(relations)
        await reader.refresh()

        await reader.ingest(rawEventJSONs: [Self.batch([3])[0]])

        #expect(relations.readCount == 2)
        #expect(reader.snapshot.readiness == .ready)
        #expect(reader.snapshot.catchUp)
    }

    /// A hole that never closes (an action whose key never came, someone who
    /// joined after the game started): a live action is pushed at once and
    /// unmarked, or the post would never animate a move again (review round
    /// 1, HIGH); the read it asks for waits out the crate's cool-down, and
    /// finding nothing older is not catching up.
    @Test
    func aLiveActionOnAPostWithALastingHoleIsUnmarked() async {
        let relations = Relations([Self.batch([1, 3]), Self.batch([1, 3]), Self.batch([1, 3, 4])])
        let reader = Self.reader(relations)
        await reader.refresh()
        #expect(reader.snapshot.readiness == .partial(missing: [2]))
        #expect(relations.readCount == 2)

        await reader.ingest(rawEventJSONs: Self.batch([4]))

        #expect(relations.readCount == 2, "the live action's read did not wait the cool-down")
        #expect(reader.snapshot.seq == 4)
        #expect(reader.snapshot.readiness == .partial(missing: [2]))
        #expect(!reader.snapshot.catchUp, "a live move on a post with a lasting hole was marked as catching up")

        await reader.runScheduleForTesting(waitingAtMost: 30)

        // The refresh after the cool-down: a read that finds the live action, and its gap read, which finds no more.
        #expect(relations.readCount == 4, "the live action did not send the reader back to the relations")
        #expect(!reader.snapshot.catchUp)
    }

    // MARK: - Cut by a live action (review of lane BO)

    /// The crate takes an action past the bound as no change to what is
    /// known, only a cut: the post must still say it is partial, or a write
    /// is refused as «full» on a post that looks whole.
    ///
    /// `absorb` reports the cut itself (SDK spiral.14), so it is published
    /// once, with nothing folded twice to find it.
    @Test
    func aLiveActionPastTheBoundCutsAReadyPost() async {
        let bound = SpiralAppStateReader.maxKnownActions
        let reader = Self.reader(Relations([Self.batch(Array(1...bound))]))
        await reader.refresh()
        #expect(reader.snapshot.readiness == .ready)
        let published = Mutex<[SpiralAppStateReader.Readiness]>([])
        let cancellable = reader.snapshotPublisher.dropFirst().sink { snapshot in
            published.withLock { $0.append(snapshot.readiness) }
        }

        await reader.ingest(rawEventJSONs: Self.batch([bound + 1]))
        await reader.runScheduleForTesting()
        cancellable.cancel()

        #expect(published.withLock { $0 } == [.partial(missing: [])], "a cut was published other than once")
        #expect(reader.snapshot.readiness == .partial(missing: []))
        #expect(reader.snapshot.seq == bound, "the 2,001st is out")
    }

    @Test
    func aLiveActionPastTheBoundCutsASleepingPostOnWaking() async {
        let bound = SpiralAppStateReader.maxKnownActions
        let reader = Self.reader(Relations([Self.batch(Array(1...bound))]))
        await reader.refresh()
        reader.sleep()
        let folds = reader.foldCount

        await reader.ingest(rawEventJSONs: Self.batch([bound + 1]))
        #expect(reader.foldCount == folds, "a post nobody is looking at was folded")
        #expect(reader.snapshot.readiness == .ready)

        reader.wake()
        await reader.reading?.value

        #expect(reader.snapshot.readiness == .partial(missing: []))
        #expect(reader.snapshot.catchUp)
    }

    /// «Kept but not folded»: a post off screen folds what came once, on
    /// waking, not on every delivery.
    @Test
    func aSleepingReaderFoldsNothingUntilItWakes() async {
        let reader = Self.reader(Relations([Self.batch([1])]))
        await reader.refresh()
        reader.sleep()
        let folds = reader.foldCount

        await reader.ingest(rawEventJSONs: Self.batch([2]))
        await reader.ingest(rawEventJSONs: Self.batch([3]))
        await reader.ingest(rawEventJSONs: Self.batch([3]))
        #expect(reader.foldCount == folds)

        reader.wake()

        #expect(reader.foldCount == folds + 1)
        #expect(reader.snapshot.seq == 3)
    }

    // MARK: - The card's line

    /// The newest action's line, for the language the app is shown in: the
    /// crate picks it from the languages the post wrote (W9 § 4.9), and the
    /// reader asks for the app's own.
    @Test
    func theCardLineIsInTheAppsLanguage() async {
        let language = SpiralAppMount.appLanguage
        let other = language == "zz" ? "zy" : "zz"
        let raw = """
        {"type":"com.spiral.app.action","event_id":"$e1","sender":"@a:spiral.md","origin_server_ts":100,
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,
                    "op":{"set":{"path":"n","value":1}},
                    "summary":{"line":{"\(other)":"theirs","\(language)":"mine"}}}}
        """
        let reader = Self.reader(Relations([[raw]]))

        await reader.refresh()

        #expect(reader.snapshot.summary?.line == "mine")
        #expect(reader.snapshot.summary?.writer == "@a:spiral.md")
    }
}

private extension SpiralAppStateReader {
    /// What a refresh is to a test: the post shown, or once shown the person
    /// asking for it, and every read of the refresh that follows, its waits
    /// run at once.
    func refresh() async {
        if isShown {
            await tell(.personAsked)?.value
        } else {
            wake()
            await reading?.value
        }
        await runScheduleForTesting()
    }
}
