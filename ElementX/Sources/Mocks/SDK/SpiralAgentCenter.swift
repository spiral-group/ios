//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK

/// A call's Agent Center brought to a state through Rust's own steps, every request answered at once with what the
/// backend would send. What a preview or a test shows is so a state the app can be in, decided by the rules the app runs.
final class NativeAgentCenterFixture {
    struct Session {
        struct Artifact {
            var isEnabled = false
            var isStopped = false
            var revision: Int32 = 0
            /// `pending`, `delivered`, `failed`.
            var delivery: String?
            var target: String?
        }

        var id = "session-1"
        var agent: String
        /// `pending_join`, `active`, `ending`.
        var state = "active"
        var recording = Artifact()
        var summary = Artifact()
        /// `effective`, as the wire has it (ADR-0094 A.3).
        var translation: [String: Any] = ["source": "off", "lanes": [[String: Any]]()]
        var translationRevision: Int32 = 0
        var isTalkAvailable = false
        var talkRevision: Int32 = 0

        /// Turned on for `language`, by the owner or the chat's tool.
        static func translation(into language: String, lanes speakers: [String] = [], source: String = "override", isStandby: Bool = false,
                                isSyncing: Bool = false, isPaused: Bool = false) -> [String: Any] {
            var effective: [String: Any] = ["source": source, "for_language": language, "lanes": lanes(speakers, language), "standby": isStandby, "syncing": isSyncing]
            if isPaused {
                effective["stopped_reason"] = "translation_paused"
                effective["paused"] = true
            } else {
                effective["style"] = "simultaneous"
            }
            return effective
        }

        /// The pocket interpreter of the owner's own chat.
        static func interpreter(_ pair: [String], of owner: String) -> [String: Any] {
            ["source": "override", "style": "consecutive", "pocket": pair, "lanes": pair.flatMap { lanes([owner], $0) }]
        }

        private static func lanes(_ speakers: [String], _ language: String) -> [[String: Any]] {
            speakers.map { ["speaker": $0, "input": "voice", "language": language] }
        }
    }

    let center: SpiralAgentCenter
    let roomID = "!room:example.org"
    var now = SpiralCallClock.now

    // What the backend and the room answer.
    /// False: the platform doesn't answer.
    var isReachable = true
    var sessions: [Session] = []
    var ownAgents: [SpiralAgentCenterOwnAgent] = []
    var catalog: [SpiralCatalogLanguage] = []
    var canKick = false
    /// A join check's `reason`, for every own agent.
    var joinCheck = "ok"
    /// Why the session an add made ended; nil while it is on its way.
    var endReason: String?

    init(isConfigured: Bool = true) {
        center = SpiralAgentCenter(config: .init(roomId: roomID, isConfigured: isConfigured))
    }

    /// Reads everything and answers it all.
    func load() {
        run(center.reload(nowMs: now))
    }

    /// Whether each own agent can come.
    func check() {
        run(center.refreshJoinChecks(nowMs: now))
    }

    /// Answers what the step asks, and what those answers ask, until nothing is left out.
    func run(_ step: SpiralAgentCenterStep) {
        var effects = step.effects
        while !effects.isEmpty {
            guard let (ticket, answer) = answer(effects.removeFirst()) else { continue }
            effects += center.answer(ticket: ticket, answer: answer, nowMs: now).effects
        }
    }

    /// The clock moves to what Rust waits for, as the app's timer has it look.
    func look(after milliseconds: UInt64) {
        now += milliseconds
        run(center.look(nowMs: now))
    }

    func snapshot(tool: NativeCallTranslationTool? = nil) -> NativeAgentCenterSnapshot {
        var snapshot = NativeAgentCenterSnapshot(center)
        snapshot.take(center.snapshot(), now: now)
        snapshot.translationFacts.tool = tool
        return snapshot
    }

    // MARK: - Private

    private func answer(_ effect: SpiralAgentCenterEffect) -> (UInt64, SpiralAgentCenterAnswer)? {
        switch effect {
        case .request(let ticket, let request): (ticket, isReachable ? answer(request) : unanswered(request))
        case .readRoom(let ticket): (ticket, .room(room: .init(members: ownAgents.map(\.mxid), canKick: canKick)))
        case .invite(let ticket, _): (ticket, .done(ok: true))
        // Refused: what a removal from the chat shows then is the only thing a fixture asks of a kick.
        case .kick(let ticket, _): (ticket, .kick(ok: false, membership: nil))
        case .refreshTranslationFacts(let ticket): (ticket, .done(ok: true))
        case .cancel, .moveTranslationToMyLanguage, .toggleJob, .ended: nil
        }
    }

    private func unanswered(_ request: SpiralAgentCenterRequest) -> SpiralAgentCenterAnswer {
        switch request {
        case .listOwnAgents: .ownAgents(agents: nil)
        case .readCatalog: .catalog(languages: nil)
        case .resume: .resumed(ok: false)
        default: .http(status: 0, body: "")
        }
    }

    private func answer(_ request: SpiralAgentCenterRequest) -> SpiralAgentCenterAnswer {
        switch request {
        case .listOwnAgents:
            return .ownAgents(agents: ownAgents)
        case .readCatalog:
            return .catalog(languages: catalog)
        case .resume:
            return .resumed(ok: true)
        case .listSessions:
            return http(200, ["items": sessions.map { ["id": $0.id, "agent_mxid": $0.agent, "room_id": roomID, "state": $0.state] }])
        case .readControls(let sessionID):
            guard let session = sessions.first(where: { $0.id == sessionID }) else { return http(410, ["type": "/errors/gone"]) }
            return http(200, controls(of: session))
        case .readProgress(let sessionID):
            guard let endReason else { return http(200, ["id": sessionID, "state": "pending_join"]) }
            return http(200, ["id": sessionID, "state": "ended", "end_reason": endReason])
        case .joinCheck:
            return http(200, ["reason": joinCheck])
        case .attach:
            return http(202, ["session_id": sessions.first?.id ?? "session-1"])
        case .readUsage:
            return http(200, ["current": ["period": "week", "categories": [["category": "calls", "used_percent": 100, "paused": true]]]])
        case .putControl, .end:
            return http(500, [:])
        }
    }

    private func controls(of session: Session) -> [String: Any] {
        func row(_ control: String, _ isOn: Bool, _ revision: Int32) -> [String: Any] {
            ["control": control, "state": isOn ? "enabled" : "disabled", "revision": revision]
        }
        var artifacts: [String: Any] = ["recording_enabled": session.recording.isEnabled,
                                        "recording_stopped": session.recording.isStopped,
                                        "summary_enabled": session.summary.isEnabled]
        artifacts["recording_delivery"] = session.recording.delivery
        artifacts["recording_delivery_target"] = session.recording.target
        artifacts["summary_delivery"] = session.summary.delivery
        artifacts["summary_delivery_target"] = session.summary.target
        return ["session_id": session.id,
                "effective": session.translation,
                "call_artifacts": artifacts,
                "conversation": ["active": false, "available": session.isTalkAvailable, "revision": session.talkRevision],
                "overrides": [row("recording", session.recording.isEnabled, session.recording.revision),
                              row("summary", session.summary.isEnabled, session.summary.revision),
                              row("translation", session.translation["source"] as? String != "off", session.translationRevision)]]
    }

    private func http(_ status: UInt16, _ body: [String: Any]) -> SpiralAgentCenterAnswer {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return .http(status: status, body: String(decoding: data, as: UTF8.self))
    }
}

extension NativeAgentCenterRoom {
    /// A room nobody reads or changes.
    static var none: NativeAgentCenterRoom {
        NativeAgentCenterRoom { nil } invite: { _ in false } kick: { _ in (false, nil) }
    }
}
