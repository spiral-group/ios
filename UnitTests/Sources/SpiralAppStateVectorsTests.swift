//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, I2 on iOS, W9 § 7 and § 11): every section of
// `W9-state-fold-vectors.json`, run through the SDK's own Swift bindings of the
// shared crate `spiral-app-state` — the file the crate runs in `cargo test`
// (`crates/spiral-app-state/tests/vectors.rs`) and Android runs on a device
// (`SpiralAppStateVectorsTest.kt`), whose routes these follow. Where the FFI
// has no route of its own the case goes another way through it:
// - `operation`: the case's state is built from actions, the op applied as a
//   pending write on the next `seq` (`echoState`); its owner is what
//   `prepareWrite` refuses (`NotOwner`) for which user.
// - `decided`'s held readers (`answerable_for`, `echo`, `prepare_for`): a
//   reader that absorbed the events one by one, asked through
//   `answerableAfterOwn` (the reader is that user's), `echoState` and
//   `prepareWrite`, with the writes on the way as `SpiralPendingWrite`s.
// - `summary_depth`: through `spiralBuildAction`, the summary read back by
//   `spiralParseAction`; `artifact`: `spiralPostArtifactOpens`.
// - `size`: the byte count through `spiralPrivateStateFits` at the budget's
//   edge; the encoded text through a `set` action where the value is within
//   the number rule (the FFI reads no other number from an action).
// - `content_bytes`: the measure through `spiralParseAction` at the 32,768-byte
//   edge, for contents within the number rule. The four beyond it are no action
//   at any size, so they have no route: counted and named.
// - `bucket`: the crate's `SpiralTokenBucket`, and the presets the app takes
//   for the cases named after them: `spiralPostWriteBucket`, and the haptics
//   bucket inside `SpiralPostTouches` (P6), which `SpiralAppActivation` asks.
// - `post-touches-vectors.json` (P6): `SpiralPostTouchesVectorsTests` below.
// - `own_write`: the reader of the write's user, asked `settleOwnWrite` and
//   its answer taken through the app's `SpiralAppLostWrite`, the type the
//   post session acts on (1.0.4, lane CD).
// - `lost_write_redaction`: `spiralIsLostWriteRedaction` (Q4); the app redacts
//   a lost write under `spiralLostWriteRedactionReason` and hides nothing itself.
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@Suite
struct SpiralAppStateVectorsTests {
    // MARK: - Sections

    @Test
    func foldVectors() throws {
        try each("fold", count: 53, checkFoldInAnyOrder)
    }

    @Test
    func decidedVectors() throws {
        try each("decided", count: 140) { item in
            if item["line"] != nil {
                try checkLine(item, wanted: item["expect"]?["line"])
            } else if let push = item["push"] {
                try checkPush(push, wanted: item["expect"])
            } else if ["answerable_for", "echo", "prepare_for"].contains(where: { item[$0] != nil }) {
                try inAnyOrder(item, checkHeldReader)
            } else if let countdown = item["countdown_to"] {
                try checkCountdown(countdown, wanted: item["expect"]?["countdown_ms"])
            } else {
                try checkFoldInAnyOrder(item)
            }
        }
    }

    @Test
    func parseVectors() throws {
        try each("parse", count: 28) { item in
            let event = try item.require("event").stringValue()
            let wanted = try item.require("expect")
            guard let action = spiralParseAction(rawEvent: event, postId: Self.post) else {
                try check("refused", wanted.isNull, true)
                return
            }
            try check("read, wanted refused", wanted.isNull, false)
            try check("event_id", action.eventId, wanted.require("event_id").stringValue())
            try check("sender", action.sender, wanted.require("sender").stringValue())
            try check("ts", Int64(action.originServerTs), wanted.require("ts").int64Value())
            try check("seq", Int64(action.seq), wanted.require("seq").int64Value())
            try check("has_state", action.hasState, wanted.require("has_state").boolValue())
            try check("mentions", action.mentions, wanted.require("mentions").strings())
            try checkJSON("op", action.opJson ?? "null", wanted.require("op"))
            // The summary the FFI hands out is the reader's: one that absorbed this action alone.
            let summary = reader(of: [event]).snapshot(language: "en").summary
            try check("line", summary?.line, wanted["line"]?.text)
            try check("countdown_ms", summary?.countdownToMs, wanted["countdown_ms"]?.int64OrNil)
        }
    }

    @Test
    func operationVectors() throws {
        try each("operation", count: 55) { item in
            let wanted = try item.require("expect")
            let owner = wanted["owner"]?.text
            let operation = try item.require("op").raw
            let state = try item.require("state")
            let post = try stateOf(state, ownUser: owner.flatMap { $0.isEmpty ? nil : $0 } ?? Self.me)
            let next = try UInt32(state.members().count + 1)
            let echo: String?
            do {
                echo = try post.echoState(pending: [SpiralPendingWrite(opJson: operation, seq: next, isResend: false, transactionId: Self.transactionID,
                                                                    mentions: [], answers: [])])
            } catch SpiralWriteRefusal.NotAnOperation {
                echo = nil
            }
            try check("parses", echo != nil, wanted.require("parses").boolValue())
            guard let echo else { return }
            // Nobody may write `by` itself: the fold refuses it whoever writes,
            // so the echo keeps the state the case starts from.
            if owner == "" {
                try checkJSON("state (refused)", echo, state)
            } else {
                try checkJSON("state", echo, wanted.require("state"))
            }
            try check("its owner may write it", refusesAsNotOwner(post, operation), owner == "")
            if owner != nil {
                try check("another may not", refusesAsNotOwner(stateOf(state, ownUser: Self.other), operation), true)
            }
        }
    }

    @Test
    func sizeVectors() throws {
        try each("size", count: 31) { item in
            let json = try item.require("json").stringValue()
            let encoded = try item.require("encoded").stringValue()
            let bytes = try Int(item.require("bytes").int64Value())
            try check("bytes of encoded", encoded.utf8.count, bytes)
            // {"p":"x…","v":<json>} is 13 + padding + bytes long: it fits at the budget, not one byte past it.
            let padding = Self.maxStateBytes - 13 - bytes
            try check("fits at the edge", spiralPrivateStateFits(stateJson: "{\"p\":\"\(String(repeating: "x", count: padding))\",\"v\":\(json)}"), true)
            try check("not past it", spiralPrivateStateFits(stateJson: "{\"p\":\"\(String(repeating: "x", count: padding + 1))\",\"v\":\(json)}"), false)
            if try RawJSON.parse(json).isWithinNumberRule {
                let post = SpiralAppPostState(postEventId: Self.post, ownUserId: Self.me)
                _ = post.absorb(rawEvents: [action("$1", seq: 1, operation: "{\"set\":{\"path\":\"v\",\"value\":\(json)}}")])
                try check("encoded", post.snapshot(language: "en").stateJson, "{\"v\":\(encoded)}")
            }
        }
    }

    @Test
    func contentBytesVectors() throws {
        let cases = try section("content_bytes")
        #expect(cases.count == 7)
        let base: [(String, String)] = [("m.relates_to", "{\"rel_type\":\"m.reference\",\"event_id\":\"\(Self.post)\"}"), ("seq", "1")]
        let baseWeight = try weight(of: base)
        var unreachable: [String] = []
        var failures: [String] = []
        for item in cases {
            let json = try item.require("content_json").stringValue()
            let content = try RawJSON.parse(json)
            guard content.isWithinNumberRule else {
                unreachable.append(json)
                continue
            }
            let wanted = try Int(item.require("bytes").int64Value())
            let members = try content.members()
            let got: Int
            if let relation = content["m.relates_to"] {
                got = try weight(of: members.map { ($0.name, $0.value.raw) }, postID: relation.require("event_id").stringValue())
            } else {
                // Its members join the base's: its two braces go, a comma comes.
                var merged = base
                for member in members {
                    if let index = merged.firstIndex(where: { $0.0 == member.name }) {
                        merged[index].1 = member.value.raw
                    } else {
                        merged.append((member.name, member.value.raw))
                    }
                }
                got = try weight(of: merged) - baseWeight + 1
            }
            if got != wanted { failures.append("\(json): got \(got), wanted \(wanted)") }
        }
        #expect(failures.isEmpty, "\(failures)")
        // 0.1, 1.0 and the two integers past 2^53: no reader takes them as an action at any size.
        #expect(unreachable.count == 4, "\(unreachable)")
    }

    @Test
    func summaryDepthVectors() throws {
        let operation = #"{"incr":{"path":"n","by":1}}"#
        try each("summary_depth", count: 4) { item in
            // The summary is level 1, so `x` nests one level less.
            let depth = try Int(item.require("depth").int64Value())
            let x = String(repeating: "[", count: depth - 1) + "1" + String(repeating: "]", count: depth - 1)
            let refused: Bool
            do {
                let content = try spiralBuildAction(postId: Self.post, opJson: operation, seq: 1, summaryJson: "{\"line\":\"hi\",\"x\":\(x)}", mentions: [])
                let event = "{\"type\":\"com.spiral.app.action\",\"event_id\":\"$1\",\"sender\":\"@a:x\",\"origin_server_ts\":1,\"content\":\(content)}"
                // What goes out, every reader reads.
                try check("read back", spiralParseAction(rawEvent: event, postId: Self.post) != nil, true)
                refused = false
            } catch SpiralWriteRefusal.NotASummary {
                refused = true
            }
            try check("refused", refused, item.require("expect").require("refused").boolValue())
        }
    }

    @Test
    func artifactVectors() throws {
        try each("artifact", count: 4) { item in
            let opens = try spiralPostArtifactOpens(byteCount: UInt64(item.require("bytes").int64Value()))
            try check("opens", opens, item.require("expect").require("opens").boolValue())
        }
    }

    @Test
    func lineVectors() throws {
        try each("line", count: 27) { item in try checkLine(item, wanted: item["expect"]) }
    }

    @Test
    func bucketVectors() throws {
        try each("bucket", count: 4) { item in
            let wanted = try item.require("expect").items().map { try $0.boolValue() }
            let times = try item.require("take_at_s").items().map { try $0.doubleValue() }
            func taken(by bucket: SpiralTokenBucket) -> [Bool] {
                times.map { bucket.take(atS: $0) }
            }
            let bucket = try SpiralTokenBucket(capacity: UInt32(item.require("capacity").int64Value()),
                                               refillIntervalS: item.require("refill_s").doubleValue())
            try check("taken", taken(by: bucket), wanted)
            // The app takes the presets, never the numbers.
            let name = try item.require("name").stringValue()
            if name.hasPrefix("shared writes") {
                try check("taken by the preset", taken(by: spiralPostWriteBucket()), wanted)
            } else if name.hasPrefix("haptics") {
                let touches = SpiralPostTouches()
                try check("taken by the touches' bucket", times.map { touches.allowsHaptic(atS: $0) }, wanted)
            }
        }
    }

    @Test
    func ownWriteVectors() throws {
        try each("own_write", count: 53) { item in try inAnyOrder(item, checkOwnWrite) }
    }

    @Test
    func lostWriteRedactionVectors() throws {
        try each("lost_write_redaction", count: 28) { item in
            try check("hidden", spiralIsLostWriteRedaction(rawEvent: item.require("event").stringValue()), item.require("expect").boolValue())
        }
    }

    @Test
    func aBucketRefusesARefillThatIsNoPositiveFiniteTime() {
        for interval in [0, -1, Double.nan, .infinity] {
            #expect(throws: (any Error).self, "\(interval)") {
                _ = try SpiralTokenBucket(capacity: 10, refillIntervalS: interval)
            }
        }
    }

    // MARK: - Fold

    private func events(_ item: RawJSON) throws -> [String] {
        if let generate = item["generate"] {
            let count = try generate.require("count").int64Value()
            let operation = try generate.require("op").raw
            let then = try generate.require("then").items().map(eventText)
            return (1...count).map { action("$\($0)", seq: $0, operation: operation) } + then
        }
        if let count = item["generate_path_components"] {
            let path = "[" + Array(repeating: "\"a\"", count: try Int(count.int64Value())).joined(separator: ",") + "]"
            return [action("$1", seq: 1, operation: "{\"set\":{\"path\":\(path),\"value\":1}}")]
        }
        if let depth = item["generate_value_depth"] {
            let depth = try Int(depth.int64Value())
            let value = String(repeating: "[", count: depth) + "1" + String(repeating: "]", count: depth)
            return [action("$1", seq: 1, operation: "{\"set\":{\"path\":\"v\",\"value\":\(value)}}")]
        }
        return try item.require("events").items().map(eventText)
    }

    private func checkFoldInAnyOrder(_ item: RawJSON) throws {
        try inAnyOrder(item, checkFold)
    }

    /// In three orders of arrival, or in the one listed when the case says so.
    private func inAnyOrder(_ item: RawJSON, _ check: ([String], RawJSON) throws -> Void) throws {
        let events = try events(item)
        try check(events, item)
        if item["in_order"]?.isTrue == true { return }
        let reversed = Array(events.reversed())
        try within("reversed") { try check(reversed, item) }
        let middle = reversed.count / 2
        try within("rotated") { try check(Array(reversed[middle...] + reversed[..<middle]), item) }
    }

    /// A reader that absorbed the events one by one, asked what the case asks: what a write by `answerable_for`
    /// answers, the `echo` of a user's writes on the way, or a write it prepares and then reads back (`prepare_for`).
    private func checkHeldReader(_ events: [String], _ item: RawJSON) throws {
        let wanted = try item.require("expect")
        func held(by user: String) -> SpiralAppPostState {
            let post = SpiralAppPostState(postEventId: Self.post, ownUserId: user)
            for event in events {
                _ = post.absorb(rawEvents: [event])
            }
            return post
        }
        if let user = item["answerable_for"] {
            let answerable = try held(by: user.stringValue()).answerableAfterOwn().map(\.eventId)
            try check("answerable", answerable, wanted.require("answerable").strings())
        } else if let echo = item["echo"] {
            let post = try held(by: echo.require("user").stringValue())
            try checkJSON("the echo", post.echoState(pending: pendingWrites(echo.require("pending"))), wanted.require("state"))
        } else {
            let prepare = try item.require("prepare_for")
            let user = try prepare.require("user").stringValue()
            let operation = try prepare.require("op").raw
            let post = held(by: user)
            // Optional here only: a write with nothing on the way.
            var pending = try prepare["pending"].map(pendingWrites) ?? []
            let write = try post.prepareWrite(opJson: operation, pending: pending)
            try check("seq", Int64(write.seq), wanted.require("seq").int64Value())
            try checkJSON("the write's echo", write.echoStateJson, wanted.require("echo"))
            pending.append(SpiralPendingWrite(opJson: operation, seq: write.seq, isResend: false, transactionId: write.transactionId,
                                              mentions: [], answers: []))
            try checkJSON("the echo", post.echoState(pending: pending), wanted.require("echo"))
            // The writes on the way land first, `$pending<n>` from 1, then this one, `$landed`: one millisecond apart
            // from `lands_at`.
            let landsAt = try prepare.require("lands_at").int64Value()
            let landed = pending.enumerated().map { index, write in
                let id = index + 1 == pending.count ? "$landed" : "$pending\(index + 1)"
                return "{\"type\":\"com.spiral.app.action\",\"event_id\":\"\(id)\",\"sender\":\(Self.quoted(user)),"
                    + "\"origin_server_ts\":\(landsAt + Int64(index)),\"content\":{\"m.relates_to\":{\"rel_type\":\"m.reference\","
                    + "\"event_id\":\"\(Self.post)\"},\"seq\":\(write.seq),\"op\":\(write.opJson)}}"
            }
            _ = post.absorb(rawEvents: landed)
            try checkJSON("the state once it landed", post.snapshot(language: "en").stateJson, wanted.require("landed"))
        }
    }

    /// What becomes of a user's write whose own event is back: the reader of the write's user absorbed the events
    /// one by one, then the `relations` read, and answers as one that read it all at once. The answer goes through
    /// `SpiralAppLostWrite`, as the session takes it. A resend lands after the writes on the way, with the content
    /// built; a lost event, once redacted, changes nothing and its write is gone.
    private func checkOwnWrite(_ events: [String], _ item: RawJSON) throws {
        let relations = try item["relations"]?.items().map(eventText) ?? []
        let user = try item.require("user").stringValue()
        let sent = try item.require("write")
        let eventID = try sent.require("event_id").stringValue()
        let write = try SpiralPendingWrite(opJson: sent.require("op").raw, seq: UInt32(sent.require("seq").int64Value()),
                                           isResend: sent.require("is_resend").boolValue(), transactionId: Self.transactionID,
                                           mentions: [], answers: [])
        var pending = try item["pending"].map(pendingWrites) ?? []
        let wanted = try item.require("expect")

        let post = SpiralAppPostState(postEventId: Self.post, ownUserId: user)
        for event in events {
            _ = post.absorb(rawEvents: [event])
        }
        _ = post.absorb(rawEvents: relations)
        let outcome = try settle(post, eventID, write, pending)
        let atOnce = SpiralAppPostState(postEventId: Self.post, ownUserId: user)
        _ = atOnce.absorb(rawEvents: events + relations)
        try check("the answer of a reader that read it all at once", settle(atOnce, eventID, write, pending), outcome)

        let lost = SpiralAppLostWrite(outcome)
        let name = try wanted.require("outcome").stringValue()
        switch lost {
        case .landed: try check("outcome", "landed", name)
        case .gone: try check("outcome", "gone", name)
        case .superseded: try check("outcome", "superseded", name)
        case .duplicate: try check("outcome", "duplicate", name)
        case .notCounted(let reason, _):
            try check("outcome", "refused", name)
            try check("reason", Self.reasonName(reason), wanted.require("reason").stringValue())
        case .resend(let resend, let contentJSON, let transactionID, _):
            try check("outcome", "resend", name)
            try check("seq", Int64(resend.seq), wanted.require("seq").int64Value())
            try check("the resend's mark", resend.isResend, true)
            try checkJSON("the resend's operation", resend.opJson, wanted["op"] ?? sent.require("op"))
            try checkJSON("the resend's content", contentJSON, wanted.require("content"))
            if case .resend(_, let echo, _, _, _) = outcome { try checkJSON("the resend's echo", echo, wanted.require("echo")) }
            if let wantedID = wanted["transaction_id"] {
                try check("the resend's transaction id", transactionID, wantedID.stringValue())
            }
            try check("the resend's write goes under the resend's transaction id", resend.transactionId, transactionID)
            // The resend takes the lost write's place among the writes on the way; they land first, then it does, as built.
            let onTheWay = pending + [resend]
            try checkJSON("the echo", post.echoState(pending: onTheWay), wanted.require("echo"))
            let landsAt = try item.require("lands_at").int64Value()
            _ = post.absorb(rawEvents: landed(by: user, pending, at: landsAt))
            _ = post.absorb(rawEvents: ["{\"type\":\"com.spiral.app.action\",\"event_id\":\"$resent\",\"sender\":\(Self.quoted(user)),"
                    + "\"origin_server_ts\":\(landsAt + Int64(pending.count)),\"content\":\(contentJSON)}"])
            pending = onTheWay
        }
        try check("the person told", lost.tellsThePerson, name == "refused")

        if let redact = lost.redactEventID {
            try check("the event to redact", redact, wanted.require("redact_event_id").stringValue())
            if item["redact_lost"].map({ $0.isTrue }) ?? true {
                // The lost event changed nothing, and once redacted it is gone.
                let before = try RawJSON.parse(post.snapshot(language: "en").stateJson)
                _ = post.absorb(rawEvents: [Self.redactedEvent(redact, by: user)])
                try checkJSON("the state once the lost event is redacted", post.snapshot(language: "en").stateJson, before)
                try check("asked again", SpiralAppLostWrite(settle(post, eventID, write, pending)), .gone)
            }
        }
        if let awaiting = wanted["awaiting"] { try check("awaiting", post.snapshot(language: "en").awaitingReply, awaiting.strings()) }
        if let state = wanted["landed"] { try checkJSON("the state once it landed", post.snapshot(language: "en").stateJson, state) }
        if let then = item["then"] {
            _ = try post.absorb(rawEvents: then.items().map(eventText))
            let snapshot = post.snapshot(language: "en")
            try checkJSON("the state then", snapshot.stateJson, wanted.require("then_state"))
            if let completeness = wanted["then_completeness"] {
                try checkJSON("the completeness then", Self.completeness(snapshot), completeness)
            }
        }
    }

    private func settle(_ post: SpiralAppPostState, _ eventID: String, _ write: SpiralPendingWrite,
                        _ pending: [SpiralPendingWrite]) throws -> SpiralWriteOutcome {
        do {
            return try post.settleOwnWrite(eventId: eventID, write: write, pending: pending)
        } catch {
            throw VectorFailure("settling refused: \(error)")
        }
    }

    /// `writes` as the room gives them back, one millisecond apart from `landsAt`: `$pending<n>` from 1.
    private func landed(by user: String, _ writes: [SpiralPendingWrite], at landsAt: Int64) -> [String] {
        writes.enumerated().map { index, write in
            "{\"type\":\"com.spiral.app.action\",\"event_id\":\"$pending\(index + 1)\",\"sender\":\(Self.quoted(user)),"
                + "\"origin_server_ts\":\(landsAt + Int64(index)),\"content\":{\"m.relates_to\":{\"rel_type\":\"m.reference\","
                + "\"event_id\":\"\(Self.post)\"},\"seq\":\(write.seq),\"op\":\(write.opJson)}}"
        }
    }

    private static func redactedEvent(_ eventID: String, by sender: String) -> String {
        "{\"type\":\"com.spiral.app.action\",\"event_id\":\(quoted(eventID)),\"sender\":\(quoted(sender)),"
            + "\"origin_server_ts\":1,\"content\":{},\"unsigned\":{\"redacted_because\":{}}}"
    }

    /// The crate's name of a refusal, as the vectors write it.
    private static func reasonName(_ reason: SpiralResendRefusal) -> String {
        switch reason {
        case .alreadyResent: "already_resent"
        case .wouldOverwrite: "would_overwrite"
        case .notOwner: "not_owner"
        case .tooManyActions: "too_many_actions"
        case .stateTooLarge: "state_too_large"
        case .sequenceExhausted: "sequence_exhausted"
        case .actionTooLarge: "action_too_large"
        }
    }

    /// `[{seq, op}]`, oldest first.
    private func pendingWrites(_ pending: RawJSON) throws -> [SpiralPendingWrite] {
        try pending.items().map { write in
            try SpiralPendingWrite(opJson: write.require("op").raw, seq: UInt32(write.require("seq").int64Value()), isResend: false,
                                   transactionId: Self.transactionID, mentions: [], answers: [])
        }
    }

    private func checkFold(_ events: [String], _ item: RawJSON) throws {
        let wanted = try item.require("expect")
        let byBytesOnly = item["state_by_bytes_only"] != nil
        let post = SpiralAppPostState(postEventId: Self.post, ownUserId: Self.me)
        for event in events {
            _ = post.absorb(rawEvents: [event])
        }
        let snapshot = post.snapshot(language: "en")
        if let known = wanted["known"] { try check("known", Int64(snapshot.knownCount), known.int64Value()) }
        if !byBytesOnly, let state = wanted["state"] { try checkJSON("the reader's state", snapshot.stateJson, state) }
        if let highest = wanted["highest_seq"] { try check("the reader's highest_seq", Int64(snapshot.highestSeq), highest.int64Value()) }
        if let completeness = wanted["completeness"] { try checkJSON("the reader's completeness", Self.completeness(snapshot), completeness) }
        try check("the same events again changed something", post.absorb(rawEvents: events), false)
        if wanted["known"] != nil { return }

        let parsed = events.compactMap { spiralParseAction(rawEvent: $0, postId: Self.post) }
        for member in try wanted.members() {
            let value = member.value
            switch member.name {
            case "parsed": try check(member.name, Int64(parsed.count), value.int64Value())
            case "highest_seq": try check(member.name, parsed.map { Int64($0.seq) }.max() ?? 0, value.int64Value())
            case "state": if !byBytesOnly { try checkJSON(member.name, snapshot.stateJson, value) }
            case "state_text": try check(member.name, snapshot.stateJson, value.stringValue())
            case "state_bytes": try check(member.name, Int64(snapshot.stateJson.utf8.count), value.int64Value())
            case "items_count":
                let items = try RawJSON.parse(snapshot.stateJson).require("items").items()
                try check(member.name, Int64(items.count), value.int64Value())
            case "skipped": try check(member.name, snapshot.skipped, value.strings())
            case "refused": try check(member.name, snapshot.refused, value.strings())
            case "awaiting": try check(member.name, snapshot.awaitingReply, value.strings())
            case "over_budget": try check(member.name, snapshot.isOverBudget, value.boolValue())
            case "summary_line": try check(member.name, snapshot.summary?.line, value.text)
            case "completeness": try checkJSON(member.name, Self.completeness(snapshot), value)
            default: throw VectorFailure("nothing checks `\(member.name)`")
            }
        }
    }

    private static func completeness(_ snapshot: SpiralAppPostSnapshot) -> String {
        snapshot.missingSeqs.isEmpty ? "\"complete\"" : "{\"gaps\":[\(snapshot.missingSeqs.map(String.init).joined(separator: ","))]}"
    }

    // MARK: - Push, countdown, line

    private func checkPush(_ push: RawJSON, wanted: RawJSON?) throws {
        let notification = try spiralActionNotification(rawEvent: push.require("event").stringValue(),
                                                         receiverId: push.require("receiver").stringValue(),
                                                         language: push.require("language").stringValue())
        guard let notification else {
            try check("pushed", false, !(wanted?.isNull ?? true))
            return
        }
        try check("pushed, wanted no push", wanted?.isNull ?? true, false)
        let wanted = try wanted.orThrow("no expect")
        let kind = switch notification.kind {
        case .turn: "turn"
        case .challenge: "challenge"
        case .record: "record"
        case .result: "result"
        case .mention: "mention"
        }
        try check("kind", kind, wanted.require("kind").stringValue())
        try check("line", notification.line, wanted["line"]?.text)
        try check("post", Optional(notification.postEventId), wanted["post"]?.text)
    }

    private func summaryAction(_ summary: String) -> String {
        "{\"type\":\"com.spiral.app.action\",\"event_id\":\"$1\",\"sender\":\"@a:x\",\"origin_server_ts\":1,"
            + "\"content\":{\"m.relates_to\":{\"rel_type\":\"m.reference\",\"event_id\":\"\(Self.post)\"},\"seq\":1,\"summary\":\(summary)}}"
    }

    private func checkCountdown(_ value: RawJSON, wanted: RawJSON?) throws {
        let summary = try reader(of: [summaryAction("{\"line\":\"x\",\"countdown_to\":\(value.raw)}")]).snapshot(language: "en").summary
            .orThrow("no summary")
        try check("countdown_ms", summary.countdownToMs, wanted?.int64OrNil)
    }

    private func checkLine(_ item: RawJSON, wanted: RawJSON?) throws {
        let language = try item.require("language").stringValue()
        let summary = try reader(of: [summaryAction("{\"line\":\(item.require("line").raw)}")]).snapshot(language: language).summary
            .orThrow("no summary")
        try check("line", summary.line, wanted?.text)
    }

    // MARK: - Operation, content bytes

    /// A reader for `ownUser` whose state is `state`, each top-level member set by its own action.
    private func stateOf(_ state: RawJSON, ownUser: String) throws -> SpiralAppPostState {
        let post = SpiralAppPostState(postEventId: Self.post, ownUserId: ownUser)
        let actions = try state.members().enumerated().map { index, member in
            action("$s\(index)", seq: Int64(index + 1), operation: "{\"set\":{\"path\":[\(Self.quoted(member.name))],\"value\":\(member.value.raw)}}")
        }
        _ = post.absorb(rawEvents: actions)
        try checkJSON("the state built", post.snapshot(language: "en").stateJson, state)
        return post
    }

    private func refusesAsNotOwner(_ post: SpiralAppPostState, _ operation: String) -> Bool {
        do {
            _ = try post.prepareWrite(opJson: operation, pending: [])
            return false
        } catch SpiralWriteRefusal.NotOwner {
            return true
        } catch {
            return false
        }
    }

    /// The bytes of a content as an action's bound measures them: the most
    /// padding a reader still takes, from 32,768.
    private func weight(of members: [(String, String)], postID: String = Self.post) throws -> Int {
        func fits(_ padding: Int) -> Bool {
            let padded = members + [("pad", "\"\(String(repeating: "x", count: padding))\"")]
            let content = "{" + padded.map { "\(Self.quoted($0.0)):\($0.1)" }.joined(separator: ",") + "}"
            let event = "{\"type\":\"com.spiral.app.action\",\"event_id\":\"$w\",\"sender\":\"@a:x\",\"origin_server_ts\":1,\"content\":\(content)}"
            return spiralParseAction(rawEvent: event, postId: postID) != nil
        }
        try check("taken unpadded", fits(0), true)
        var (low, high) = (0, Self.maxContentBytes)
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(middle) { low = middle } else { high = middle - 1 }
        }
        // ,"pad":"…" is 9 bytes and the padding.
        return Self.maxContentBytes - 9 - low
    }

    // MARK: - Helpers

    private static let post = "$post"
    private static let me = "@me:x"
    private static let other = "@other:x"
    private static let maxStateBytes = 16 * 1024
    private static let maxContentBytes = 32 * 1024
    /// A write's transaction ID where a case names none: carried for the app, the crate reads none.
    private static let transactionID = "spiral-write-vectors"
    /// `crates/spiral-app-state/tests/data/SHA256` of the SDK the components
    /// were built from: the copy is the crate's and the docs'.
    private static let vectorsSHA256 = "f32fe790a640034fa9e90caa09bfcb062ab8a232a6bd3e9ed17f52a55ce49ce7"

    private static let vectors: Result<RawJSON, Error> = Result {
        let url = try Bundle(for: VectorsBundleToken.self).url(forResource: "W9-state-fold-vectors", withExtension: "json")
            .orThrow("W9-state-fold-vectors.json is not in the test bundle")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == vectorsSHA256 else { throw VectorFailure("the vectors are not the crate's: \(digest)") }
        return try RawJSON.parse(String(decoding: data, as: UTF8.self))
    }

    private func section(_ name: String) throws -> [RawJSON] {
        try Self.vectors.get().require(name).items()
    }

    /// Section by section: every failure of a section, then the count.
    private func each(_ name: String, count: Int, _ check: (RawJSON) throws -> Void) throws {
        let cases = try section(name)
        #expect(cases.count == count, "\(name)")
        var failures: [String] = []
        for item in cases {
            do {
                try check(item)
            } catch {
                failures.append("\(item["name"]?.text ?? "?"): \(error)")
            }
        }
        #expect(failures.isEmpty, "\(name): \(failures.joined(separator: "\n"))")
    }

    private func reader(of events: [String]) -> SpiralAppPostState {
        let post = SpiralAppPostState(postEventId: Self.post, ownUserId: Self.me)
        _ = post.absorb(rawEvents: events)
        return post
    }

    private func action(_ id: String, seq: Int64, operation: String) -> String {
        "{\"type\":\"com.spiral.app.action\",\"event_id\":\"\(id)\",\"sender\":\"@a:x\",\"origin_server_ts\":\(seq),"
            + "\"content\":{\"m.relates_to\":{\"rel_type\":\"m.reference\",\"event_id\":\"\(Self.post)\"},\"op\":\(operation),\"seq\":\(seq)}}"
    }

    /// An event given as text is its text; one given as JSON is that JSON, as written.
    private func eventText(_ event: RawJSON) throws -> String {
        if case .string(let text) = event.kind { return text }
        return event.raw
    }

    private static func quoted(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    private func check<T: Equatable>(_ what: String, _ got: T, _ wanted: T) throws {
        if got != wanted { throw VectorFailure("\(what): got \(String(describing: got)), wanted \(String(describing: wanted))") }
    }

    private func checkJSON(_ what: String, _ got: String, _ wanted: RawJSON) throws {
        guard let read = try? RawJSON.parse(got) else { throw VectorFailure("\(what) is not JSON: \(got)") }
        if !read.isSameValue(as: wanted) { throw VectorFailure("\(what): got \(got), wanted \(wanted.raw)") }
    }

    private func within(_ context: String, _ block: () throws -> Void) throws {
        do {
            try block()
        } catch {
            throw VectorFailure("\(context): \(error)")
        }
    }
}

private final class VectorsBundleToken { }

/// `read-schedule-vectors.json` (W9 § 6.9), the file the crate runs in `cargo test`
/// (`crates/spiral-app-state/tests/schedule.rs`) against its read schedule, here
/// through `SpiralAppPostState.nextRead` and `readVerdict`, as Android runs it
/// (`SpiralReadScheduleVectorsTest.kt`, whose harness this follows).
///
/// The crate's test hands the schedule its facts in each step (`wants_more`,
/// `known`); the FFI reads them from the reader's fold. So before each step that
/// carries them the fold is brought to them with real events, and the snapshot
/// says it got there:
/// - known actions are added one past the highest held `seq`, and taken away by
///   redacting the lowest held one (a redaction explains the hole it leaves, so
///   whether numbers are missing doesn't change);
/// - numbers go missing with an action far enough past the highest to outnumber
///   the redactions' credit, the count kept by redacting the lowest held action;
///   they stop missing with redactions of actions never seen, each explaining
///   one hole.
@Suite
struct SpiralReadScheduleVectorsTests {
    /// `crates/spiral-app-state/tests/data/read-schedule-vectors.json` of the SDK at
    /// `spiral/main` `6c03c6703`, which the components were built from.
    private static let vectorsSHA256 = "876f2a778321171ac4daa0da1e43617ad15dc5623e045e0a6d81891ced9539dc"
    private static let post = "$post"
    private static let me = "@me:x"

    @Test
    func readScheduleVectors() throws {
        let url = try Bundle(for: VectorsBundleToken.self).url(forResource: "read-schedule-vectors", withExtension: "json")
            .orThrow("read-schedule-vectors.json is not in the test bundle")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try #require(digest == Self.vectorsSHA256, "the vectors are not the crate's: \(digest)")
        let cases = try RawJSON.parse(String(decoding: data, as: UTF8.self)).require("cases").items()
        #expect(cases.count == 25)
        var failures: [String] = []
        for item in cases {
            do {
                try check(item)
            } catch {
                failures.append("\(item["name"]?.text ?? "?"): \(error)")
            }
        }
        #expect(failures.isEmpty, "read schedule: \(failures.joined(separator: "\n"))")
    }

    private func check(_ item: RawJSON) throws {
        let reader = SpiralAppPostState(postEventId: Self.post, ownUserId: Self.me)
        var fold = Fold(reader: reader)
        for (index, step) in try item.require("steps").items().enumerated() {
            let name = try step.require("event").stringValue()
            if let wantsMore = step["wants_more"] {
                try fold.shape(known: step["known"].map { try Int($0.int64Value()) }, wantsMore: wantsMore.boolValue())
            }
            let action = try reader.nextRead(nowS: Self.time(step.require("at")), event: Self.event(name))
            let wanted = try step.require("expect")
            guard try Self.same(action, wanted) else {
                throw VectorFailure("step \(index + 1) (\(name)): got \(action), wanted \(wanted.raw)")
            }
            if let wantedVerdict = step["verdict"] {
                let verdict = Self.verdictName(reader.readVerdict())
                guard try verdict == wantedVerdict.stringValue() else {
                    throw VectorFailure("step \(index + 1) (\(name)): verdict \(verdict), wanted \(wantedVerdict.raw)")
                }
            }
        }
    }

    /// The reader's fold, brought to the facts a step carries with real events.
    private struct Fold {
        let reader: SpiralAppPostState
        /// The held actions by `seq`.
        private var held: [Int64: String] = [:]
        private var credits: Int64 = 0
        private var made = 0

        init(reader: SpiralAppPostState) {
            self.reader = reader
        }

        private var highest: Int64 {
            held.keys.max() ?? 0
        }

        /// The numbers missing below the highest held.
        private var missing: Int64 {
            held.isEmpty ? 0 : highest - Int64(held.count)
        }

        mutating func shape(known: Int?, wantsMore: Bool) throws {
            if let known {
                while held.count < known {
                    add(highest + 1)
                }
                while held.count > known {
                    redactLowest()
                }
            }
            if wantsMore, missing <= credits {
                // Where the count isn't said, one action to keep while the hole is made.
                if held.isEmpty, known == nil { add(1) }
                // A hole the credits don't explain, at the same count.
                add(highest + (credits - missing) + 2)
                redactLowest()
                if missing <= credits { throw VectorFailure("the harness can't leave a number missing with \(held.count) known") }
            }
            if !wantsMore {
                while missing > credits {
                    redactUnknown()
                }
            }
            let snapshot = reader.snapshot(language: "en")
            if let known, Int(snapshot.knownCount) != known {
                throw VectorFailure("shaped to \(snapshot.knownCount) known, wanted \(known)")
            }
            if snapshot.missingSeqs.isEmpty == wantsMore {
                throw VectorFailure("shaped to missing \(snapshot.missingSeqs), wanted \(wantsMore)")
            }
        }

        private mutating func add(_ seq: Int64) {
            made += 1
            let id = "$made\(made)"
            _ = reader.absorb(rawEvents: [Self.action(id, seq: seq)])
            held[seq] = id
        }

        private mutating func redactLowest() {
            guard let seq = held.keys.min(), let id = held[seq] else { return }
            _ = reader.absorb(rawEvents: [Self.redacted(id)])
            held[seq] = nil
            credits += 1
        }

        private mutating func redactUnknown() {
            made += 1
            _ = reader.absorb(rawEvents: [Self.redacted("$unseen\(made)")])
            credits += 1
        }

        private static func action(_ id: String, seq: Int64) -> String {
            "{\"type\":\"com.spiral.app.action\",\"event_id\":\"\(id)\",\"sender\":\"@a:x\",\"origin_server_ts\":\(seq),"
                + "\"content\":{\"m.relates_to\":{\"rel_type\":\"m.reference\",\"event_id\":\"\(SpiralReadScheduleVectorsTests.post)\"},"
                + "\"op\":{\"set\":{\"path\":[\"n\"],\"value\":\(seq)}},\"seq\":\(seq)}}"
        }

        private static func redacted(_ id: String) -> String {
            "{\"type\":\"com.spiral.app.action\",\"event_id\":\"\(id)\",\"sender\":\"@a:x\",\"origin_server_ts\":1,"
                + "\"content\":{},\"unsigned\":{\"redacted_because\":{}}}"
        }
    }

    /// A time in seconds: a number, or `NaN`, `Infinity` and `-Infinity` as text.
    private static func time(_ at: RawJSON) throws -> Double {
        switch at.text {
        case "NaN": .nan
        case "Infinity": .infinity
        case "-Infinity": -.infinity
        case .some(let text): throw VectorFailure("no time `\(text)`")
        case .none: try at.doubleValue()
        }
    }

    private static func event(_ name: String) throws -> SpiralReadEvent {
        switch name {
        case "shown": .shown
        case "hidden": .hidden
        case "requested": .refreshRequested
        case "live": .liveAbsorbed
        case "person_asked": .personAsked
        case "read_succeeded": .readSucceeded
        case "read_failed": .readFailed
        case "due": .due
        default: throw VectorFailure("no event `\(name)`")
        }
    }

    private static func same(_ got: SpiralReadAction, _ wanted: RawJSON) throws -> Bool {
        switch got {
        case .readNow: wanted.text == "read_now"
        case .idle: wanted.text == "idle"
        case .wakeAt(let atS):
            try wanted["wake_at"].map { at in
                let time = try time(at)
                return atS == time || abs(atS - time) <= 1e-9
            } ?? false
        }
    }

    private static func verdictName(_ verdict: SpiralReadVerdict) -> String {
        switch verdict {
        case .notRead: "not_read"
        case .failed: "failed"
        case .read: "read"
        }
    }
}

private struct VectorFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) {
        self.description = description
    }
}

private extension Optional {
    func orThrow(_ message: String) throws -> Wrapped {
        guard let self else { throw VectorFailure(message) }
        return self
    }
}

/// JSON read with every value's text as it was written: the vectors' numbers
/// are literals (`1.0` and `1` are different actions), so nothing here goes
/// through a reader that keeps only a double.
private struct RawJSON: Sendable {
    enum Kind: Sendable {
        case object([(name: String, value: RawJSON)])
        case array([RawJSON])
        case string(String)
        /// The literal, as written.
        case number(String)
        case bool(Bool)
        case null
    }

    let kind: Kind
    /// The value's text in what was parsed.
    let raw: String

    static func parse(_ text: String) throws -> RawJSON {
        var parser = Parser(bytes: Array(text.utf8))
        parser.skipSpace()
        let value = try parser.value()
        parser.skipSpace()
        guard parser.index == parser.bytes.count else { throw VectorFailure("trailing text in JSON") }
        return value
    }

    subscript(name: String) -> RawJSON? {
        guard case .object(let members) = kind else { return nil }
        // By code point, as the crate compares keys (D6): Swift's `==` on
        // strings is canonical equivalence, which takes `é` for `e\u{301}`.
        return members.last { $0.name.unicodeScalars.elementsEqual(name.unicodeScalars) }?.value
    }

    func require(_ name: String) throws -> RawJSON {
        try self[name].orThrow("no `\(name)`")
    }

    var isNull: Bool {
        if case .null = kind { return true }
        return false
    }

    var isTrue: Bool {
        if case .bool(true) = kind { return true }
        return false
    }

    /// The string, or nil for anything else (`null` included).
    var text: String? {
        if case .string(let text) = kind { return text }
        return nil
    }

    var int64OrNil: Int64? {
        if case .number(let literal) = kind { return Int64(literal) }
        return nil
    }

    func stringValue() throws -> String {
        try text.orThrow("not a string: \(raw)")
    }

    func int64Value() throws -> Int64 {
        try int64OrNil.orThrow("not an integer: \(raw)")
    }

    func doubleValue() throws -> Double {
        guard case .number(let literal) = kind, let value = Double(literal) else { throw VectorFailure("not a number: \(raw)") }
        return value
    }

    func boolValue() throws -> Bool {
        guard case .bool(let value) = kind else { throw VectorFailure("not a boolean: \(raw)") }
        return value
    }

    func items() throws -> [RawJSON] {
        guard case .array(let items) = kind else { throw VectorFailure("not a list: \(raw)") }
        return items
    }

    func members() throws -> [(name: String, value: RawJSON)] {
        guard case .object(let members) = kind else { throw VectorFailure("not an object: \(raw)") }
        return members
    }

    func strings() throws -> [String] {
        try items().map { try $0.stringValue() }
    }

    /// Every number an integer literal within ±(2^53 − 1), and not `-0`.
    var isWithinNumberRule: Bool {
        switch kind {
        case .object(let members): members.allSatisfy(\.value.isWithinNumberRule)
        case .array(let items): items.allSatisfy(\.isWithinNumberRule)
        case .string, .bool, .null: true
        case .number(let literal):
            literal != "-0" && Int64(literal).map { $0.magnitude <= 9_007_199_254_740_991 } == true
                && literal.allSatisfy { $0 == "-" || $0.isASCII && $0.isNumber }
        }
    }

    /// Equal as JSON values whose numbers are doubles, as the crate's test
    /// compares them; key order doesn't matter.
    func isSameValue(as other: RawJSON) -> Bool {
        switch (kind, other.kind) {
        case (.object(let lhs), .object(let rhs)):
            return lhs.count == rhs.count && lhs.allSatisfy { member in
                other[member.name].map { member.value.isSameValue(as: $0) } == true
            }
        case (.array(let lhs), .array(let rhs)):
            return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.isSameValue(as: $1) }
        case (.string(let lhs), .string(let rhs)):
            return lhs.unicodeScalars.elementsEqual(rhs.unicodeScalars)
        case (.number(let lhs), .number(let rhs)):
            return Double(lhs) == Double(rhs)
        case (.bool(let lhs), .bool(let rhs)):
            return lhs == rhs
        case (.null, .null):
            return true
        default:
            return false
        }
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        mutating func skipSpace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
                index += 1
            }
        }

        mutating func value() throws -> RawJSON {
            guard index < bytes.count else { throw VectorFailure("JSON ends early") }
            let start = index
            let kind: Kind
            switch bytes[index] {
            case UInt8(ascii: "{"):
                index += 1
                var members: [(name: String, value: RawJSON)] = []
                skipSpace()
                if bytes[index] == UInt8(ascii: "}") {
                    index += 1
                } else {
                    while true {
                        skipSpace()
                        let name = try string()
                        skipSpace()
                        try expect(":")
                        skipSpace()
                        members.append((name, try value()))
                        skipSpace()
                        if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                        try expect("}")
                        break
                    }
                }
                kind = .object(members)
            case UInt8(ascii: "["):
                index += 1
                var items: [RawJSON] = []
                skipSpace()
                if bytes[index] == UInt8(ascii: "]") {
                    index += 1
                } else {
                    while true {
                        skipSpace()
                        items.append(try value())
                        skipSpace()
                        if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                        try expect("]")
                        break
                    }
                }
                kind = .array(items)
            case UInt8(ascii: "\""):
                kind = .string(try string())
            case UInt8(ascii: "t"):
                try literal("true")
                kind = .bool(true)
            case UInt8(ascii: "f"):
                try literal("false")
                kind = .bool(false)
            case UInt8(ascii: "n"):
                try literal("null")
                kind = .null
            default:
                while index < bytes.count, "+-.eE0123456789".utf8.contains(bytes[index]) {
                    index += 1
                }
                guard index > start else { throw VectorFailure("not JSON at \(start)") }
                kind = .number(String(decoding: bytes[start..<index], as: UTF8.self))
            }
            return RawJSON(kind: kind, raw: String(decoding: bytes[start..<index], as: UTF8.self))
        }

        mutating func string() throws -> String {
            let start = index
            try expect("\"")
            while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
                index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1
            }
            try expect("\"")
            // Foundation reads the escapes: a quoted string is a JSON fragment.
            let quoted = Data(bytes[start..<index])
            return try (JSONSerialization.jsonObject(with: quoted, options: .fragmentsAllowed) as? String)
                .orThrow("not a string at \(start)")
        }

        mutating func literal(_ word: String) throws {
            for byte in word.utf8 {
                guard index < bytes.count, bytes[index] == byte else { throw VectorFailure("not `\(word)` at \(index)") }
                index += 1
            }
        }

        mutating func expect(_ character: Character) throws {
            guard index < bytes.count, bytes[index] == character.asciiValue else {
                throw VectorFailure("expected `\(character)` at \(index)")
            }
            index += 1
        }
    }
}

/// `post-touches-vectors.json` (posts crate P6), the file the crate runs in
/// `cargo test` (`crates/spiral-app-state/tests/vectors.rs`): a post's touches
/// through `SpiralPostTouches`, the object `SpiralAppActivation` asks, and whom a
/// write pushes through `SpiralAppPostState.writeSummary`, which the post session
/// calls before `spiralBuildAction`.
@Suite
struct SpiralPostTouchesVectorsTests {
    /// `crates/spiral-app-state/tests/data/SHA256` of the SDK the components
    /// were built from (`857c2919a`, spiral.22).
    private static let vectorsSHA256 = "7700631f8e5559831c849d34228c87515f49bbd02b938ef177011832e4263bda"
    private static let post = "$post"

    @Test
    func touchesVectors() throws {
        try each("touches", count: 23) { item in
            let touches = SpiralPostTouches()
            for (index, step) in try item.require("steps").items().enumerated() {
                let action = try step.require("do").stringValue()
                let at = try step["at"].map(Self.time)
                func time() throws -> Double {
                    guard let at else { throw VectorFailure("step \(index): \(action) has no time") }
                    return at
                }
                let answer: Bool?
                switch action {
                case "record": try touches.record(atS: time()); answer = nil
                case "revoke": touches.revoke(); answer = nil
                case "viewer_closed": try touches.viewerClosed(atS: time()); answer = nil
                case "is_recent": answer = try touches.isRecent(atS: time())
                case "consume_for_expand": answer = try touches.consumeForExpand(atS: time())
                case "allows_haptic": answer = try touches.allowsHaptic(atS: time())
                default: throw VectorFailure("step \(index): no action \(action)")
                }
                if let wanted = step["expect"] {
                    try check("step \(index) \(action)", answer, wanted.boolValue())
                }
            }
        }
    }

    @Test
    func writeSummaryVectors() throws {
        try each("write_summary", count: 45) { item in
            let post = try SpiralAppPostState(postEventId: Self.post, ownUserId: item.require("own").stringValue())
            _ = try post.absorb(rawEvents: item.require("actions").items().map(Self.eventText))
            let pending = try item.require("pending").items().map { write in
                try SpiralPendingWrite(opJson: "{}", seq: 0, isResend: false, transactionId: "spiral-touches-vectors",
                                       mentions: write.require("mentions").strings(), answers: write.require("answers").strings())
            }
            let summary = try item.require("summary")
            let summaryJSON: String? = switch summary.kind {
            case .null: nil
            case .string(let text): text
            default: summary.raw
            }
            let wanted = try item.require("expect")
            let written: SpiralWriteSummary
            do {
                written = try post.writeSummary(summaryJson: summaryJSON, touched: item.require("touched").boolValue(),
                                                joined: item.require("joined").strings(), pending: pending)
            } catch SpiralWriteRefusal.NotASummary {
                try check("refused", wanted["refused"]?.text, "not_a_summary")
                return
            }
            try check("refused", wanted["refused"]?.text, nil)
            let summaryWanted = try wanted.require("summary")
            if summaryWanted.isNull {
                try check("summary", written.summaryJson, nil)
            } else {
                let got = try written.summaryJson.orThrow("no summary, wanted \(summaryWanted.raw)")
                guard try RawJSON.parse(got).isSameValue(as: summaryWanted) else {
                    throw VectorFailure("summary: got \(got), wanted \(summaryWanted.raw)")
                }
            }
            try check("mentions", written.mentions, wanted.require("mentions").strings())
            try check("answers", written.answers, wanted.require("answers").strings())
        }
    }

    // MARK: - Helpers

    private static let vectors: Result<RawJSON, Error> = Result {
        let url = try Bundle(for: VectorsBundleToken.self).url(forResource: "post-touches-vectors", withExtension: "json")
            .orThrow("post-touches-vectors.json is not in the test bundle")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == vectorsSHA256 else { throw VectorFailure("the vectors are not the crate's: \(digest)") }
        return try RawJSON.parse(String(decoding: data, as: UTF8.self))
    }

    /// Section by section: every failure of a section, then the count.
    private func each(_ name: String, count: Int, _ check: (RawJSON) throws -> Void) throws {
        let cases = try Self.vectors.get().require(name).items()
        #expect(cases.count == count, "\(name)")
        var failures: [String] = []
        for item in cases {
            do {
                try check(item)
            } catch {
                failures.append("\(item["name"]?.text ?? "?"): \(error)")
            }
        }
        #expect(failures.isEmpty, "\(name): \(failures.joined(separator: "\n"))")
    }

    /// Seconds, or `NaN`, `inf`, `-inf` as the file writes them.
    private static func time(_ at: RawJSON) throws -> Double {
        switch at.text {
        case "NaN": .nan
        case "inf": .infinity
        case "-inf": -.infinity
        case .some(let text): throw VectorFailure("no time `\(text)`")
        case .none: try at.doubleValue()
        }
    }

    /// An event given as text is its text; one given as JSON is that JSON, as written.
    private static func eventText(_ event: RawJSON) throws -> String {
        if case .string(let text) = event.kind { return text }
        return event.raw
    }

    private func check<T: Equatable>(_ what: String, _ got: T, _ wanted: T) throws {
        if got != wanted { throw VectorFailure("\(what): got \(String(describing: got)), wanted \(String(describing: wanted))") }
    }
}

// MARK: - post-returned-writes-vectors.json (SDK spiral.28)

/// AGENT-PLATFORM (1.0.4, SDK spiral.28): `post-returned-writes-vectors.json`, the file the crate runs in `cargo test`
/// (`crates/spiral-app-state/tests/data/`), run through the SDK's Swift bindings, so iOS settles a returned write by
/// its transaction id (`SpiralAppPostState.settleReturnedWrite`) as the crate and Android do.
@Suite
struct SpiralPostReturnedWritesVectorsTests {
    /// `crates/spiral-app-state/tests/data/SHA256` of the SDK the components were built from (`62f8b6705`,
    /// spiral.28).
    private static let vectorsSHA256 = "c48aaefa844d2dcb546ae7e09bd818c8700b625663420bec2b9833b8da59301d"
    private static let post = "$post"

    @Test
    func returnedWritesVectors() throws {
        try each("returned_writes", count: 13) { item in
            let user = try item.require("user").stringValue()
            let writes = try item.require("writes")
            let write = { (name: RawJSON) throws -> SpiralPendingWrite in try Self.pendingWrite(name, in: writes) }
            let post = SpiralAppPostState(postEventId: Self.post, ownUserId: user)
            for (index, step) in try item.require("steps").items().enumerated() {
                let pending = { try step.require("pending").items().map(write) }
                switch try step.require("do").stringValue() {
                case "absorb":
                    // A read and the live feed are absorbed alike.
                    _ = try post.absorb(rawEvents: step.require("events").items().map(Self.eventText))
                case "returned":
                    let returned = try post.settleReturnedWrite(write: write(step.require("write")), pending: pending())
                    let wanted = try step.require("expect")
                    guard let returned else {
                        guard wanted.isNull else { throw VectorFailure("step \(index) (returned): not back, wanted \(wanted.raw)") }
                        continue
                    }
                    var got = Self.outcome(returned.outcome)
                    got["event_id"] = returned.eventId
                    try Self.expect(got, wanted, "step \(index) (returned)")
                case "settle":
                    let outcome = try post.settleOwnWrite(eventId: step.require("event_id").stringValue(),
                                                          write: write(step.require("write")), pending: pending())
                    try Self.expect(Self.outcome(outcome), step.require("expect"), "step \(index) (settle)")
                case "state":
                    let state = try RawJSON.parse(post.snapshot(language: "en").stateJson)
                    guard try state.isSameValue(as: step.require("expect")) else {
                        throw VectorFailure("step \(index) (state): got \(state.raw), wanted \(try step.require("expect").raw)")
                    }
                case let other:
                    throw VectorFailure("step \(index): no action \(other)")
                }
            }
        }
    }

    // MARK: - Helpers

    /// The write `name` of the case's `writes`.
    private static func pendingWrite(_ name: RawJSON, in writes: RawJSON) throws -> SpiralPendingWrite {
        let write = try writes.require(name.stringValue())
        return try SpiralPendingWrite(opJson: write.require("op").raw, seq: UInt32(write.require("seq").int64Value()),
                                      isResend: write.require("is_resend").boolValue(),
                                      transactionId: write.require("transaction_id").stringValue(), mentions: [], answers: [])
    }

    /// An outcome as the vectors write it: its name, and the event to redact or the resend's `seq` where it has them.
    private static func outcome(_ outcome: SpiralWriteOutcome) -> [String: String] {
        switch outcome {
        case .landed: ["outcome": "landed"]
        case .gone: ["outcome": "gone"]
        case .resend(let write, _, _, _, let redact): ["outcome": "resend", "redact_event_id": redact, "seq": String(write.seq)]
        case .refused(_, let redact): ["outcome": "refused", "redact_event_id": redact]
        case .superseded(let redact): ["outcome": "superseded", "redact_event_id": redact]
        case .duplicate(let redact): ["outcome": "duplicate", "redact_event_id": redact]
        }
    }

    /// The whole expectation, every member: strings as they are, numbers as their text.
    private static func expect(_ got: [String: String], _ wanted: RawJSON, _ what: String) throws {
        var members: [String: String] = [:]
        for (name, value) in try wanted.members() {
            members[name] = try value.text ?? String(value.int64Value())
        }
        if got != members { throw VectorFailure("\(what): got \(got), wanted \(wanted.raw)") }
    }

    private static let vectors: Result<RawJSON, Error> = Result {
        let url = try Bundle(for: VectorsBundleToken.self).url(forResource: "post-returned-writes-vectors", withExtension: "json")
            .orThrow("post-returned-writes-vectors.json is not in the test bundle")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == vectorsSHA256 else { throw VectorFailure("the vectors are not the crate's: \(digest)") }
        return try RawJSON.parse(String(decoding: data, as: UTF8.self))
    }

    /// Section by section: every failure of a section, then the count.
    private func each(_ name: String, count: Int, _ check: (RawJSON) throws -> Void) throws {
        let cases = try Self.vectors.get().require(name).items()
        #expect(cases.count == count, "\(name)")
        var failures: [String] = []
        for item in cases {
            do {
                try check(item)
            } catch {
                failures.append("\(item["name"]?.text ?? "?"): \(error)")
            }
        }
        #expect(failures.isEmpty, "\(name): \(failures.joined(separator: "\n"))")
    }

    /// An event given as text is its text; one given as JSON is that JSON, as written.
    private static func eventText(_ event: RawJSON) throws -> String {
        if case .string(let text) = event.kind { return text }
        return event.raw
    }
}
