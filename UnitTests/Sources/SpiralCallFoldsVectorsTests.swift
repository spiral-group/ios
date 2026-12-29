//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// Rust's folds through the Swift binding: who is effectively in the call through a lost link, and who is heard in
/// translation, with what gain (R5).
struct SpiralCallFoldsVectorsTests {
    // MARK: - The roster

    @Test
    func rustSaysWhoIsEffectivelyInTheCall() throws {
        let vectors = try SpiralCallVectors("call-roster", sha256: "9eec1c625d8a10d5207fe94d7c99847ee8d565397fa443feadb1da1be2c54c90")
        let documents = vectors.json.object("documents")
        #expect(vectors.cases.count(where: { $0.text("area") == "roster" }) == 31)
        for vector in vectors.cases where vector.text("area") == "roster" {
            var live = SpiralCallVectorLive(documents: documents)
            var memory = SpiralCallRosterMemory.fresh
            for step in vector.objects("steps") {
                let fold = try spiralCallRoster(memory: memory, inputs: live.step(step), nowMs: step.time("now"))
                memory = fold.memory
                let problem = try spiralDiffers(Self.fields(fold, documents: documents), step["out"])
                #expect(problem == nil, "\(vector.text("name")), at \(step.time("now")): \(problem ?? "")")
            }
        }
    }

    /// REC through a call: whoever's recorder it is, by its document, through taps, refusals and drops of the link.
    @Test
    func rustSaysWhetherAnyoneRecords() throws {
        typealias Facts = SpiralTranslationVectorFacts
        let vectors = try SpiralCallVectors("call-roster", sha256: "9eec1c625d8a10d5207fe94d7c99847ee8d565397fa443feadb1da1be2c54c90")
        let cases = vectors.cases.filter { $0.text("area") == "recording" }
        #expect(cases.count == 25)
        #expect(vectors.cases.allSatisfy { ["roster", "reconnect", "recording"].contains($0.text("area")) }, "an area nobody runs")
        for vector in cases {
            var live = SpiralCallVectorLive(documents: vectors.json.object("documents"))
            var memory = SpiralCallRosterMemory.fresh
            var coverMemory = SpiralRecordingCoverMemory.fresh
            for step in vector.objects("steps") {
                let now = step.time("now")
                let fold = try spiralCallRoster(memory: memory, inputs: live.step(step), nowMs: now)
                memory = fold.memory
                let refused = step.items("refusal")
                let refusal = refused.isEmpty ? nil : SpiralRecordingRefusal(agent: refused[0] as? String, owner: refused[1] as? String,
                                                                             atMs: (refused[2] as? NSNumber)?.uint64Value ?? 0)
                let covered = spiralCallRecordingCover(memory: coverMemory,
                                                       roster: fold.roster,
                                                       inputs: .init(ownAgents: step.flag("own_unknown") ? nil : [Facts.mine], people: [], refusal: refusal),
                                                       nowMs: now)
                coverMemory = covered.memory
                let mine = spiralCallAgentLive(roster: fold.roster, agentMxid: Facts.mine, isSpeaking: false, ownUserId: Facts.me)
                let shown = spiralCallAgentShown(roster: fold.roster, live: mine,
                                                 overrides: .init(languages: nil, recording: step["tap"] as? Bool, summary: nil, conversation: nil, isLeaving: false),
                                                 isAnswered: true, isFaltered: false, hasDeliveryFailure: false)
                let got: [String: Any?] = ["recording": covered.isRecording, "mine_shown": shown.isRecording, "cover": covered.cover.map(\.agent)]
                let problem = spiralDiffers(got, step["out"])
                #expect(problem == nil, "\(vector.text("name")), at \(now): \(problem ?? "")")
            }
        }
    }

    private static func fields(_ fold: SpiralCallRosterFold, documents: SpiralVectorObject) throws -> [String: Any?] {
        let named = try documents.fields.mapValues { try spiralAgentStateParse(raw: SpiralCallVectorFacts.document($0) ?? "") }
        return ["link": "\(fold.roster.link)",
                "agents": fold.roster.agents,
                "documents": fold.roster.documents.map { document in [document.userId, named.first { $0.value == document.state }?.key] },
                "speakers": fold.roster.speakers,
                "languages": fold.roster.languages.sorted { $0.key < $1.key }.map { [$0.key, $0.value] },
                "next_look_at_ms": fold.nextLookAtMs,
                "keeps_missing": [fold.isKeepingTheMissing, fold.keepsTheMissingUntilMs] as [Any?]]
    }

    // MARK: - Listening

    @Test
    func rustSaysWhoIsHeardAndHowLoud() throws {
        try SpiralCallVectors("call-listening", sha256: "c428c62879e4ff8f94dc0ca421c6c1026630303828ad8344d0971ba87b5fb2e1").run([
            ("coverage", 12, runLook), ("laneMemory", 11, runLook), ("unaired", 17, runSteps), ("ducking", 6, runLook), ("gain", 19, runLook), ("memory", 5, runLook)
        ])
    }

    private func runLook(_ vector: SpiralVectorObject) throws -> String? {
        let inputs = try SpiralCallVectorFacts.listeningInputs(vector.object("call"))
        let now = vector.time("now")
        let answer = spiralCallListening(inputs: inputs, roster: roster(of: inputs), memory: memory(vector.object("memory")), nowMs: now)
        // Given back with the same inputs and time, its memory answers the same: the record survives the way through Swift.
        guard spiralCallListening(inputs: inputs, roster: roster(of: inputs), memory: answer.memory, nowMs: now) == answer else { return "given back" }
        return spiralDiffers(fields(answer), vector["out"])
    }

    private func runSteps(_ vector: SpiralVectorObject) throws -> String? {
        var memory = SpiralCallListeningMemory.fresh
        for step in vector.objects("steps") {
            let airs = step.flag("lane_airs")
            var inputs = try SpiralCallVectorFacts.listeningInputs(vector.object("call"))
            for index in inputs.participants.indices {
                inputs.participants[index].isSpeaking = inputs.participants[index].isLivekitAgent ? airs : step.flag("bob_speaks")
            }
            inputs.tracks[0].isMuted = !airs
            let answer = spiralCallListening(inputs: inputs, roster: roster(of: inputs), memory: memory, nowMs: step.time("now"))
            memory = answer.memory
            if step.has("out"), let problem = spiralDiffers(fields(answer), step["out"], at: "at \(step.time("now"))") { return problem }
        }
        return nil
    }

    /// The call's roster with the link up: its live facts.
    private func roster(of inputs: SpiralCallListeningInputs) -> SpiralCallRoster {
        spiralCallRoster(memory: .fresh,
                         inputs: .init(ownUserId: inputs.ownUserId, link: .up, memberships: inputs.memberships, participants: inputs.participants),
                         nowMs: 0).roster
    }

    private func memory(_ value: SpiralVectorObject) -> SpiralCallListeningMemory {
        SpiralCallListeningMemory(nowMs: value.time("now_ms"),
                                  lanesSeen: value.rows("lanes_seen").map { .init(agentIdentity: $0[0] ?? "", language: $0[1] ?? "", speaker: $0[2] ?? "") },
                                  coverage: value.objects("coverage").map {
                                      SpiralCallUnairedCoverage(speaker: $0.text("speaker"),
                                                                language: $0.text("language"),
                                                                spokenMs: $0.time("spoken_ms"),
                                                                speakingSinceMs: $0.timeOrNil("speaking_since_ms"),
                                                                lastSpokeAtMs: $0.timeOrNil("last_spoke_at_ms"),
                                                                airedMs: $0.time("aired_ms"),
                                                                airingSinceMs: $0.timeOrNil("airing_since_ms"),
                                                                isReleased: $0.flag("is_released"))
                                  })
    }

    private func fields(_ listening: SpiralCallListening) -> [String: Any?] {
        let memory: [String: Any?] = ["now_ms": listening.memory.nowMs,
                                      "lanes_seen": listening.memory.lanesSeen.map { [$0.agentIdentity, $0.language, $0.speaker] },
                                      "coverage": listening.memory.coverage.map { coverage in
                                          ["speaker": coverage.speaker,
                                           "language": coverage.language,
                                           "spoken_ms": coverage.spokenMs,
                                           "speaking_since_ms": coverage.speakingSinceMs,
                                           "last_spoke_at_ms": coverage.lastSpokeAtMs,
                                           "aired_ms": coverage.airedMs,
                                           "airing_since_ms": coverage.airingSinceMs,
                                           "is_released": coverage.isReleased] as [String: Any?]
                                      }]
        return ["channel": listening.channel,
                "produced": listening.producedLanguages,
                "covered": listening.covered,
                "faltered_speakers": listening.falteredSpeakers,
                "faltered_agents": listening.falteredAgents,
                "unaired": listening.unairedSpeakers,
                "unaired_speakers": listening.unairedSpeakers,
                "ducked_speakers": listening.duckedSpeakers,
                "ducked_identities": listening.duckedIdentities,
                "gains": SpiralCallVectorFacts.gains(listening),
                "next_look_at_ms": listening.nextLookAtMs,
                "remembers": listening.memory.lanesSeen.contains(.init(agentIdentity: "@assistant-b:h:A", language: "en", speaker: "@bob:h")),
                "memory": memory]
    }
}

/// A look's live facts through a case's steps: a step changes what it names and leaves the rest as it was.
struct SpiralCallVectorLive {
    let documents: SpiralVectorObject
    private var facts: [String: Any] = ["me": "@me:h", "link": "up"]

    init(documents: SpiralVectorObject) {
        self.documents = documents
    }

    mutating func step(_ step: SpiralVectorObject) throws -> SpiralCallRosterInputs {
        for key in ["choice", "link", "memberships", "participants", "tracks"] where step.has(key) {
            facts[key] = step.fields[key]
        }
        let live = try listening
        let link: SpiralCallLink = switch SpiralVectorObject(facts).text("link") {
        case "up": .up
        case "reconnecting": .reconnecting
        default: .connecting
        }
        return SpiralCallRosterInputs(ownUserId: live.ownUserId, link: link, memberships: live.memberships, participants: live.participants)
    }

    var listening: SpiralCallListeningInputs {
        get throws { try SpiralCallVectorFacts.listeningInputs(SpiralVectorObject(facts), documents: documents) }
    }
}
