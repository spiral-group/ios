//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// The call's translation (R6) through the Swift binding: what one hears and could add, the 文A menu, the stops, the
/// capsule's events, and the listening choice through a takeover and a lost link.
struct SpiralCallTranslationVectorsTests {
    private typealias Facts = SpiralTranslationVectorFacts

    @Test
    func rustGivesEveryCaseTheAgreedAnswer() throws {
        try SpiralCallVectors("call-translation", sha256: "8a37a3c196ea74896c0d9970438dd6d5e916909c7b3efa082c025ef243b19e8d").run([
            ("state", 28, { spiralDiffers(Facts.fields(Facts.state($0.object("inputs"))), $0["out"]) }),
            ("nothingToTranslate", 9, runNothingToTranslate),
            ("stops", 14, runStops),
            ("capsule", 7, runCapsule),
            ("spoken", 6, { vector in
                let event = spiralCallSpokenLanguageEvent(state: Facts.state(vector.object("inputs")), announced: vector.textOrNil("announced"),
                                                          isLanguageChosen: vector.flag("chosen"))
                return spiralDiffers(event.map(Facts.fields), vector["out"])
            }),
            ("stale", 4, { vector in
                try spiralDiffers(spiralCallCapsuleEventIsStale(event: Facts.event(vector.object("event")), state: Facts.state(vector.object("inputs"))), vector["out"])
            }),
            ("follow", 23, runFollow)
        ])
    }

    /// The folds in the order the call asks for them, through drops of the link (`call-roster-vectors.json`).
    @Test
    func nothingShownMovesThroughALostLink() throws {
        let vectors = try SpiralCallVectors("call-roster", sha256: "9eec1c625d8a10d5207fe94d7c99847ee8d565397fa443feadb1da1be2c54c90")
        let cases = vectors.cases.filter { $0.text("area") == "reconnect" }
        #expect(cases.count == 42)
        for vector in cases {
            var live = SpiralCallVectorLive(documents: vectors.json.object("documents"))
            var folds = ReconnectFolds()
            for step in vector.objects("steps") {
                let roster = try live.step(step)
                guard let got = try folds.look(step, roster: roster, listening: live.listening) else { continue }
                let problem = spiralDiffers(got, step["out"])
                #expect(problem == nil, "\(vector.text("name")), at \(step.time("now")): \(problem ?? "")")
            }
        }
    }

    // MARK: - Areas

    private func runNothingToTranslate(_ vector: SpiralVectorObject) -> String? {
        let roster = Facts.roster(agents: vector.texts("agents"), speakers: vector.texts("speakers"), languages: vector["languages"] as? [String: String] ?? [:])
        let isNothing = spiralCallNothingToTranslate(language: vector.text("language"), roster: roster, ownUserId: vector.textOrNil("me") ?? Facts.me)
        return spiralDiffers(isNothing, vector["out"])
    }

    private func runCapsule(_ vector: SpiralVectorObject) -> String? {
        let stops = vector.objects("stops").map {
            SpiralTranslationStop(id: $0.time("id"), language: $0.text("language"), producer: $0.text("producer"), owner: $0.textOrNil("owner"),
                                  speakers: $0.texts("speakers"), reason: Facts.stopKind($0.text("reason")))
        }
        let events = spiralCallCapsuleEvents(previous: Facts.state(vector.object("previous")), next: Facts.state(vector.object("next")), newStops: stops,
                                             heardLanguage: vector.textOrNil("heard"), ownAgents: [Facts.mine])
        return spiralDiffers(events.map(Facts.fields), vector["out"])
    }

    private func runStops(_ vector: SpiralVectorObject) throws -> String? {
        let given = vector.object("memory")
        let producing = given.items("producing").compactMap { $0 as? [Any] }.map { producing in
            SpiralProducingAgent(agent: producing[0] as? String ?? "",
                                 owner: producing[1] as? String,
                                 lanes: (producing[2] as? [[String]] ?? []).map { SpiralTranslationLane(speaker: $0[0], language: $0[1]) })
        }
        var memory = SpiralTranslationStopMemory(serial: given.time("serial"), producing: producing)
        var stops: [SpiralTranslationStop] = []
        for step in vector.texts("steps") {
            let documents = try Self.document(step).map { [Self.producer: $0] } ?? [:]
            let answer = spiralCallTranslationStops(memory: memory, roster: Facts.roster(documents: documents))
            memory = answer.memory
            stops += answer.newStops
        }
        if vector["full"] != nil {
            return spiralDiffers(stops.map(Facts.fields), vector["full"])
        }
        return spiralDiffers(stops.map { [$0.language, "\($0.reason)"] }, vector["stops"])
    }

    private static let producer = "@assistant-b:h"

    /// The producer's document at a step of `stops`.
    private static func document(_ step: String) throws -> SpiralAgentState? {
        func producing(_ lanes: [(String, String)], style: SpiralTranslationStyle = .simultaneous) -> SpiralAgentState {
            .make(translation: .make(isActive: true, style: style, owner: "@b:h", lanes: lanes.map { SpiralTranslationLane(speaker: $0.0, language: $0.1) }))
        }
        let quiet = SpiralAgentTranslation.make(isActive: false, style: .simultaneous, forLanguage: "uk", owner: "@b:h")
        switch step {
        case "producing": return producing([("@m:h", "uk")])
        case "producing two": return producing([("@m:h", "uk"), ("@j:h", "uk")])
        case "producing uk en": return producing([("@m:h", "uk"), ("@m:h", "en")])
        case "pocket": return producing([("@m:h", "uk")], style: .consecutive)
        case "standby": return .make(translation: quiet)
        case "gone": return nil
        default:
            let parts = step.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let reason: SpiralAgentStopReason? = parts[1].isEmpty ? nil : SpiralAgentStopReason.byWire[parts[1]] ?? .ended // A newer reason reads as an end.
            if parts[0] == "stopped" {
                var stopped = quiet
                stopped.stoppedReason = reason
                return .make(translation: stopped)
            }
            return .make(translation: quiet, lifecycle: .leaving, leavingReason: reason)
        }
    }

    private func runFollow(_ vector: SpiralVectorObject) -> String? {
        let given = vector.object("memory")
        var memory = SpiralListeningFollowMemory(nowMs: given.time("now_ms"),
                                                 choice: given.textOrNil("choice"),
                                                 takeoverLanguage: given.textOrNil("takeover_language"),
                                                 takeoverUntilMs: given.timeOrNil("takeover_until_ms"),
                                                 pendingListen: given.textOrNil("pending_listen"),
                                                 droppedLanguage: given.textOrNil("dropped_language"))
        var previous: SpiralTranslationState?
        for step in vector.objects("steps") {
            if step.has("pick") {
                // The options the person picked from are the last look's.
                let pick = spiralCallListeningPick(memory: memory, choice: step.textOrNil("pick"), options: previous?.options ?? [], nowMs: step.time("now"))
                memory = pick.memory
                guard pick.nextLookAtMs == memory.takeoverUntilMs else { return "at \(step.time("now")): the pick's next look" }
            }
            if let pending = step.textOrNil("pending") { memory.pendingListen = pending }
            let answer = spiralCallListeningFollow(memory: memory, previous: previous, next: Self.state(step, following: memory),
                                                   ownIntendedLanguages: step.texts("own_intended"), nowMs: step.time("now"))
            memory = answer.memory
            let got: [String: Any?] = ["choice": memory.choice,
                                       "takeover_language": memory.takeoverLanguage,
                                       "takeover_until_ms": memory.takeoverUntilMs,
                                       "pending_listen": memory.pendingListen,
                                       "dropped_language": memory.droppedLanguage,
                                       "next_look_at_ms": answer.nextLookAtMs]
            if let problem = spiralDiffers(got, step["out"], at: "at \(step.time("now"))") { return problem }
            previous = Self.state(step, following: memory)
        }
        return nil
    }

    private static func state(_ step: SpiralVectorObject, following memory: SpiralListeningFollowMemory) -> SpiralTranslationState {
        var inputs = Facts.inputs(step)
        inputs.choice = memory.choice
        inputs.heldLanguage = memory.takeoverLanguage
        return spiralCallTranslationState(roster: Facts.roster(step), inputs: inputs)
    }
}

/// One memory of every fold through a case's steps.
private struct ReconnectFolds {
    private typealias Facts = SpiralTranslationVectorFacts

    private var rosterMemory = SpiralCallRosterMemory.fresh
    private var stopMemory = SpiralTranslationStopMemory.fresh
    private var follow = SpiralListeningFollowMemory.fresh
    private var listeningMemory = SpiralCallListeningMemory.fresh
    private var coverMemory = SpiralRecordingCoverMemory.fresh
    private var previous: SpiralTranslationState?

    /// Nil at a step that looks at the roster alone.
    mutating func look(_ step: SpiralVectorObject, roster inputs: SpiralCallRosterInputs, listening live: SpiralCallListeningInputs) throws -> [String: Any?]? {
        let now = step.time("now")
        let fold = spiralCallRoster(memory: rosterMemory, inputs: inputs, nowMs: now)
        rosterMemory = fold.memory
        let roster = fold.roster
        guard !step.flag("roster_only") else { return nil }

        let stops = spiralCallTranslationStops(memory: stopMemory, roster: roster)
        stopMemory = stops.memory
        if step.has("pick") {
            follow = spiralCallListeningPick(memory: follow, choice: step.textOrNil("pick"), options: previous?.options ?? [], nowMs: now).memory
        }
        let next = state(step, roster)
        let followed = spiralCallListeningFollow(memory: follow, previous: previous, next: next,
                                                 ownIntendedLanguages: roster.document(of: Facts.mine)?.translation.languages ?? [], nowMs: now)
        follow = followed.memory
        var events: [SpiralCapsuleEvent] = []
        if let previous {
            events = spiralCallCapsuleEvents(previous: previous, next: next, newStops: stops.newStops,
                                             heardLanguage: previous.listeningLanguage ?? follow.droppedLanguage, ownAgents: [Facts.mine])
            if !stops.newStops.isEmpty { follow.droppedLanguage = nil }
        }
        let shown = state(step, roster)
        previous = shown

        var live = live
        live.choice = follow.choice
        let heard = spiralCallListening(inputs: live, roster: roster, memory: listeningMemory, nowMs: now)
        listeningMemory = heard.memory
        let covered = spiralCallRecordingCover(memory: coverMemory, roster: roster, inputs: .init(ownAgents: [Facts.mine], people: [], refusal: nil), nowMs: now)
        coverMemory = covered.memory

        let cover: [Any?]? = covered.cover.map { [$0.agent, "\($0.phase)"] }
        return ["cover": cover,
                "next_look_at_ms": [fold.nextLookAtMs, followed.nextLookAtMs, heard.nextLookAtMs, covered.nextLookAtMs].compactMap(\.self).min(),
                "choice": follow.choice,
                "held": follow.takeoverLanguage,
                "events": events.map(Facts.fields),
                "state": Facts.fields(shown),
                "nothing_to_translate": spiralCallNothingToTranslate(language: "en", roster: roster, ownUserId: Facts.me),
                "pill": pill(roster, shown),
                "ducked": heard.duckedSpeakers,
                "unaired": heard.unairedSpeakers,
                "faltered": heard.falteredSpeakers,
                "gains": SpiralCallVectorFacts.gains(heard)]
    }

    private func pill(_ roster: SpiralCallRoster, _ state: SpiralTranslationState) -> [Any?]? {
        guard let agent = spiralCallPillAgent(roster: roster, ownAgents: [Facts.mine], state: state) else { return nil }
        let live = spiralCallAgentLive(roster: roster, agentMxid: agent, isSpeaking: false, ownUserId: Facts.me)
        let shown = spiralCallAgentShown(roster: roster, live: live,
                                         overrides: .init(languages: nil, recording: nil, summary: nil, conversation: nil, isLeaving: false),
                                         isAnswered: true, isFaltered: false, hasDeliveryFailure: false)
        return [agent, shown.event.vector]
    }

    private func state(_ step: SpiralVectorObject, _ roster: SpiralCallRoster) -> SpiralTranslationState {
        spiralCallTranslationState(roster: roster,
                                   inputs: .init(ownUserId: Facts.me, myLanguage: step.textOrNil("my_language") ?? "uk", ownAgents: [Facts.mine],
                                                 choice: follow.choice, heldLanguage: follow.takeoverLanguage, stoppedLanguages: step.texts("stopped"),
                                                 seenLanguages: [], block: nil, isPrivateCall: false, canProduceMyLanguage: true, isLanguageChosen: false,
                                                 isOwnTranslating: false, isAssistantsListRead: false))
    }
}

// MARK: - The facts and answers as the vectors write them

enum SpiralTranslationVectorFacts {
    static let me = "@me:h"
    static let mine = "@assistant-me:h"

    static func roster(link: SpiralCallLink = .up,
                       agents: [String] = [],
                       documents: [String: SpiralAgentState] = [:],
                       speakers: [String] = [],
                       languages: [String: String] = [:]) -> SpiralCallRoster {
        SpiralCallRoster(link: link, agents: agents,
                         documents: documents.sorted { $0.key < $1.key }.map { SpiralCallAgentDocument(userId: $0.key, state: $0.value) },
                         speakers: speakers, languages: languages)
    }

    /// The roster a state's inputs name: people, one live document per producer of lanes, and documents without any.
    static func roster(_ inputs: SpiralVectorObject) -> SpiralCallRoster {
        let people = inputs.rows("people")
        var documents: [SpiralCallAgentDocument] = []
        for lane in inputs.rows("lanes") {
            let row = SpiralTranslationLane(speaker: lane[0] ?? "", language: lane[1] ?? "")
            if let index = documents.firstIndex(where: { $0.userId == lane[2] }) {
                documents[index].state.translation.lanes.append(row)
            } else {
                documents.append(.init(userId: lane[2] ?? "", state: producing([row], owner: lane[3])))
            }
        }
        documents += inputs.rows("documents").map { SpiralCallAgentDocument(userId: $0[0] ?? "", state: producing([], owner: $0[1])) }
        var languages: [String: String] = [:]
        for person in people {
            languages[person[0] ?? ""] = person[1]
        }
        return SpiralCallRoster(link: .up, agents: inputs.texts("agents"), documents: documents, speakers: people.map { $0[0] ?? "" }, languages: languages)
    }

    private static func producing(_ lanes: [SpiralTranslationLane], owner: String?) -> SpiralAgentState {
        SpiralAgentState(lifecycle: .live, leavingReason: nil, modeEpoch: nil, callGate: nil, isRecording: false, holdsRecording: false,
                         isSummaryArmed: false, isConversationActive: false,
                         translation: .make(isActive: true, style: .simultaneous, owner: owner, lanes: lanes))
    }

    static func inputs(_ inputs: SpiralVectorObject) -> SpiralTranslationInputs {
        SpiralTranslationInputs(ownUserId: me, myLanguage: "uk", ownAgents: [mine], choice: inputs.textOrNil("choice"), heldLanguage: inputs.textOrNil("held"),
                                stoppedLanguages: inputs.texts("stopped"), seenLanguages: inputs.texts("seen"), block: nil,
                                isPrivateCall: inputs.flag("private"), canProduceMyLanguage: !inputs.flag("no_code"), isLanguageChosen: true,
                                isOwnTranslating: inputs.flag("own_translating"), isAssistantsListRead: inputs.flag("read", default: true))
    }

    static func state(_ value: SpiralVectorObject) -> SpiralTranslationState {
        spiralCallTranslationState(roster: roster(value), inputs: inputs(value))
    }

    static func stopKind(_ name: String) -> SpiralTranslationStopKind {
        switch name {
        case "owner": .owner
        case "ownerLeft": .ownerLeft
        case "limit": .limit
        default: .ended
        }
    }

    static func fields(_ stop: SpiralTranslationStop) -> [String: Any?] {
        ["id": stop.id, "language": stop.language, "producer": stop.producer, "owner": stop.owner, "speakers": stop.speakers, "reason": "\(stop.reason)"]
    }

    static func fields(_ event: SpiralCapsuleEvent) -> [String: Any?] {
        switch event {
        case .available(let language, let producer, let owner):
            ["kind": "available", "language": language, "producer": producer, "owner": owner]
        case .stopped(let language, let producer, let owner, let reason):
            ["kind": "stopped", "language": language, "producer": producer, "owner": owner, "reason": "\(reason)"]
        case .toolSwitchedOn(let language):
            ["kind": "tool_switched_on", "language": language]
        case .ownTranslating(let language, let speakers):
            ["kind": "own_translating", "language": language, "speakers": speakers]
        case .translatingYou(let language, let producer, let owner, let isConfirmation):
            ["kind": "translating_you", "language": language, "producer": producer, "owner": owner, "is_confirmation": isConfirmation]
        }
    }

    static func event(_ value: SpiralVectorObject) throws -> SpiralCapsuleEvent {
        let language = value.text("language")
        let producer = value.text("producer")
        let owner = value.textOrNil("owner")
        let event: SpiralCapsuleEvent? = switch value.text("kind") {
        case "available": .available(language: language, producer: producer, owner: owner)
        case "stopped": .stopped(language: language, producer: producer, owner: owner, reason: stopKind(value.text("reason")))
        case "tool_switched_on": .toolSwitchedOn(language: language)
        case "own_translating": .ownTranslating(language: language, speakers: value.texts("speakers"))
        case "translating_you": .translatingYou(language: language, producer: producer, owner: owner, isConfirmation: value.flag("is_confirmation"))
        default: nil
        }
        return try #require(event)
    }

    static func fields(_ state: SpiralTranslationState) -> [String: Any?] {
        let options: [[String: Any?]] = state.options.map { option in
            ["language": option.language, "covered": option.covered, "needed": option.needed, "partial": option.isPartial, "yours": option.isYours,
             "new": option.isNew, "producers": option.producers, "owners": option.producerOwners]
        }
        let translator: [Any?]? = state.yourTranslator.map { [$0.agent, $0.owner] }
        let lanes: [[Any?]] = state.lanes.map { [$0.speaker, $0.language, $0.producer, $0.owner] }
        let production: [String]? = state.production.map { production in production.speakers.map { ["others"] + $0 } ?? ["mine"] }
        return ["visible": state.isButtonVisible,
                "production": production,
                "nothing": state.isNothingToTranslate,
                "alone": state.isAlone,
                "own": state.ownLanguage,
                "own_speakers": state.ownSpeakers,
                "translator": translator,
                "listening": state.listeningLanguage,
                "badges": state.badges,
                "new_language": state.hasNewLanguage,
                "option_languages": state.options.map(\.language),
                "options": options,
                "lanes": lanes,
                "stopped_tracks": state.stoppedTracks,
                "menu": state.menu.map(menuItem)]
    }

    private static func menuItem(_ item: SpiralTranslateMenuItem) -> String {
        switch item {
        case .original(let isSelected): "original" + (isSelected ? "*" : "")
        case .track(let language, let isSelected): "track:\(language)" + (isSelected ? "*" : "")
        case .stopped(let language, let canContinue): "stopped:\(language)" + (canContinue ? ":continue" : "")
        case .own(let isRunning): "own" + (isRunning ? ":running" : "")
        case .spokenLanguage(let language): "spoken:\(language)"
        }
    }
}

private extension SpiralAgentStopReason {
    static let byWire: [String: SpiralAgentStopReason] = {
        let reasons: [SpiralAgentStopReason] = [.ownerStopped, .ownerLeft, .aiLimit, .translationPaused, .callCap, .ended]
        return Dictionary(uniqueKeysWithValues: reasons.map { ($0.wire, $0) })
    }()
}
