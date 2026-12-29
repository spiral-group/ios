//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, SDK spiral.10): agent documents for previews, the lab and tests, written as a runtime publishes
// them and read by Rust, so what the document derives (its languages, standing by, a limit's stop) is never made up here.

import Foundation
import MatrixRustSDK

nonisolated extension SpiralAgentState {
    static func make(translation: SpiralAgentTranslation = .none,
                     recording: Bool = false,
                     summaryArmed: Bool = false,
                     conversation: Bool = false,
                     lifecycle: SpiralAgentLifecycle = .live,
                     leavingReason: SpiralAgentStopReason? = nil,
                     callGate: SpiralAgentCallGate? = nil,
                     holdsRecording: Bool? = nil) -> SpiralAgentState {
        let state = SpiralAgentState(lifecycle: lifecycle,
                                     leavingReason: leavingReason,
                                     modeEpoch: nil,
                                     callGate: callGate,
                                     isRecording: recording,
                                     holdsRecording: holdsRecording ?? recording,
                                     isSummaryArmed: summaryArmed,
                                     isConversationActive: conversation,
                                     translation: translation)
        return spiralAgentStateParse(raw: state.rawDocument) ?? state
    }

    /// The document as the agent publishes it under `spiral.agent.state`.
    var rawDocument: String {
        var functions = [[String: Any]]()
        if holdsRecording { functions.append(["kind": "recording", "active": isRecording]) }
        if isSummaryArmed { functions.append(["kind": "summary", "armed": true]) }
        if isConversationActive { functions.append(["kind": "conversation", "active": true]) }
        if translation != .none { functions.append(translation.rawFunction) }
        var document: [String: Any] = ["v": 6, "agent": true, "lifecycle": lifecycle == .leaving ? "leaving" : "live", "functions": functions]
        document["leaving_reason"] = leavingReason?.wire
        document["call"] = callGate.map { $0 == .waiting ? "waiting" : "live" }
        document["mode_epoch"] = modeEpoch
        // Sorted, so the same state is the same string: the app reads it as a change token.
        return (try? JSONSerialization.data(withJSONObject: document, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

nonisolated extension SpiralAgentTranslation {
    static var none: SpiralAgentTranslation {
        .make(isActive: false)
    }

    /// The facts of a translation; what Rust derives from them is filled in by `SpiralAgentState.make`.
    static func make(isActive: Bool,
                     style: SpiralTranslationStyle? = nil,
                     source: SpiralTranslationSource? = nil,
                     forLanguage: String? = nil,
                     pocket: [String]? = nil,
                     owner: String? = nil,
                     lanes: [SpiralTranslationLane] = [],
                     stoppedReason: SpiralAgentStopReason? = nil) -> SpiralAgentTranslation {
        SpiralAgentTranslation(isActive: isActive, style: style, source: source, forLanguage: forLanguage, pocket: pocket, owner: owner,
                               lanes: lanes, stoppedReason: stoppedReason, languages: [], producedLanguages: [], isStandby: false, isStoppedByLimit: false)
    }

    /// Producing `language` for `speakers` in the Live style.
    static func producing(_ language: String, speakers: [String], owner: String? = nil) -> SpiralAgentTranslation {
        .make(isActive: true, style: .simultaneous, source: .override, forLanguage: language, owner: owner,
              lanes: speakers.map { SpiralTranslationLane(speaker: $0, language: language) })
    }

    fileprivate var rawFunction: [String: Any] {
        var function: [String: Any] = ["kind": "translation",
                                       "active": isActive,
                                       "lanes": lanes.map { ["speaker": $0.speaker, "input": "voice", "language": $0.language] }]
        function["style"] = style.map { $0 == .consecutive ? "consecutive" : "simultaneous" }
        function["source"] = source.map { $0 == .roomTool ? "room_tool" : "override" }
        function["for_language"] = forLanguage
        function["pocket"] = pocket
        function["owner"] = owner
        function["stopped"] = stoppedReason.map { ["reason": $0.wire] }
        return function
    }
}

nonisolated extension SpiralAgentStopReason {
    /// The reason as the document writes it.
    var wire: String {
        switch self {
        case .ownerStopped: "owner_stopped"
        case .ownerLeft: "owner_left"
        case .aiLimit: "ai_limit"
        case .translationPaused: "translation_paused"
        case .callCap: "call_cap"
        case .ended: "ended"
        }
    }
}

nonisolated extension NativeCallAgents {
    /// The agents of a call that is up and answered, as Rust's roster has them: `participants` name who is there, the agents by
    /// their role.
    static func make(participants: [NativeCallParticipant],
                     documents: [String: SpiralAgentState] = [:],
                     speaking: Set<String> = [],
                     languages: [String: String] = [:],
                     isAnswered: Bool = true) -> NativeCallAgents {
        let agents = Set(participants.filter { $0.role == .agent }.map(\.userID)).union(documents.keys)
        return NativeCallAgents(roster: SpiralCallRoster(link: .up,
                                                         agents: agents.sorted(),
                                                         documents: documents.sorted { $0.key < $1.key }.map { SpiralCallAgentDocument(userId: $0.key, state: $0.value) },
                                                         speakers: Set(participants.map(\.userID)).sorted(),
                                                         languages: languages),
                                speaking: speaking,
                                isAnswered: isAnswered)
    }
}

extension NativeCallScreenViewState {
    /// Gives the call's agents these documents, for the people `participants` name.
    mutating func setAgents(_ documents: [String: SpiralAgentState] = [:], speaking: Set<String> = [], languages: [String: String] = [:]) {
        setAgents(.make(participants: participants, documents: documents, speaking: speaking, languages: languages))
    }

    /// Gives the call these agents, with the REC that one look at them lights.
    mutating func setAgents(_ agents: NativeCallAgents) {
        callAgents = agents
        isRecording = spiralCallRecordingCover(memory: .fresh, roster: agents.roster, inputs: .init(ownAgents: nil, people: [], refusal: nil), nowMs: 0).isRecording
    }
}
