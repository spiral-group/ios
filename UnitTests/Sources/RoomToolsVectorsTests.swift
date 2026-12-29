//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane BW): the shared room-tools vectors
// (`room-tools.json`, the SDK's `crates/spiral-platform/tests/vectors/`), run
// through the SDK's own Swift bindings of `spiral-platform`. The crate runs
// every area in `cargo test` (`tests/tools.rs`), whose routes these follow.
// iOS runs the areas whose rules it takes from Rust on the call translation
// screen and the Tools forms:
// - `callTranslation`: `SpiralCallTranslationWrite` driven step by step, the
//   room's reads built as `tools.rs`' `call_room` builds them and read by
//   `spiralRoomToolsParse`; the screen's first read by `spiralCallTranslationRead`.
// - `callTranslationReason`: `spiralCallTranslationReason`, the reason beside the
//   assistant's row after a store.
// - `disableResult`: a turn-off's raw answer, given to `disabled(status:body:)`
//   in a store that turns translation off: off reads the room again, not off
//   fails the store.
// - `scopeOf`: `spiralToolScope`, the flat tag and members of `/agents/{id}/rooms`.
// - `banner`, `seedRejoin`: the window's events as the room screen hands them
//   to `spiralToolsBanner` and `spiralToolsSeedRejoins`; a membership the
//   timeline redacted live (`{"redacted": …}`) is made as the room's
//   `spiralToolsRedactedMembership` makes it, through the pure
//   `spiralToolsRedactedMembershipEvent` with the case's `memberState`.
// The other areas are counted, so a changed file is noticed, and not run here.
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

struct RoomToolsVectorsTests {
    // MARK: - Areas

    @Test
    func theVectorsAreTheSDKs() throws {
        let vectors = try Self.vectors.get()
        #expect(vectors.count == 372) // spiral.14: which reason stands beside «my assistant translates» after a store
        let ids = vectors.compactMap { $0["id"] as? String }
        #expect(Set(ids).count == vectors.count, "every vector has its own id")
        for vector in vectors {
            #expect(vector["ios"] is String, "\(vector["id"] ?? "?") says nothing of iOS")
        }
    }

    @Test
    func callTranslationVectors() throws {
        try each("callTranslation", count: 126, checkCallTranslation)
    }

    @Test
    func callTranslationReasonVectors() throws {
        try each("callTranslationReason", count: 19, checkCallTranslationReason)
    }

    @Test
    func disableResultVectors() throws {
        try each("disableResult", count: 10, checkDisableResult)
    }

    @Test
    func scopeOfVectors() throws {
        try each("scopeOf", count: 6, checkScopeOf)
    }

    @Test
    func bannerVectors() throws {
        try each("banner", count: 38, checkBanner)
    }

    @Test
    func seedRejoinVectors() throws {
        try each("seedRejoin", count: 15, checkSeedRejoin)
    }

    /// The twenty cases with a membership redacted live (lane CH) are among them.
    @Test
    func theRedactedMembershipVectorsRun() throws {
        let redacted = try Self.vectors.get().filter { vector in
            ["banner", "seedRejoin"].contains(vector["area"] as? String)
                && (vector["events"] as? [[String: Any]] ?? []).contains { $0["redacted"] != nil }
        }
        #expect(redacted.compactMap { $0["id"] as? String }.sorted()
            == (23...38).map { "banner-\($0)" } + (12...15).map { "seedRejoin-\($0)" })
    }

    // MARK: - banner, seedRejoin

    private func checkBanner(_ vector: [String: Any]) throws {
        let seed = try (vector["seed"] as? [[String: Any]]).orThrow("no `seed`").map { agent in
            try SpiralToolsSeedAgent(agentUserId: text(agent, "agent"), ownerUserId: text(agent, "owner"),
                                     tools: (agent["tools"] as? [[String: Any]]).orThrow("no `tools`").map { tool in
                                         try SpiralPublicTool(toolId: tool["id"] as? String, kind: text(tool, "kind"),
                                                              trigger: "on_message", targetLanguage: tool["language"] as? String)
                                     })
        }
        let seedAt = try Int64((vector["seedAt"] as? NSNumber).orThrow("no `seedAt`").int64Value)
        let items = try spiralToolsBanner(events: timeline(vector), seed: seed, seedAtMs: seedAt)
        try check("items", items.map(\.id), texts(vector["items"]))
        if let languages = vector["languages"] as? [Any] {
            try check("languages", items.map(\.tool.targetLanguage), languages.map { $0 as? String })
        }
    }

    private func checkSeedRejoin(_ vector: [String: Any]) throws {
        let notBefore = (vector["notBefore"] as? NSNumber)?.int64Value
        let joins = try spiralToolsSeedRejoins(events: timeline(vector), ownUserId: text(vector, "me"), notBeforeMs: notBefore)
        try check("joins", joins, texts(vector["joins"]))
    }

    /// The window's events in order, each read once; a membership redacted live is read with the room's member
    /// state of its user, the case's `memberState[user]` (none when missing).
    private func timeline(_ vector: [String: Any]) throws -> [SpiralToolsTimelineEvent] {
        let me = try text(vector, "me")
        let memberState = vector["memberState"] as? [String: Any] ?? [:]
        return try (vector["events"] as? [Any]).orThrow("no `events`").compactMap { event in
            guard let redacted = (event as? [String: Any])?["redacted"] as? [String: Any] else {
                return try raw(event).map { spiralToolsTimelineEvent(rawJson: $0, ownUserId: me) }
            }
            let user = try text(redacted, "user")
            return try spiralToolsRedactedMembershipEvent(eventId: text(redacted, "event_id"), userId: user,
                                                          originServerTsMs: (redacted["ts"] as? NSNumber).orThrow("no `ts`").int64Value,
                                                          memberStateJson: raw(memberState[user] ?? NSNull()), ownUserId: me)
        }
    }

    /// An event of a case: raw JSON text, an object to write as JSON, or none.
    private func raw(_ event: Any) throws -> String? {
        switch event {
        case is NSNull: nil
        case let text as String: text
        default: try json(event)
        }
    }

    // MARK: - scopeOf

    private func checkScopeOf(_ vector: [String: Any]) throws {
        let scope = try spiralToolScope(tag: text(vector, "flatTag"), members: texts(vector["flatMembers"]))
        let (tag, known): (String, Bool) = switch scope {
        case .anyone: ("anyone", true)
        case .ownerOnly: ("owner_only", true)
        case .nonSelfNonOwner: ("non_self_non_owner", true)
        case .specificSenders: ("specific_senders", true)
        case .everyoneExcept: ("everyone_except", true)
        case .unknown(let tag, _): (tag, false)
        }
        try check("tag", tag, text(vector, "tag"))
        try check("members", scope.members, texts(vector["members"]))
        try check("known", known, vector["known"] as? Bool)
    }

    // MARK: - disableResult

    /// A store turning translation off for `a1`, whose one tool `t1` is armed:
    /// the turn-off's answer decides. Off reads the room again before the
    /// store; not off fails it.
    private func checkDisableResult(_ vector: [String: Any]) throws {
        let write = SpiralCallTranslationWrite(wanted: SpiralCallTranslationTool(isEnabled: false, language: "",
                                                                                 translatesIfNobodyDoes: false,
                                                                                 toolId: nil, agentId: "a1", isEditable: true, blocked: nil),
                                               gesture: .assistantRow)
        try check("start", write.start(), .readRoom)
        let room = try roomTools(agents: [ownAgent("a1", userID: "@assistant-ann:h", name: "A",
                                                   tools: liveTranslate(["id": "t1", "language": "en"]))])
        try check("the turn-off", write.roomRead(roomTools: room, listenLanguage: "en"), .disable(agentId: "a1", toolId: "t1"))
        let (status, body) = try answer(vector)
        let got = switch write.disabled(status: status, body: body) {
        case .readRoom: "done"
        case .failed: "failed"
        case let other: "\(other)"
        }
        try check("result", got, text(vector, "expect"))
    }

    // MARK: - callTranslationReason

    private func checkCallTranslationReason(_ vector: [String: Any]) throws {
        let blocked = try block(vector["blocked"])
        let step: SpiralCallTranslationStep = switch try text(vector, "step") {
        case "stored": .store(listenLanguage: "uk", blocked: blocked, remembersNotNow: false)
        case "refused": try .refused(block: blocked.orThrow("a refusal without its reason"), remembersNotNow: false)
        default: .failed(remembersNotNow: false)
        }
        let chat = try (vector["chat"] as? [String: Any]).map { chat in
            try SpiralCallTranslationTool(isEnabled: bool(chat, "on"), language: "uk", translatesIfNobodyDoes: bool(chat, "fallback"),
                                          toolId: nil, agentId: nil, isEditable: true, blocked: block(chat["blocked"]))
        }
        let reason = try spiralCallTranslationReason(step: step, shown: block(vector["shown"]), gesture: gesture(vector, turnsOn: true), chat: chat)
        try check("reason", reason.map { "\($0)" }, vector["out"] as? String)
    }

    private func block(_ value: Any?) throws -> SpiralCallTranslationBlock? {
        guard let word = value as? String else { return nil }
        return try [SpiralCallTranslationBlock.aiNotAllowed, .noAssistant, .capReached, .notHere].first { word == "\($0)" }.orThrow("no reason \(word)")
    }

    // MARK: - callTranslation

    private func checkCallTranslation(_ vector: [String: Any]) throws {
        let want = try (vector["want"] as? [String: Any]).orThrow("no `want`")
        let noOwnAgent = vector["noOwnAgent"] as? Bool ?? false
        // The screen's pick: `{"agent": id}`, `{"none": true}`, or `a1` unless
        // there is no own agent. `armAgent` is the agent every arm is for.
        let wantAgent: String?
        if let pick = vector["pick"] as? [String: Any] {
            if let agent = pick["agent"] as? String {
                wantAgent = agent
            } else if pick["none"] as? Bool == true {
                wantAgent = nil
            } else {
                throw VectorFailure("a pick is {\"agent\": id} or {\"none\": true}")
            }
        } else {
            wantAgent = noOwnAgent ? nil : "a1"
        }
        let armAgent = vector["armAgent"] as? String ?? "a1"
        let wanted = try SpiralCallTranslationTool(isEnabled: bool(want, "on"), language: text(want, "language"),
                                                   translatesIfNobodyDoes: bool(want, "fallback"),
                                                   toolId: nil, agentId: wantAgent, isEditable: true, blocked: nil)
        let listen = vector["listen"] as? String
        let armed = vector["armed"] ?? NSNull()

        if let expected = vector["read"] as? [String: Any] {
            // What the screen shows before the store: the room's first read.
            let room = try callRoom(vector, armed: armed, noOwnAgent: noOwnAgent, reread: false)
            let read = spiralCallTranslationRead(roomTools: room, agentId: wantAgent, listenLanguage: listen)
            try check("read.on", read.isEnabled, expected["on"] as? Bool)
            try check("read.language", read.language, expected["language"] as? String)
            try check("read.fallback", read.translatesIfNobodyDoes, expected["fallback"] as? Bool)
            try check("read.tool", read.toolId, expected["tool"] as? String)
            try check("read.agent", read.agentId, expected["agent"] as? String)
            try check("read.blocked", read.blocked.map { "\($0)" }, expected["blocked"] as? String)
        }

        var reads = try (vector["reads"] as? [Any]).orThrow("no `reads`").makeIterator()
        var arms = try (vector["arms"] as? [Any]).orThrow("no `arms`").makeIterator()
        // Each arm's `asksForAi`; why the last step says nobody translates; whether it has the «Not now» remembered.
        var asks: [Bool] = []
        var blocked: SpiralCallTranslationBlock?
        var remembers = false
        // Without `disables` every turn-off is answered `200 applied`; with
        // it, every answer is used.
        let disableAnswers = vector["disables"] as? [Any]
        var disables = (disableAnswers ?? []).makeIterator()
        var calls: [[String?]] = []
        let write = try SpiralCallTranslationWrite(wanted: wanted, gesture: gesture(vector, turnsOn: wanted.isEnabled))
        var step = write.start()
        var first = true
        var lastRoom: SpiralRoomTools?
        // Every step until the store, the refusal or the failure: the outcome
        // and what the device keeps.
        func drive() throws -> (outcome: String, device: String?) {
            while true {
                switch step {
                case .readRoom:
                    let room: SpiralRoomTools?
                    if first {
                        room = try vector["firstReadFails"] as? Bool == true
                            ? nil
                            : callRoom(vector, armed: armed, noOwnAgent: noOwnAgent, reread: false)
                    } else {
                        calls.append(["read"])
                        // "gone": the agent the store is for is missing from this
                        // read; "fails": the read failed.
                        let read = try reads.next().orThrow("a read with no answer left")
                        let gone = read as? String == "gone"
                        room = try read as? String == "fails"
                            ? nil
                            : callRoom(vector, armed: gone ? NSNull() : read, noOwnAgent: noOwnAgent || gone, reread: true)
                    }
                    first = false
                    lastRoom = room
                    step = write.roomRead(roomTools: room, listenLanguage: listen)
                case let .arm(agentID, language, replacesToolID, asksForAi):
                    try check("the arm's agent", agentID, armAgent)
                    calls.append(["arm", language, replacesToolID])
                    asks.append(asksForAi)
                    step = try write.armed(arm: arms.next().map(armAnswer) ?? .armed)
                case let .disable(agentID, toolID):
                    // Each turn-off is for the own agent the tool is armed for.
                    let owner = lastRoom?.agents.first { agent in
                        agent.isMine && agent.tools.contains { $0.toolId == toolID }
                    }
                    try check("the turn-off's agent", agentID, owner?.agentId)
                    calls.append(["disable", toolID])
                    let (status, body) = try disableAnswers == nil
                        ? (UInt16(200), #"{"status":"applied","action_log_id":"l"}"#)
                        : answer((disables.next() as? [String: Any]).orThrow("a turn-off with no answer left"))
                    step = write.disabled(status: status, body: body)
                case let .store(listenLanguage, block, remembersNotNow):
                    (blocked, remembers) = (block, remembersNotNow)
                    return ("stored", listenLanguage)
                case let .refused(block, remembersNotNow):
                    (blocked, remembers) = (block, remembersNotNow)
                    return ("refused", "unchanged")
                case let .failed(remembersNotNow):
                    remembers = remembersNotNow
                    return ("failed", "unchanged")
                }
            }
        }
        let (outcome, device) = try drive()
        if disables.next() != nil { throw VectorFailure("turn-off answers left over") }
        if reads.next() != nil { throw VectorFailure("reads left over") }
        if arms.next() != nil { throw VectorFailure("arm answers left over") }
        try check("calls", calls, expectedCalls(vector["calls"]))
        try check("outcome", outcome, text(vector, "outcome"))
        try check("asks", asks, vector["asks"] as? [Bool] ?? [])
        try check("blocked", blocked.map { "\($0)" }, vector["blocked"] as? String)
        try check("remembers", remembers, vector["remembers"] as? Bool ?? false)
        try check("device", device, vector["device"] as? String)
    }

    /// What the person did; a case that turns translation off says none, as that makes no difference.
    private func gesture(_ vector: [String: Any], turnsOn: Bool) throws -> SpiralCallTranslationGesture {
        switch vector["gesture"] as? String {
        case "turnedOn": .turnedOn(neverAnswered: false)
        case "turnedOnNeverAnswered": .turnedOn(neverAnswered: true)
        case "assistantRow": .assistantRow
        case "language": .language(neverAnswered: false)
        case "languageNeverAnswered": .language(neverAnswered: true)
        case "inCall": .inCall(isLanguage: false)
        case "languageInCall": .inCall(isLanguage: true)
        case "afterNotNow": .afterNotNow(wasRow: false)
        case "afterNotNowToTheRow": .afterNotNow(wasRow: true)
        case nil where !turnsOn: .assistantRow
        case let other: throw VectorFailure("no gesture \(other ?? "nil")")
        }
    }

    /// An arm's answer: a word, or `{status, body}` as the backend or a proxy sent it, read as the app reads it.
    private func armAnswer(_ given: Any) throws -> SpiralCallTranslationArm {
        guard let word = given as? String else {
            let (status, body) = try answer((given as? [String: Any]).orThrow("no arm answer"))
            guard case .failed(let error) = spiralToolWriteResult(status: status, body: body, kind: .liveTranslate) else { return .armed }
            return .failed(error: error)
        }
        return switch word {
        case "ok": .armed
        case "not_now": .notNow
        case "not_asked": .notAsked
        case "duplicate": .failed(error: .duplicate)
        case "replaced_gone": .failed(error: .replacedGone)
        case "cap_reached": .failed(error: .capReached)
        default: throw VectorFailure("no arm answer \(word)")
        }
    }

    /// The room as `tools.rs`' `call_room` has it: another's agent `b1`, then
    /// the person's agent `extraOwn` with no tool, then the person's other
    /// agent `a2` when `otherOwn` is set (`otherOwnLater`: only in the reads
    /// after the first; `otherOwnReread`: what it holds in those reads, `null`
    /// for nothing), then the person's agent `a1` holding `armed`.
    private func callRoom(_ vector: [String: Any], armed: Any, noOwnAgent: Bool, reread: Bool) throws -> SpiralRoomTools {
        let later = vector["otherOwnLater"] as? Bool ?? false
        let otherOwn: Any = if reread, let rereadValue = vector["otherOwnReread"] {
            rereadValue
        } else if later, !reread {
            NSNull()
        } else {
            vector["otherOwn"] ?? NSNull()
        }
        let othersTool: [String: Any] = ["tool_kind": "live_translate", "trigger_kind": "on_voice_call", "target_language": "fr",
                                         "params": NSNull(), "trigger": NSNull(), "applies_to_viewer": "not_applicable"]
        var agents: [[String: Any]] = [[
            "agent_id": "b1", "matrix_user_id": "@assistant-bob:h", "display_name": "B", "is_mine": false,
            "tools": [othersTool]
        ]]
        if let extra = vector["extraOwn"] as? String {
            agents.append(ownAgent(extra, userID: "@assistant-ann-9:h", name: "A9", tools: []))
        }
        if !(otherOwn is NSNull) {
            agents.append(ownAgent("a2", userID: "@assistant-ann-2:h", name: "A2", tools: liveTranslate(otherOwn)))
        }
        if !noOwnAgent {
            agents.append(ownAgent("a1", userID: "@assistant-ann:h", name: "A", tools: liveTranslate(armed)))
        }
        return try roomTools(agents: agents)
    }

    /// The live translations an own agent holds, one or a list; `scope` is
    /// the speakers, everyone when absent; `"unreadable": true` is params this
    /// build can't read.
    private func liveTranslate(_ armed: Any) -> [[String: Any]] {
        if let several = armed as? [Any] { return several.flatMap(liveTranslate) }
        guard let armed = armed as? [String: Any] else { return [] }
        let language = armed["language"] ?? NSNull()
        let readable: [String: Any] = ["kind": "live_translate", "language": language]
        let params: Any = armed["unreadable"] as? Bool == true ? NSNull() : readable
        let trigger: [String: Any] = ["kind": "on_voice_call", "speaker_scope": armed["scope"] ?? "anyone"]
        return [[
            "id": armed["id"] ?? NSNull(), "tool_kind": "live_translate", "trigger_kind": "on_voice_call",
            "target_language": language, "params": params,
            "trigger": trigger,
            "applies_to_viewer": "not_applicable"
        ]]
    }

    private func ownAgent(_ agentID: String, userID: String, name: String, tools: [[String: Any]]) -> [String: Any] {
        ["agent_id": agentID, "matrix_user_id": userID, "display_name": name, "owner_user_id": "@ann:h",
         "is_mine": true, "tools": tools]
    }

    private func roomTools(agents: [[String: Any]]) throws -> SpiralRoomTools {
        let read: [String: Any] = ["room_id": "!r:h", "agents": agents]
        return try spiralRoomToolsParse(body: json(read)).orThrow("the room's read doesn't parse")
    }

    /// A turn-off's answer, `{status, body}`: the body as text, a JSON one
    /// written out, none as empty.
    private func answer(_ given: [String: Any]) throws -> (UInt16, String) {
        let status = try UInt16((given["status"] as? NSNumber).orThrow("a status").intValue)
        guard let body = given["body"], !(body is NSNull) else { return (status, "") }
        return try (status, body as? String ?? json(body))
    }

    private func expectedCalls(_ value: Any?) throws -> [[String?]] {
        try (value as? [[Any]]).orThrow("no `calls`").map { call in call.map { $0 as? String } }
    }

    // MARK: - Helpers

    /// `tests/vectors/SHA256` of the SDK the components were built from.
    private static let vectorsSHA256 = "972584e979fc5cafd00068d9996b3e2898b72393f4e3acd063e41fbfa3e741e0"

    private static let vectors: Result<[[String: Any]], Error> = Result {
        let url = try Bundle(for: RoomToolsVectorsBundleToken.self).url(forResource: "room-tools", withExtension: "json")
            .orThrow("room-tools.json is not in the test bundle")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == vectorsSHA256 else { throw VectorFailure("the vectors are not the SDK's: \(digest)") }
        return try (JSONSerialization.jsonObject(with: data) as? [[String: Any]]).orThrow("the vectors are not a list")
    }

    /// Area by area: every failure of an area, then the count.
    private func each(_ area: String, count: Int, _ check: ([String: Any]) throws -> Void) throws {
        let vectors = try Self.vectors.get().filter { $0["area"] as? String == area }
        #expect(vectors.count == count, "\(area)")
        var failures: [String] = []
        for vector in vectors {
            do {
                try check(vector)
            } catch {
                failures.append("\(vector["id"] ?? "?"): \(error)")
            }
        }
        #expect(failures.isEmpty, "\(area): \(failures.joined(separator: "\n"))")
    }

    private func json(_ object: Any) throws -> String {
        try String(bytes: JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]), encoding: .utf8)
            .orThrow("not UTF-8")
    }

    private func text(_ vector: [String: Any], _ field: String) throws -> String {
        try (vector[field] as? String).orThrow("no `\(field)`")
    }

    private func bool(_ vector: [String: Any], _ field: String) throws -> Bool {
        try (vector[field] as? Bool).orThrow("no `\(field)`")
    }

    private func texts(_ value: Any?) throws -> [String] {
        try (value as? [String]).orThrow("not a list of strings")
    }

    private func check<T: Equatable>(_ what: String, _ got: T, _ wanted: T) throws {
        if got != wanted { throw VectorFailure("\(what): got \(String(describing: got)), wanted \(String(describing: wanted))") }
    }
}

private final class RoomToolsVectorsBundleToken { }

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
