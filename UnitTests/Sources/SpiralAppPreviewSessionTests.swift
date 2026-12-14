//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 4.8): a preview must behave like a
// post and publish like nothing.
//
// The owner publishes, so an artifact runs before it is a post. The whole value
// of that is rehearsal: if a preview were more forgiving than a post, an author
// would learn nothing from it, and the first person to find the difference
// would be someone in the room.
//
// AGENT-PLATFORM (1.0.4, I2 on iOS): a preview folds through the shared Rust
// crate as a post does; operations travel as the JSON an app writes.
//

import Foundation
@testable import Spiral
import Testing

@MainActor
struct SpiralAppPreviewSessionTests {
    // MARK: - It behaves like a post

    @Test
    func anOperationChangesTheStateItReads() async {
        let session = Self.session()

        _ = await session.apply(operationJSON: #"{"incr":{"path":["count"],"by":1}}"#, summaryJSON: nil)
        _ = await session.apply(operationJSON: #"{"incr":{"path":["count"],"by":2}}"#, summaryJSON: nil)

        #expect(session.snapshot.stateJSON == #"{"count":3}"#)
    }

    @Test
    func everyWriteAdvancesTheSequence() async {
        let session = Self.session()

        #expect(session.snapshot.seq == 0)
        _ = await session.apply(operationJSON: #"{"set":{"path":["a"],"value":"x"}}"#, summaryJSON: nil)
        #expect(session.snapshot.seq == 1)
    }

    @Test
    func itIsReadyImmediately() {
        // A post can be `loading` while its actions are read. A preview has no
        // history to be incomplete about, and an app that had to wait for one
        // would be waiting for ever.
        #expect(Self.session().snapshot.readiness == .ready)
    }

    @Test
    func itMeetsTheSameBudgetAPostWould() async {
        // The point of the preview. An app that only grows bricks its post once
        // published; the author should hit that wall on their own screen, while
        // they can still change the app.
        let session = Self.session()
        let result = await session.apply(operationJSON: Self.blob, summaryJSON: nil)

        guard case .failure(let error) = result else {
            Issue.record("a preview accepted a state no post could carry")
            return
        }
        #expect(error.bridgeCode == SpiralAppPostError.stateTooLarge.bridgeCode)
    }

    @Test
    func itRefusesWhatEveryReaderWouldIgnoreAsAPostWould() async {
        let session = Self.session()
        _ = await session.apply(operationJSON: #"{"set":{"path":["n"],"value":9007199254740991}}"#, summaryJSON: nil)

        // The number rule (W9 § 6.8): a fraction, or a number past 2^53, is no action.
        let fraction = await session.apply(operationJSON: #"{"incr":{"path":["n"],"by":0.5}}"#, summaryJSON: nil)
        let past = await session.apply(operationJSON: #"{"set":{"path":["m"],"value":1e308}}"#, summaryJSON: nil)
        let fractionInSummary = await session.apply(operationJSON: #"{"incr":{"path":["m"],"by":1}}"#, summaryJSON: #"{"x":0.5}"#)
        // The crate's summary bound, 32 levels (`MAX_VALUE_DEPTH`): one past it.
        let deep = String(repeating: "[", count: 32) + "1" + String(repeating: "]", count: 32)
        let deepSummary = await session.apply(operationJSON: #"{"incr":{"path":["m"],"by":1}}"#, summaryJSON: #"{"x":\#(deep)}"#)

        for result in [fraction, past, fractionInSummary, deepSummary] {
            if case .failure(.notApplicable) = result { } else { Issue.record("a preview accepted a write no reader applies") }
        }
        #expect(session.snapshot.stateJSON == #"{"n":9007199254740991}"#)
    }

    /// As in a post: `by.<userId>` is that user's alone (the crate's `prepareWrite`).
    @Test
    func itRefusesAWriteIntoSomeoneElsesNamespaceAsAPostWould() async {
        let session = Self.session()

        let theirs = await session.apply(operationJSON: #"{"set":{"path":["by","@other:spiral.md","v"],"value":1}}"#, summaryJSON: nil)
        let mine = await session.apply(operationJSON: #"{"set":{"path":["by","@author:spiral.md","v"],"value":1}}"#, summaryJSON: nil)

        if case .failure(.notOwner) = theirs { } else { Issue.record("a preview wrote into someone else's namespace") }
        if case .failure = mine { Issue.record("a preview refused its own namespace") }
        #expect(session.snapshot.stateJSON == #"{"by":{"@author:spiral.md":{"v":1}}}"#)
    }

    /// Both wrong: the summary is read before the write is prepared, as a post
    /// reads it (P6), so the preview refuses it for its summary too.
    @Test
    func aWriteWhoseOperationAndSummaryAreBothWrongIsRefusedForItsSummary() async {
        let session = Self.session()
        _ = await session.apply(operationJSON: #"{"set":{"path":["keep"],"value":"me"}}"#, summaryJSON: nil)

        let result = await session.apply(operationJSON: #"{"set":{"path":["by","@other:spiral.md","vote"],"value":"A"}}"#,
                                         summaryJSON: "[1]", touched: true)

        if case .failure(.notApplicable) = result { } else {
            Issue.record("refused for its operation, not its summary: \(result)")
        }
        #expect(session.snapshot.stateJSON == #"{"keep":"me"}"#)
        #expect(session.snapshot.seq == 1, "a refused write was counted")
        // Nothing was written: the next write takes the next sequence number.
        _ = await session.apply(operationJSON: #"{"set":{"path":["next"],"value":1}}"#, summaryJSON: nil)
        #expect(session.snapshot.seq == 2)
    }

    @Test
    func arefusedWriteLeavesTheStateAlone() async {
        let session = Self.session()
        _ = await session.apply(operationJSON: #"{"set":{"path":["keep"],"value":"me"}}"#, summaryJSON: nil)

        _ = await session.apply(operationJSON: Self.blob, summaryJSON: nil)

        #expect(session.snapshot.stateJSON == #"{"keep":"me"}"#)
        #expect(session.snapshot.seq == 1, "a refused write was counted")
    }

    // MARK: - It publishes like nothing

    @Test
    func itSaysPlainlyThatItIsNotAPost() {
        // An app is not asked to care, but anything that persists against this
        // instance id would be writing against a post that does not exist.
        let context = Self.session().context

        #expect(context["instanceId"] as? String == "preview")
        #expect(context["isPreview"] as? Bool == true)
    }

    @Test
    func itAnswersTheSameBridgeCallsAPostDoes() async {
        // One implementation serves both, so an app cannot tell which it is
        // running in — which is what makes the rehearsal worth anything.
        let session = Self.session()
        let touched = SpiralAppActivation.touched()

        let written = await session.answer(method: SpiralAppCapability.stateSharedWrite.rawValue,
                                           args: Data(#"{"op":{"incr":{"path":["n"],"by":4}}}"#.utf8),
                                           activation: touched)
        let read = await session.answer(method: SpiralAppCapability.stateSharedRead.rawValue, args: Data(), activation: touched)

        #expect(written.contains("\"ok\""))
        #expect(read.contains("\"n\""))
    }

    @Test
    func aCapabilityItWasNotGrantedIsRefused() async {
        let refused = await Self.session().answer(method: "chat.messages.read", args: Data(), activation: .touched())

        #expect(refused.contains("rejected"))
    }

    // MARK: - Helpers

    /// A `set` of a string past the budget every post's state is held to
    /// (16 KiB, the crate's `MAX_STATE_BYTES`).
    private static let blob = #"{"set":{"path":["blob"],"value":""# + String(repeating: "x", count: 16 * 1024 + 1) + #""}}"#

    private static func session() -> SpiralAppPreviewSession {
        SpiralAppPreviewSession(userID: "@author:spiral.md",
                                members: ["members": [], "count": 1])
    }
}
