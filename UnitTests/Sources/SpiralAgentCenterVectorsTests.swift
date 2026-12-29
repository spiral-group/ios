//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// The Agent Center of a call (R8) through the Swift binding, as scripts of steps: what was asked and answered, the
/// effects Rust gives back, and the snapshot after. Android runs the same file.
struct SpiralAgentCenterVectorsTests {
    @Test
    func rustRunsEveryScriptAsAgreed() throws {
        let vectors = try SpiralCallVectors("agent-center", sha256: "f1d98e8ff164b8dd449a63813c2e1a6a9c60a6c710384858cbc1081584abb155")
        #expect(vectors.cases.count == 409)
        for vector in vectors.cases {
            do {
                let problem = try run(vector)
                #expect(problem == nil, "\(vector.text("id")) «\(vector.text("from"))»: \(problem ?? "")")
            } catch {
                Issue.record("\(vector.text("id")) «\(vector.text("from"))»: \(error)")
            }
        }
    }

    // MARK: - A script

    private enum Done {
        case step(SpiralAgentCenterStep)
        case value(Any?)
        case nothing
    }

    private func run(_ vector: SpiralVectorObject) throws -> String? {
        let given = vector.object("given")
        let center = SpiralAgentCenter(config: .init(roomId: given.text("room"), isConfigured: given.flag("configured", default: true)))
        var now: UInt64 = 0
        for (index, step) in vector.objects("steps").enumerated() {
            let what = step.object("do")
            now = what.timeOrNil("now") ?? now
            let done = try perform(what, on: center, now: now)
            let expected = step.object("expect")
            if case .step(let step) = done, let problem = undoEnds(step) { return "step \(index) (\(what.text("op"))) \(problem)" }
            for key in expected.fields.keys.sorted() {
                if let problem = try check(key, expected, done, center) { return "step \(index) (\(what.text("op"))) \(problem)" }
            }
        }
        return nil
    }

    /// Each «Undo» that ended is told how, in the order of its `Ended`.
    private func undoEnds(_ step: SpiralAgentCenterStep) -> String? {
        let ended = step.effects.compactMap { effect -> [Any]? in
            guard case .ended(.undoChatTranslation(let agent), let isDone) = effect else { return nil }
            return [agent, isDone]
        }
        return spiralDiffers(step.undoEnds.map { [$0.agentMxid, $0.end == .done] as [Any?] }, ended, at: "each undo's end")
    }

    private func check(_ key: String, _ expected: SpiralVectorObject, _ done: Done, _ center: SpiralAgentCenter) throws -> String? {
        if key == "value" {
            guard case .value(let value) = done else { return "it answers no value" }
            return exactly(value, expected[key], at: "value")
        }
        if key == "snapshot" {
            if let problem = spiralDiffers(SpiralAgentCenterVectorText.fields(center.snapshot()), expected[key], at: "snapshot") { return problem }
            guard case .step(let step) = done, let snapshot = step.snapshot else { return nil }
            return spiralDiffers(SpiralAgentCenterVectorText.fields(snapshot), expected[key], at: "the step's snapshot")
        }
        guard case .step(let step) = done else { return "\(key): it is no step" }
        switch key {
        case "effects":
            return spiralDiffers(step.effects.map(SpiralAgentCenterVectorText.text), expected[key], at: key)
        case "changed":
            return spiralDiffers(step.snapshot != nil, expected[key], at: key)
        case "used":
            return spiralDiffers(step.usedSessions, expected[key], at: key)
        case "undo_ends":
            return spiralDiffers(step.undoEnds.map { [$0.agentMxid, "\($0.end)"] }, expected[key], at: key)
        case "next_look_at_ms":
            return spiralDiffers(step.nextLookAtMs, expected[key], at: key)
        case "bodies":
            for (ticket, body) in expected.object(key).fields {
                let sent = step.effects.compactMap { effect -> String? in
                    guard case .request(UInt64(ticket), let request) = effect else { return nil }
                    return switch request {
                    case .putControl(_, _, let body), .attach(_, let body): body
                    default: nil
                    }
                }.first
                let got = try JSONSerialization.jsonObject(with: Data(#require(sent).utf8)) as? NSObject
                if got != body as? NSObject { return "body \(ticket): \(sent ?? "") isn't \(body)" }
            }
            return nil
        default:
            return "unknown expectation \(key)"
        }
    }

    /// Unlike a snapshot's subset, a value has no field the vector doesn't name.
    private func exactly(_ got: Any?, _ expected: Any?, at path: String) -> String? {
        if let got = got as? [String: Any?], let expected = expected as? [String: Any], Set(got.keys) != Set(expected.keys) {
            return "\(path): \(got) isn't \(expected)"
        }
        return spiralDiffers(got, expected, at: path)
    }

    private func perform(_ what: SpiralVectorObject, on center: SpiralAgentCenter, now: UInt64) throws -> Done {
        switch what.text("op") {
        case "pocket_pair_changed":
            center.pocketPairChanged(sessionId: what.textOrNil("session") ?? "session-1", pair: what["pair"] as? [String])
            return .nothing
        case "my_language_changed":
            center.myLanguageChanged(language: what.text("language"))
            return .nothing
        case "stage":
            let own = what.texts("roster")
            let roster = SpiralTranslationVectorFacts.roster(agents: own)
            return .value(SpiralAgentCenterVectorText.value(center.stage(roster: roster, ownAgents: own, pickedAgentId: what.textOrNil("picked"))))
        case "block":
            let shown = what["own"].map { _ in what.object("own") }
            let own = shown.map { [$0.text("mxid")] } ?? []
            let block = center.translationBlock(roster: SpiralTranslationVectorFacts.roster(agents: own), ownAgents: own,
                                                ownShown: shown.map(Self.shown), pickedAgentId: what.textOrNil("picked"))
            return .value(block.map { "\($0)".replacing(/[A-Z]/) { "_\($0.output.lowercased())" } })
        case "overrides":
            let overrides = center.overrides(agentMxid: what.text("mxid"), nowMs: now)
            return .value(["languages": overrides.languages, "recording": overrides.recording, "summary": overrides.summary,
                           "conversation": overrides.conversation, "leaving": overrides.isLeaving] as [String: Any?])
        case "switch_write_out":
            return try .value(center.switchWriteOut(sessionId: what.text("session"), control: control(what)))
        case "start_failure":
            let given = what.object("candidate")
            let candidate = SpiralAgentCenterCandidate(id: given.text("id"), mxid: given.text("mxid"), displayName: given.text("name"), avatarMxc: nil,
                                                       isRoomMember: given.flag("member"), isPaused: given.flag("paused"))
            let failure = try spiralAgentCenterStartFailure(candidate: candidate, joinFailure: Self.joinFailure(what["failure"]), joinCheck: Self.joinCheck(what["check"]))
            return .value(failure.map(SpiralAgentCenterVectorText.value))
        default:
            return try .step(step(what, on: center, now: now))
        }
    }

    private func step(_ what: SpiralVectorObject, on center: SpiralAgentCenter, now: UInt64) throws -> SpiralAgentCenterStep {
        let op = what.text("op")
        let session = what.text("session")
        switch op {
        case "reload": return center.reload(nowMs: now)
        case "refresh_join_checks": return center.refreshJoinChecks(nowMs: now)
        case "attach":
            let given = what.object("params")
            let params = SpiralAttachParams(translation: given["translation"].map { _ in translation(given.object("translation")) },
                                            recording: given.flag("recording"), summary: given.flag("summary"), conversation: given.flag("conversation"))
            return center.attach(agentId: what.text("agent"), params: params, job: job(what.textOrNil("job")), nowMs: now)
        case "remove": return center.remove(sessionId: session, nowMs: now)
        case "resume": return center.resume(agentId: what.text("agent"), nowMs: now)
        case "remove_from_chat": return center.removeFromChat(agentMxid: what.text("mxid"), nowMs: now)
        case "set_switch": return try center.setSwitch(sessionId: session, control: control(what), enabled: what.flag("enabled"), nowMs: now)
        case "set_translation": return center.setTranslation(sessionId: session, params: translation(what.object("params")), nowMs: now)
        case "disable_translation": return center.disableTranslation(sessionId: session, errorRow: row(what.textOrNil("row")), nowMs: now)
        case "undo_chat_translation": return center.undoChatTranslation(agentMxid: what.text("mxid"), nowMs: now)
        case "switch_to_interpreter": return center.switchToInterpreter(sessionId: session, pair: what.texts("pair"), nowMs: now)
        case "switch_to_talk": return center.switchToTalk(sessionId: session, nowMs: now)
        case "try_again":
            let given = what.object("facts")
            let facts = SpiralTryAgainFacts(isTranslationOn: given.flag("translation"), isSummaryOn: given.flag("summary"), isRecordingOn: given.flag("recording"),
                                            isTalking: given.flag("talking"), ownLanguage: given.textOrNil("own_language"), myLanguage: given.textOrNil("my_language") ?? "en")
            return try center.tryAgain(job: #require(job(what.text("job"))), facts: facts, nowMs: now)
        case "settle":
            let documents = try what.object("documents").fields.mapValues { document in
                try #require(SpiralCallVectorFacts.document(document).flatMap { spiralAgentStateParse(raw: $0) })
            }
            let roster = SpiralTranslationVectorFacts.roster(link: what.text("link") == "up" ? .up : .connecting,
                                                             agents: what.texts("agents"), documents: documents, speakers: what.texts("people"))
            return center.settle(roster: roster, nowMs: now)
        case "clear_error": return center.clearError()
        case "look": return center.look(nowMs: now)
        case "stop": return center.stop()
        case "answer": return try center.answer(ticket: what.time("ticket"), answer: answer(what), nowMs: now)
        default: throw Unknown(what: "op \(op)")
        }
    }

    // MARK: - What a script gives

    private struct Unknown: Error { let what: String }

    private func answer(_ what: SpiralVectorObject) throws -> SpiralAgentCenterAnswer {
        if what.has("http") {
            let http = what.items("http")
            let body = http.count > 1 && !(http[1] is NSNull) ? try SpiralCallVectorFacts.document(http[1]) ?? "" : ""
            return .http(status: UInt16((http[0] as? NSNumber)?.intValue ?? 0), body: body, retryAfterS: http.count > 2 ? (http[2] as? NSNumber)?.uint32Value : nil)
        }
        if what.has("own_agents") {
            let agents = what.objects("own_agents").map {
                SpiralAgentCenterOwnAgent(id: $0.text("id"), mxid: $0.text("mxid"), displayName: $0.text("name"), avatarMxc: $0.textOrNil("avatar"),
                                          lifecycleState: $0.textOrNil("state") ?? "active")
            }
            return .ownAgents(agents: what["own_agents"].map { _ in agents })
        }
        if what.has("catalog") {
            let languages = what.rows("catalog").map { SpiralCatalogLanguage(code: $0[0] ?? "", displayName: $0[1] ?? "") }
            return .catalog(languages: what["catalog"].map { _ in languages })
        }
        if what.has("room") {
            let room = what.object("room")
            return .room(room: what["room"].map { _ in .init(members: room.texts("members"), canKick: room.flag("can_kick")) })
        }
        if what.has("done") { return .done(ok: what.flag("done")) }
        if what.has("kick") {
            let kick = what.object("kick")
            let memberships: [SpiralAgentCenterMembership] = [.join, .invite, .knock, .leave, .ban]
            let membership = try kick.textOrNil("membership").map { name in try #require(memberships.first { "\($0)" == name }) }
            return .kick(ok: kick.flag("ok"), membership: membership)
        }
        if what.has("resumed") { return .resumed(ok: what.flag("resumed")) }
        if what.flag("cancelled") { return .cancelled }
        throw Unknown(what: "answer \(what.fields)")
    }

    private func control(_ what: SpiralVectorObject) throws -> SpiralVoiceSwitch {
        try #require([SpiralVoiceSwitch.recording, .summary, .conversation].first { "\($0)" == what.text("control") })
    }

    private func job(_ name: String?) -> SpiralAssistantJob? {
        SpiralAssistantJob.allCases.first { "\($0)" == name }
    }

    private func row(_ name: String?) -> SpiralAgentCenterRow {
        [SpiralAgentCenterRow.mainJob, .translation, .recording, .summary, .remove].first { spiralSnakeCase("\($0)") == name } ?? .translation
    }

    private func translation(_ params: SpiralVectorObject) -> SpiralVoiceTranslationParams {
        params.textOrNil("for").map { .forLanguage(language: $0) } ?? .pocket(pair: params.texts("pocket"))
    }

    private static func shown(_ facts: SpiralVectorObject) -> SpiralAgentShown {
        let languages = facts.texts("languages")
        return SpiralAgentShown(presence: .present, event: .idle(role: nil, languages: languages), languages: languages, style: nil, isRecording: false,
                                isSummaryArmed: false, isConversationActive: facts.flag("talking"), isPaused: false, isStandby: false, isAiring: false,
                                isTranslating: !languages.isEmpty)
    }

    private static func pause(_ value: Any?) -> SpiralAgentPause? {
        switch value {
        case let until as [String: Any]: .until(atEpochMs: (until["until"] as? NSNumber)?.int64Value ?? 0)
        case is String: .untilChanged
        default: nil
        }
    }

    private static func joinFailure(_ value: Any?) throws -> SpiralAgentCenterJoinFailure? {
        if let paused = (value as? [String: Any])?["category_paused"] as? [String: Any] {
            return .categoryPaused(category: paused["category"] as? String ?? "", pause: pause(paused["pause"]))
        }
        guard let name = value as? String else { return nil }
        let failures: [SpiralAgentCenterJoinFailure] = [.paused, .aiConsentOwner, .aiConsentRoom, .askToJoin, .budgetReached, .cannotJoinCalls, .failed, .needsUpdate]
        return try #require(failures.first { spiralSnakeCase("\($0)") == name })
    }

    private static func joinCheck(_ value: Any?) throws -> SpiralVoiceJoinCheck? {
        if let paused = value as? [String: Any] {
            return .categoryPaused(pause: pause(paused["category_paused"]))
        }
        guard let name = value as? String else { return nil }
        let checks: [SpiralVoiceJoinCheck] = [.ok, .paused, .aiConsentOwner, .askToJoin, .aiConsentRoom, .budgetReached, .unknown]
        return try #require(checks.first { spiralSnakeCase("\($0)") == name })
    }
}

// MARK: - What Rust says, as the scripts write it

/// `aiConsentOwner` → `ai_consent_owner`.
func spiralSnakeCase(_ name: String) -> String {
    name.map { $0.isUppercase ? "_\($0.lowercased())" : String($0) }.joined()
}

private enum SpiralAgentCenterVectorText {
    static func text(_ effect: SpiralAgentCenterEffect) -> String {
        switch effect {
        case .request(let ticket, let request): "request:\(ticket):\(text(request))"
        case .cancel(let ticket): "cancel:\(ticket)"
        case .invite(let ticket, let agent): "invite:\(ticket):\(agent)"
        case .kick(let ticket, let agent): "kick:\(ticket):\(agent)"
        case .readRoom(let ticket): "read_room:\(ticket)"
        case .refreshTranslationFacts(let ticket): "facts:\(ticket)"
        case .moveTranslationToMyLanguage(let session, let language): "move:\(session):\(language)"
        case .toggleJob(let job): "toggle:\(job)"
        case .ended(let action, let isDone): "ended:\(text(action)):\(isDone)"
        }
    }

    private static func text(_ request: SpiralAgentCenterRequest) -> String {
        switch request {
        case .listSessions: "list_sessions"
        case .readControls(let session): "read_controls:\(session)"
        case .putControl(let session, let control, _): "put_control:\(session):\(control)"
        case .readProgress(let session): "read_progress:\(session)"
        case .joinCheck(let agent): "join_check:\(agent)"
        case .attach(let agent, _): "attach:\(agent)"
        case .end(let session): "end:\(session)"
        case .readUsage(let agent): "read_usage:\(agent)"
        case .listOwnAgents: "list_own_agents"
        case .readCatalog: "read_catalog"
        case .resume(let agent): "resume:\(agent)"
        }
    }

    private static func text(_ action: SpiralAgentCenterAction) -> String {
        switch action {
        case .reload: "reload"
        case .joinChecks: "join_checks"
        case .attach(let agent): "attach:\(agent)"
        case .remove(let session): "remove:\(session)"
        case .resume(let agent): "resume:\(agent)"
        case .removeFromChat(let agent): "remove_from_chat:\(agent)"
        case .switch(let session, let control): "switch:\(session):\(control)"
        case .translation(let session): "translation:\(session)"
        case .pocketSwitch(let session): "pocket:\(session)"
        case .undoChatTranslation(let agent): "undo:\(agent)"
        }
    }

    private static func text(_ fact: SpiralAgentCenterFact) -> String {
        switch fact {
        case .recording(let isOn): "recording:\(isOn ? "on" : "off")"
        case .summary(let isOn): "summary:\(isOn ? "on" : "off")"
        case .conversation(let isOn): "conversation:\(isOn ? "on" : "off")"
        case .translation(let languages): "translation:\(languages.joined(separator: ","))"
        case .leaving: "leaving"
        }
    }

    static func value(_ stage: SpiralOwnAssistantStage) -> Any? {
        switch stage {
        case .inCall(let agent): ["in_call": agent] as [String: Any?]
        case .joining(let agent, let session): ["joining": agent, "session": session] as [String: Any?]
        case .notInCall(let agent): ["not_in_call": agent] as [String: Any?]
        case .loading, .unavailable, .noAssistant: spiralSnakeCase("\(stage)")
        }
    }

    static func value(_ failure: SpiralAgentCenterJoinFailure) -> Any? {
        if case .categoryPaused(let category, let pause) = failure {
            return ["category_paused": ["category": category, "pause": pause.map(value)] as [String: Any?]] as [String: Any?]
        }
        return spiralSnakeCase("\(failure)")
    }

    private static func value(_ check: SpiralVoiceJoinCheck) -> Any? {
        if case .categoryPaused(let pause) = check { return ["category_paused": pause.map(value)] as [String: Any?] }
        return spiralSnakeCase("\(check)")
    }

    private static func value(_ pause: SpiralAgentPause) -> Any? {
        switch pause {
        case .until(let at): ["until": at] as [String: Any?]
        case .untilChanged: "until_changed"
        }
    }

    private static func value(_ error: SpiralAgentCenterError) -> Any? {
        switch error {
        case .rejected(let detail): ["rejected": detail] as [String: Any?]
        case .conversationRefused(let detail): ["conversation_refused": detail] as [String: Any?]
        case .translationPaused(let refusal):
            ["translation_paused": ["reason": spiralSnakeCase("\(refusal.reason)"), "until": refusal.pauseUntilEpochMs] as [String: Any?]] as [String: Any?]
        case .conflict, .gone, .agentLeft, .agentPaused, .unavailable: spiralSnakeCase("\(error)")
        }
    }

    private static func value(_ scope: SpiralAgentCenterErrorScope) -> Any? {
        switch scope {
        case .session(let session, let row): ["session": session, "row": spiralSnakeCase("\(row)")] as [String: Any?]
        case .agent(let agent): ["agent": agent] as [String: Any?]
        case .foreign(let agent): ["foreign": agent] as [String: Any?]
        case .global: "global"
        }
    }

    private static func value(_ stop: SpiralAgentCenterLimitStop) -> Any? {
        switch stop {
        case .limitReached(let isWeekly): ["limit_reached": ["weekly": isWeekly] as [String: Any?]] as [String: Any?]
        case .categoryPaused(let category, let until): ["category_paused": ["category": category, "until": until] as [String: Any?]] as [String: Any?]
        }
    }

    private static func fields(_ artifact: SpiralAgentCenterArtifact) -> [String: Any?] {
        var delivery: Any? = spiralSnakeCase("\(artifact.delivery)")
        if case .delivered(let target) = artifact.delivery { delivery = ["delivered": target] as [String: Any?] }
        return ["enabled": artifact.isEnabled, "stopped": artifact.isStopped, "revision": artifact.revision, "delivery": delivery]
    }

    private static func fields(_ session: SpiralAgentCenterSession) -> [String: Any?] {
        let translation = session.translation
        let intent: [String: Any?] = ["revision": translation.revision,
                                      "source": translation.source.map { spiralSnakeCase("\($0)") },
                                      "style": translation.style.map { "\($0)" },
                                      "for_language": translation.forLanguage,
                                      "pocket": translation.pocket,
                                      "lanes": translation.lanes.map { [$0.speaker, $0.input, $0.language] },
                                      "on": translation.isOn,
                                      "standby": translation.isStandby,
                                      "syncing": translation.isSyncing,
                                      "stopped_reason": translation.stoppedReason.map { spiralSnakeCase("\($0)") },
                                      "pause": translation.pause.map(value),
                                      "languages": translation.languages]
        let conversation: [String: Any?] = ["available": session.conversation.isAvailable, "revision": session.conversation.revision]
        return ["id": session.sessionId, "agent": session.agentMxid, "ending": session.isEnding, "read": session.isControlsRead,
                "recording": fields(session.recording), "summary": fields(session.summary), "translation": intent, "conversation": conversation]
    }

    static func fields(_ snapshot: SpiralAgentCenterSnapshot) -> [String: Any?] {
        let candidates: [[String: Any?]] = snapshot.candidates.map {
            ["id": $0.id, "mxid": $0.mxid, "name": $0.displayName, "avatar": $0.avatarMxc, "member": $0.isRoomMember, "paused": $0.isPaused]
        }
        let writes: [[String: Any?]] = snapshot.ownerWrites.map { ["agent": $0.agentMxid, "fact": text($0.fact), "expires": $0.expiresAtMs] }
        let refusal: [String: Any?]? = snapshot.recordingRefusal.map { ["agent": $0.agent, "owner": $0.owner, "at": $0.atMs] }
        let checks: [String: Any?] = Dictionary(uniqueKeysWithValues: snapshot.joinChecks.map { ($0.agentId, value($0.check)) })
        let failures: [String: Any?] = Dictionary(uniqueKeysWithValues: snapshot.joinFailures.map { ($0.agentId, value($0.failure)) })
        let starts: [String: Any?] = Dictionary(uniqueKeysWithValues: snapshot.joinStartedAtMs.map { ($0.sessionId, $0.atMs) })
        return ["configured": snapshot.isConfigured,
                "available": snapshot.isAvailable,
                "loading": snapshot.isLoading,
                "finished_read": snapshot.hasFinishedRead,
                "sessions": snapshot.sessions.map { fields($0) },
                "candidates": candidates,
                "languages": snapshot.availableLanguages.map { [$0.code, $0.displayName] },
                "error": snapshot.lastError.flatMap(value),
                "scope": value(snapshot.lastErrorScope),
                "own_agents": snapshot.ownAgentMxids,
                "own_agents_read": snapshot.isOwnAgentsRead,
                "join_checks": checks,
                "join_checks_asked": snapshot.joinChecksAsked,
                "checking_joins": snapshot.isCheckingJoins,
                "join_failures": failures,
                "join_started": starts,
                "accepted": snapshot.acceptedAttaches,
                "can_kick": snapshot.canRemoveOthersFromChat,
                "limit": snapshot.limitStop.flatMap(value),
                "owner_writes": writes,
                "recording_refusal": refusal,
                "in_flight": snapshot.actionsInFlight.map { text($0) },
                "switching": snapshot.switchingJob.map { "\($0)" }]
    }
}
