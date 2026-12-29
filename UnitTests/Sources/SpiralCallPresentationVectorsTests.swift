//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// How a call shows its agents (R7) through the Swift binding: the ladder, the pill, the sheet's line and action, the
/// four buttons, the recording cover, and whom the call is with.
struct SpiralCallPresentationVectorsTests {
    private typealias Facts = SpiralTranslationVectorFacts

    @Test
    func rustGivesEveryCaseTheAgreedAnswer() throws {
        try SpiralCallVectors("call-presentation", sha256: "56b1a06a6706a9a49f596392db29079944db11c47cca584dfed067397c5c2f4e").run([
            ("ladder", 23, runLadder),
            ("live", 8, runLive),
            ("shown", 15, runShown),
            ("pill", 13, runPill),
            ("pillAgent", 6, runPillAgent),
            ("head", 8, runHead),
            ("center", 24, runCenter),
            ("action", 15, runAction),
            ("dock", 18, runDock),
            ("cover", 13, runCover),
            ("ownerOf", 8, { spiralDiffers(spiralCallAssistantOwner(agent: $0.text("agent"), people: $0.texts("people")), $0["out"]) }),
            ("party", 83, runParty),
            ("code", 7, { spiralDiffers(spiralLanguageChipCode(language: $0.text("language")), $0["out"]) }),
            ("assistantsRead", 4, { vector in
                let isRead = spiralAgentCenterAssistantsRead(isAvailable: vector.flag("available"), isConfigured: vector.flag("configured"),
                                                             hasFinishedRead: vector.flag("finished"))
                return spiralDiffers(isRead, vector["out"])
            })
        ])
    }

    // MARK: - Areas

    private func runLadder(_ vector: SpiralVectorObject) throws -> String? {
        let facts = vector.object("facts")
        let shown = try spiralCallAgentShown(roster: Self.linked(facts),
                                             live: vector["document"] == nil ? Self.live(facts) : Self.liveOfDocument(vector, me: nil),
                                             overrides: Self.noOverrides,
                                             isAnswered: facts.flag("answered", default: true),
                                             isFaltered: facts.flag("faltered"),
                                             hasDeliveryFailure: facts.flag("deliveryFailed"))
        return spiralDiffers(shown.event.vector, vector["out"])
    }

    private func runLive(_ vector: SpiralVectorObject) throws -> String? {
        let live = try Self.liveOfDocument(vector, me: vector.textOrNil("me"))
        let coversMe: [String: Any?]? = switch live.coversMe {
        case .live(let languages): ["live": languages]
        case .interpreter(let languages): ["interpreter": languages]
        case nil: nil
        }
        let got: [String: Any?] = ["speaking": live.isSpeaking, "languages": live.languages, "lanes": live.lanes.map { [$0.speaker, $0.language] },
                                   "standby": live.isStandby, "stopped": live.stoppedReason?.wire, "owner": live.owner, "from_tool": live.isFromTool,
                                   "style": live.style.map { "\($0)" }, "covers_me": coversMe, "paused": live.isPaused, "recording": live.isRecording,
                                   "summary": live.isSummaryArmed, "conversation": live.isConversationActive, "leaving": live.isLeaving,
                                   "waiting_for_people": live.isWaitingForPeople]
        return spiralDiffers(got, vector["out"])
    }

    private func runShown(_ vector: SpiralVectorObject) -> String? {
        let given = vector.object("overrides")
        let shown = spiralCallAgentShown(roster: Self.linked(vector),
                                         live: Self.live(vector.object("live")),
                                         overrides: .init(languages: given["languages"] as? [String],
                                                          recording: given["recording"] as? Bool,
                                                          summary: given["summary"] as? Bool,
                                                          conversation: given["conversation"] as? Bool,
                                                          isLeaving: given.flag("leaving")),
                                         isAnswered: vector.flag("answered", default: true),
                                         isFaltered: false,
                                         hasDeliveryFailure: false)
        // The sheet's line under it, with nothing else to say.
        let status = spiralAgentCenterStatus(facts: .init(stage: .inCall(shown: shown, hasLimitPause: false, isSyncing: false, isNothingToTranslate: false,
                                                                         isOwnerLeft: false),
                                                          isRinging: true, isAssistantPage: false, nowMs: 0))
        let got: [String: Any?] = ["line": Self.line(status), "presence": "\(shown.presence)", "event": shown.event.vector, "languages": shown.languages, "standby": shown.isStandby,
                                   "airing": shown.isAiring, "translating": shown.isTranslating, "recording": shown.isRecording,
                                   "summary": shown.isSummaryArmed, "conversation": shown.isConversationActive]
        return spiralDiffers(got, vector["out"])
    }

    private func runPill(_ vector: SpiralVectorObject) throws -> String? {
        let facts = vector.object("facts")
        let failed: SpiralFailedDelivery? = switch facts.textOrNil("failed_delivery") {
        case "summary": .summary
        case "recording": .recording
        default: nil
        }
        let event = try #require(SpiralAgentEvent(vector: facts.text("event")))
        let pill = spiralCallAgentPill(facts: .init(event: event, isLeaving: facts.flag("leaving"), isTakingNotes: facts.flag("taking_notes"),
                                                    failedDelivery: failed, joinsWhenAnswered: facts.flag("joins_when_answered")))
        let slot = switch pill.slot {
        case .avatar(let isDimmed): isDimmed ? "avatar_dimmed" : "avatar"
        case .failure: "failure"
        case .paused: "paused"
        }
        var chip: Any?
        switch pill.chip {
        case .listening: chip = "listening"
        case .originalVoice: chip = "original_voice"
        case .notes: chip = "notes"
        case .translation(let codes, let more): chip = ["codes": codes, "more": more] as [String: Any?]
        case nil: break
        }
        let got: [String: Any?] = ["slot": slot, "line": Self.snakeCase("\(pill.line)"), "critical": pill.isCritical, "chip": chip, "spoken": pill.spokenLanguages]
        return spiralDiffers(got, vector["out"])
    }

    private func runPillAgent(_ vector: SpiralVectorObject) -> String? {
        let agents = vector.items("agents").compactMap { $0 as? [Any] }
        let own = agents.filter { $0[1] as? Bool == true }.compactMap { $0[0] as? String }
        let agent = spiralCallPillAgent(roster: Facts.roster(agents: agents.compactMap { $0[0] as? String }), ownAgents: own, state: Facts.state(vector.object("inputs")))
        return spiralDiffers(agent, vector["out"])
    }

    private func runHead(_ vector: SpiralVectorObject) throws -> String? {
        let shown = vector["document"] == nil && vector["shown"] != nil
            ? Self.shown(vector.object("shown"))
            : try spiralCallAgentShown(roster: Facts.roster(), live: Self.liveOfDocument(vector, me: nil), overrides: Self.noOverrides,
                                       isAnswered: true, isFaltered: false, hasDeliveryFailure: false)
        return spiralDiffers("\(spiralCallAgentHeadStatus(shown: shown))", vector["out"])
    }

    private func runCenter(_ vector: SpiralVectorObject) -> String? {
        let facts = vector.object("facts")
        let stage: SpiralAgentCenterStage = switch facts.text("stage") {
        case "loading": .loading
        case "unavailable": .unavailable
        case "none": .noAssistant
        case "not_in_call": .notInCall(isPaused: facts.flag("paused"))
        case "joining": .joining(isEndRequested: facts.flag("end_requested"), joinStartedAtMs: facts.timeOrNil("started"))
        default: .inCall(shown: Self.shown(facts.object("shown")), hasLimitPause: facts.flag("limit"), isSyncing: facts.flag("syncing"),
                         isNothingToTranslate: facts.flag("nothing"), isOwnerLeft: facts.flag("owner_left"))
        }
        let status = spiralAgentCenterStatus(facts: .init(stage: stage, isRinging: facts.flag("ringing"), isAssistantPage: facts.flag("page"), nowMs: facts.time("now")))
        let got: [String: Any?] = ["line": Self.line(status), "critical": status.isCritical, "next_look_at_ms": status.nextLookAtMs]
        return spiralDiffers(got, vector["out"])
    }

    private static func line(_ status: SpiralAgentCenterStatus) -> String? {
        switch status.line {
        case nil: nil
        case .translating(let languages): "translating(\(languages.joined(separator: " ")))"
        case .some(let line): snakeCase("\(line)")
        }
    }

    private func runAction(_ vector: SpiralVectorObject) -> String? {
        let facts = vector.object("facts")
        let stage: SpiralTranslationActionStage = switch facts.text("stage") {
        case "in_call": .inCall
        case "not_in_call": .notInCall
        default: .other
        }
        let answer = spiralAgentCenterTranslationAction(facts: .init(stage: stage, isAssistantPage: facts.flag("page"), isTranslationOn: facts.flag("on"),
                                                                     hasControl: facts.flag("control"), isPresent: facts.flag("present"),
                                                                     pickedLanguage: facts.textOrNil("picked"), translationLanguage: facts.textOrNil("translation_language"),
                                                                     isAlone: facts.flag("alone"), isStarting: facts.flag("starting"),
                                                                     questionJob: Self.job(facts.textOrNil("question")), isStartOffered: facts.flag("start_offered")))
        let action: String? = switch answer.action {
        case .start(nil): "start"
        case .start: "start(alone)"
        case .stop: "stop"
        case .translateInto(let language): "translate_into(\(language))"
        case nil: nil
        }
        let got: [String: Any?] = ["action": action, "pending": answer.pendingJob.map { "\($0)" }]
        return spiralDiffers(got, vector["out"])
    }

    private func runDock(_ vector: SpiralVectorObject) -> String? {
        let given = vector.object("facts")
        var facts = SpiralDockFacts.idle
        facts.isTranslating = given.flag("translating")
        facts.isTakingNotes = given.flag("summary")
        facts.isRecording = given.flag("recording")
        facts.isTalking = given.flag("talking")
        facts.isRecordingStopped = given.flag("recordingStopped")
        facts.busy = given.texts("busy").compactMap(Self.job)
        facts.busyTakesTaps = given.flag("busyTakesTaps")
        facts.refused = Self.job(given.textOrNil("refused"))
        facts.pending = Self.job(given.textOrNil("pending"))
        facts.block = given.textOrNil("block").map { $0 == "talking" ? .talking : .paused }
        facts.isTranslationSyncing = given.flag("syncing")
        facts.isTalkUnavailable = given.flag("talkUnavailable")
        facts.isReadOnly = given.flag("readOnly")
        facts.switchesTalkAndTranslation = given.flag("private")
        facts.recordingCover = given.textOrNil("cover").map { $0 == "recording" ? .recording : .stopped }

        let letters = facts.buttons.map { button in
            var letters = Set<Character>()
            if button.isOn { letters.insert("o") }
            if button.isEnabled { letters.insert("e") }
            if button.isPending { letters.insert("p") }
            if button.isRefused { letters.insert("r") }
            if button.cover != nil { letters.insert("c") }
            return letters
        }
        guard letters == vector.texts("out").map({ Set($0) }) else { return "buttons: \(letters)" }
        return vector.has("busy") ? spiralDiffers(facts.buttons.map { [$0.isBusy, $0.takesTapsWhileBusy] }, vector["busy"]) : nil
    }

    private func runCover(_ vector: SpiralVectorObject) -> String? {
        func recording(owner: String?, isLeaving: Bool) -> SpiralAgentState {
            .make(translation: .make(isActive: false, owner: owner), lifecycle: isLeaving ? .leaving : .live, holdsRecording: true)
        }
        var memory = SpiralRecordingCoverMemory.fresh
        for step in vector.objects("steps") {
            var documents = step.rows("recorders").map { recorder in
                SpiralCallAgentDocument(userId: recorder[0] ?? "", state: recording(owner: recorder[1], isLeaving: recorder.count > 2 && recorder[2] == "leaving"))
            }
            // Mine records: true, or that it is leaving.
            let isOwnLeaving = step.textOrNil("own") == "leaving"
            if step.flag("own") || isOwnLeaving {
                documents.append(.init(userId: Facts.mine, state: recording(owner: nil, isLeaving: isOwnLeaving)))
            }
            let roster = SpiralCallRoster(link: .up, agents: documents.map(\.userId) + step.texts("undetermined"), documents: documents, speakers: [], languages: [:])
            var refusal: SpiralRecordingRefusal?
            if step["refusal"] != nil {
                let row = step.items("refusal")
                refusal = SpiralRecordingRefusal(agent: row[0] as? String, owner: row[1] as? String, atMs: (row[2] as? NSNumber)?.uint64Value ?? 0)
            }
            let fold = spiralCallRecordingCover(memory: memory, roster: roster, inputs: .init(ownAgents: [Facts.mine], people: step.texts("people"), refusal: refusal),
                                                nowMs: step.time("now"))
            memory = fold.memory
            let cover: [Any?]? = fold.cover.map { [$0.agent, $0.owner, "\($0.phase)"] }
            if let problem = spiralDiffers(cover, step["out"], at: "at \(step.time("now"))") { return problem }
            if step.has("next_look_at_ms"), let problem = spiralDiffers(fold.nextLookAtMs, step["next_look_at_ms"], at: "look at \(step.time("now"))") { return problem }
        }
        return nil
    }

    /// A call from look to look: a look has what changed since the last. The roster is the roster's own, so what a lost link
    /// keeps is what it keeps.
    private func runParty(_ vector: SpiralVectorObject) -> String? {
        var fields: [String: Any] = [:]
        var rosterMemory = SpiralCallRosterMemory.fresh
        var memory = SpiralCallPartyMemory.fresh
        for (index, look) in vector.objects("looks").enumerated() {
            fields.merge(look.fields) { $1 }
            let now = SpiralVectorObject(fields)
            let link: SpiralCallLink = switch now.textOrNil("link") {
            case "reconnecting": .reconnecting
            case "connecting": .connecting
            default: .up
            }
            let present = spiralCallRoster(memory: rosterMemory,
                                           inputs: .init(ownUserId: vector.text("me"),
                                                         link: link,
                                                         memberships: now.texts("members").map { .init(userId: $0, deviceId: "", identity: "\($0):D", language: nil) },
                                                         participants: now.texts("sfu").filter { !now.texts("departed").contains($0) }.map {
                                                             .init(identity: "\($0):D", isLivekitAgent: now.texts("bots").contains($0),
                                                                   agentState: now.object("documents").textOrNil($0), isSpeaking: false)
                                                         }),
                                           nowMs: now.time("at"))
            rosterMemory = present.memory
            let chat = now["chat"].map { _ in now.object("chat") }
            // The list read, or the one kept from another run.
            let ownAgents: SpiralOwnAgents = if let read = now["own"] as? [String] {
                .read(agents: read)
            } else if let kept = now["kept"] as? [String] {
                .kept(agents: kept)
            } else {
                .notRead
            }
            let party = spiralCallParty(memory: memory,
                                        inputs: .init(ownUserId: vector.text("me"),
                                                      isJoined: now.flag("joined"),
                                                      chat: chat.map { .init(joined: $0["joined"] as? [String], hinted: $0.texts("hinted")) },
                                                      ownAgents: ownAgents,
                                                      connections: now.texts("sfu").map {
                                                          .init(userId: $0, isLivekitAgent: now.texts("bots").contains($0),
                                                                hasLiveMedia: !now.texts("silent").contains($0), isAuthorized: !now.texts("unknown").contains($0))
                                                      },
                                                      isKeepingTheMissing: present.isKeepingTheMissing),
                                        roster: present.roster,
                                        nowMs: now.time("at"))
            memory = party.memory
            let got: [String: Any?] = ["agents": party.agents, "own": party.areOwn, "here": party.isHere, "maybe": party.mayBeHere,
                                       "answered": party.isAnswered, "over": party.isOver, "over_at": party.overAtMs]
            if let problem = spiralDiffers(got, look["out"], at: "look \(index)") { return problem }
        }
        return nil
    }

    // MARK: - Helpers

    private static let noOverrides = SpiralAgentOverrides(languages: nil, recording: nil, summary: nil, conversation: nil, isLeaving: false)

    /// A roster whose link was up, unless the call is still being placed.
    private static func linked(_ facts: SpiralVectorObject) -> SpiralCallRoster {
        Facts.roster(link: facts.flag("connected", default: true) ? .up : .connecting)
    }

    private static func job(_ name: String?) -> SpiralAssistantJob? {
        SpiralAssistantJob.allCases.first { "\($0)" == name }
    }

    /// `joinsWhenAnswered` → `joins_when_answered`.
    private static func snakeCase(_ name: String) -> String {
        name.map { $0.isUppercase ? "_\($0.lowercased())" : String($0) }.joined()
    }

    private static func live(_ facts: SpiralVectorObject) -> SpiralAgentLive {
        SpiralAgentLive(isSpeaking: facts.flag("speaking"), languages: facts.texts("languages"), lanes: [], isStandby: facts.flag("standby"), stoppedReason: nil,
                        owner: nil, isFromTool: false, style: nil, coversMe: nil, isPaused: facts.flag("paused"), isRecording: facts.flag("recording"),
                        isSummaryArmed: facts.flag("summary"), isConversationActive: facts.flag("conversation"), isLeaving: facts.flag("leaving"),
                        isWaitingForPeople: facts.flag("waitingForPeople"))
    }

    private static func liveOfDocument(_ vector: SpiralVectorObject, me: String?) throws -> SpiralAgentLive {
        let state = try SpiralCallVectorFacts.document(vector["document"]).flatMap { spiralAgentStateParse(raw: $0) }
        return spiralCallAgentLive(roster: Facts.roster(documents: state.map { ["@a:h": $0] } ?? [:]), agentMxid: "@a:h", isSpeaking: vector.flag("speaking"), ownUserId: me)
    }

    private static func shown(_ facts: SpiralVectorObject) -> SpiralAgentShown {
        let languages = facts.texts("languages")
        let presence: SpiralAgentPresence = switch facts.textOrNil("presence") {
        case "leaving": .leaving
        case "waiting": .waiting
        default: .present
        }
        return SpiralAgentShown(presence: presence, event: .idle(role: nil, languages: []), languages: languages,
                                style: nil, isRecording: facts.flag("recording"), isSummaryArmed: facts.flag("summary"), isConversationActive: facts.flag("conversation"),
                                isPaused: false, isStandby: facts.flag("standby"), isAiring: false, isTranslating: !languages.isEmpty)
    }
}

extension SpiralAgentEvent {
    /// An event as the vectors write it: `idle(recording)`, `airing(translation en de)`.
    var vector: String {
        switch self {
        case .failure: "failure"
        case .paused: "paused"
        case .original: "original"
        case .airing(.conversation): "airing(conversation)"
        case .airing(.translation(let languages)): "airing(translation \(languages.joined(separator: " ")))"
        case .idle(let role, let languages): "idle(\(role.map { "\($0)" } ?? languages.joined(separator: " ")))"
        }
    }

    init?(vector: String) {
        let words = vector.split(separator: "(").dropFirst().first.map { String($0.dropLast()) } ?? ""
        switch vector.prefix(while: { $0 != "(" }) {
        case "failure": self = .failure
        case "paused": self = .paused
        case "original": self = .original
        case "airing":
            self = .airing(airing: words == "conversation" ? .conversation : .translation(languages: words.split(separator: " ").dropFirst().map(String.init)))
        case "idle":
            let role = [SpiralAgentRole.conversation, .recording, .summary, .waiting, .waitingForPeople].first { "\($0)" == words }
            self = .idle(role: role, languages: role == nil ? words.split(separator: " ").map(String.init) : [])
        default: return nil
        }
    }
}
