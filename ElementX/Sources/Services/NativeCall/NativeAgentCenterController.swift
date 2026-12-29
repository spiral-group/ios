//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation
import MatrixRustSDK

// AGENT-PLATFORM (Brief 0063 Slice 3; 1.0.5, R8, SDK spiral.10): the call's Agent Center. Every decision is Rust's
// (`SpiralAgentCenter`, one object per call): what is read when, which write replaces which, what a refusal means, what
// the sheet shows. This adapter gives it what happened, starts what it asks for in its order, hands each answer back
// under its ticket, and looks again when it says. Views read `snapshotPublisher` and never call the REST API themselves.

/// What the call's screen reads of its assistants: Rust's snapshot, what the owner's writes say meanwhile, and the
/// chat's translation tool, which is the app's.
@dynamicMemberLookup
struct NativeAgentCenterSnapshot: Equatable {
    /// Rust's object, for the questions that take the call's roster (`stage`, `translationBlock`). It is asked on the
    /// main actor, where every step publishes its snapshot at once, so the two agree; nothing here changes it.
    private let source: SpiralAgentCenter
    var center: SpiralAgentCenterSnapshot
    /// The owner's writes that stand in for an agent's document, by its MXID (`spiral_call_agent_shown`'s `overrides`).
    var overrides: [String: SpiralAgentOverrides] = [:]
    /// Brief 0085: the call's translation beyond its roster, from the translation port.
    var translationFacts = NativeCallTranslationFacts()

    init(_ source: SpiralAgentCenter) {
        self.source = source
        center = source.snapshot()
    }

    /// Before the call's own Agent Center speaks: no platform, no assistants.
    init() {
        self.init(SpiralAgentCenter(config: .init(roomId: "", isConfigured: false)))
    }

    subscript<Value>(dynamicMember keyPath: KeyPath<SpiralAgentCenterSnapshot, Value>) -> Value {
        center[keyPath: keyPath]
    }

    /// Takes a step's snapshot.
    mutating func take(_ snapshot: SpiralAgentCenterSnapshot, now: UInt64) {
        center = snapshot
        let writers = Set(snapshot.ownerWrites.map(\.agentMxid))
        overrides = Dictionary(uniqueKeysWithValues: writers.map { ($0, source.overrides(agentMxid: $0, nowMs: now)) })
    }

    /// Where the person's own assistant stands.
    func stage(roster: SpiralCallRoster, ownAgents: [String], pickedAgentID: String?) -> SpiralOwnAssistantStage {
        source.stage(roster: roster, ownAgents: ownAgents, pickedAgentId: pickedAgentID)
    }

    /// Why the person's own assistant can't translate now. `ownShown`: what is shown of the one in the call.
    func translationBlock(roster: SpiralCallRoster, ownAgents: [String], ownShown: SpiralAgentShown?, pickedAgentID: String?) -> SpiralTranslationBlock? {
        source.translationBlock(roster: roster, ownAgents: ownAgents, ownShown: ownShown, pickedAgentId: pickedAgentID)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.center == rhs.center && lhs.overrides == rhs.overrides && lhs.translationFacts == rhs.translationFacts
    }
}

/// The room and the person's own agents, as the Agent Center needs them. Every closure may take its time.
struct NativeAgentCenterRoom {
    /// The joined and invited members and whether the person may kick; nil when the room couldn't be read.
    var read: @MainActor () async -> SpiralAgentCenterRoom?
    /// This person's client invites the agent (ADR-0017).
    var invite: @MainActor (String) async -> Bool
    /// This person's client kicks the agent (ADR-0082). `membership`: of one whose kick was refused, read after that; nil
    /// when it couldn't be read. Whether one already out counts as removed is Rust's to say.
    var kick: @MainActor (String) async -> (isDone: Bool, membership: SpiralAgentCenterMembership?)
}

nonisolated extension SpiralAgentCenterMembership {
    /// Nil for a membership Matrix doesn't know: Rust takes it for an unknown one, never for out.
    init?(_ membership: MembershipState) {
        switch membership {
        case .join: self = .join
        case .invite: self = .invite
        case .knock: self = .knock
        case .leave: self = .leave
        case .ban: self = .ban
        case .custom: return nil
        }
    }
}

@MainActor
final class NativeAgentCenterController {
    /// An action's end, of the call that asked for it.
    typealias Ended = @MainActor (Bool) -> Void

    private let center: SpiralAgentCenter
    private let agentPlatformService: AgentPlatformServiceProtocol?
    /// The session's Agents store (1.0.4 R1): the call's Limit page and consent prompt read through it. Weak: it goes
    /// with the session.
    private weak var agentsStore: AgentsStore?
    private let roomID: String
    private let room: NativeAgentCenterRoom
    /// Nil without a platform or a call: nothing to read or write.
    private let translationPort: NativeCallTranslationPortProtocol?
    /// The account's: every removal goes through it, and is sent again if the server never answers; every add too, which
    /// holds those back.
    private let owedRemovals: OwedAssistantRemovals?
    private var owedRemovalsCancellable: AnyCancellable?
    /// The person's own edit of an agent, for the session's Agents tab to show at once (S5).
    private let agentEdited: @MainActor (AgentReadModel) -> Void

    /// «Try again» on a job: the app toggles it as a tap on its button does.
    var toggleJob: (@MainActor (SpiralAssistantJob) -> Void)?
    /// «Try again» on a language move that failed: that session's translation moves to that language.
    var moveTranslation: (@MainActor (_ sessionID: String, _ language: String) -> Void)?
    /// How an «Undo» of the chat's «Call translation» ended (`undoChatTranslation`).
    var undoEnded: (@MainActor (SpiralAgentCenterUndoEnd) -> Void)?

    private let snapshotSubject: CurrentValueSubject<NativeAgentCenterSnapshot, Never>
    var snapshotPublisher: AnyPublisher<NativeAgentCenterSnapshot, Never> {
        snapshotSubject.eraseToAnyPublisher()
    }

    var snapshot: NativeAgentCenterSnapshot {
        snapshotSubject.value
    }

    init(agentPlatformService: AgentPlatformServiceProtocol?,
         agentsStore: AgentsStore? = nil,
         roomID: String,
         room: NativeAgentCenterRoom,
         translationPort: NativeCallTranslationPortProtocol? = nil,
         owedRemovals: OwedAssistantRemovals? = nil,
         center: SpiralAgentCenter? = nil, // For a test that listens to what Rust is told.
         agentEdited: @escaping @MainActor (AgentReadModel) -> Void = { _ in }) {
        self.center = center ?? SpiralAgentCenter(config: .init(roomId: roomID, isConfigured: agentPlatformService != nil))
        self.agentPlatformService = agentPlatformService
        self.agentsStore = agentsStore
        self.roomID = roomID
        self.room = room
        self.translationPort = translationPort
        self.owedRemovals = owedRemovals
        self.agentEdited = agentEdited
        snapshotSubject = .init(NativeAgentCenterSnapshot(self.center))
        // One of an earlier call may have ended a session that is on the sheet.
        owedRemovalsCancellable = owedRemovals?.answeredPublisher.sink { [weak self] in self?.reload() }
    }

    // MARK: - What the call asks for

    /// Reads the sessions, their controls and the person's own assistants again.
    func reload(ended: @escaping Ended = { _ in }) {
        ask(.reload, ended) { center.reload(nowMs: $0) }
    }

    /// Whether each own assistant can come (B4).
    func refreshJoinChecks(ended: @escaping Ended = { _ in }) {
        ask(.joinChecks, ended) { center.refreshJoinChecks(nowMs: $0) }
    }

    /// `job`: the job button the add came from, which «Try again» repeats.
    func attach(agentID: String, params: SpiralAttachParams, job: SpiralAssistantJob? = nil, ended: @escaping Ended = { _ in }) {
        ask(.attach(agentId: agentID), ended) { center.attach(agentId: agentID, params: params, job: job, nowMs: $0) }
    }

    /// Removes a session, or lets go of a join that takes too long (N8).
    func remove(sessionID: String, ended: @escaping Ended = { _ in }) {
        ask(.remove(sessionId: sessionID), ended) { center.remove(sessionId: sessionID, nowMs: $0) }
    }

    /// Takes the owner's pause off (F3a).
    func resume(agentID: String, ended: @escaping Ended = { _ in }) {
        ask(.resume(agentId: agentID), ended) { center.resume(agentId: agentID, nowMs: $0) }
    }

    /// Removes someone else's assistant from the chat (D6).
    func removeFromChat(agentMxid: String, ended: @escaping Ended = { _ in }) {
        ask(.removeFromChat(agentMxid: agentMxid), ended) { center.removeFromChat(agentMxid: agentMxid, nowMs: $0) }
    }

    /// Turns a switch on or off; the latest tap wins.
    func setSwitch(sessionID: String, control: SpiralVoiceSwitch, enabled: Bool, ended: @escaping Ended = { _ in }) {
        ask(.switch(sessionId: sessionID, control: control), ended) {
            center.setSwitch(sessionId: sessionID, control: control, enabled: enabled, nowMs: $0)
        }
    }

    func setTranslation(sessionID: String, params: SpiralVoiceTranslationParams, ended: @escaping Ended = { _ in }) {
        ask(.translation(sessionId: sessionID), ended) { center.setTranslation(sessionId: sessionID, params: params, nowMs: $0) }
    }

    func disableTranslation(sessionID: String, ended: @escaping Ended = { _ in }) {
        ask(.translation(sessionId: sessionID), ended) { center.disableTranslation(sessionId: sessionID, errorRow: .translation, nowMs: $0) }
    }

    /// «Undo» of the chat's «Call translation» in an assistant of the person's whose document says that the tool turned it on.
    /// Its session needn't be known yet: Rust keeps the wish, and how it ended comes through `undoEnded`.
    func undoChatTranslation(agentMxid: String) {
        ask(.undoChatTranslation(agentMxid: agentMxid), { _ in }, { center.undoChatTranslation(agentMxid: agentMxid, nowMs: $0) })
    }

    /// The private call: the talk off, then the interpreter of `pair` on.
    func switchToInterpreter(sessionID: String, pair: [String], ended: @escaping Ended = { _ in }) {
        ask(.pocketSwitch(sessionId: sessionID), ended) { center.switchToInterpreter(sessionId: sessionID, pair: pair, nowMs: $0) }
    }

    /// The private call: the interpreter off, then the talk on.
    func switchToTalk(sessionID: String, ended: @escaping Ended = { _ in }) {
        ask(.pocketSwitch(sessionId: sessionID), ended) { center.switchToTalk(sessionId: sessionID, nowMs: $0) }
    }

    /// The pocket pair the sheet shows for a session; nil once it leaves the assistant's page.
    func pocketPairChanged(sessionID: String, pair: [String]?) {
        center.pocketPairChanged(sessionId: sessionID, pair: pair)
    }

    /// The person's language, with every change of it and before a translation of theirs is moved to it: an assistant still being
    /// added for the one before gets this one.
    func myLanguageChanged(_ language: String) {
        center.myLanguageChanged(language: language)
    }

    /// «Try again» on a job's refusal.
    func tryAgain(job: SpiralAssistantJob, facts: SpiralTryAgainFacts) {
        take(center.tryAgain(job: job, facts: facts, nowMs: SpiralCallClock.now))
    }

    /// Who is in the call as of its last look: an owner's write its agent's document states is settled.
    func settle(_ roster: SpiralCallRoster) {
        take(center.settle(roster: roster, nowMs: SpiralCallClock.now))
    }

    func clearError() {
        take(center.clearError())
    }

    /// The call ended, or its screen stopped: Rust cancels the reads and the writes of the switches and the translation. A
    /// removal, a kick, a resume, an invite and an add already sent go on without the call; their answers change nothing.
    func stop() {
        take(center.stop())
        lookTask = nil
        owedRemovalsCancellable = nil
        owedRemovals?.callEnded()
    }

    // MARK: - Steps

    /// What was asked and hasn't ended, in the order asked.
    private var waiting: [(id: Int, action: SpiralAgentCenterAction, ended: Ended)] = []
    private var asked = 0
    /// Effects still to start: one that starts another step (an end's follow-up) waits for its own turn.
    private var effects: [(effect: SpiralAgentCenterEffect, askedID: Int?)] = []
    private var isPerforming = false
    private var running: [UInt64: Task<Void, Never>] = [:]
    @CancellableTask private var lookTask: Task<Void, Never>?

    private func ask(_ action: SpiralAgentCenterAction, _ ended: @escaping Ended, _ step: (UInt64) -> SpiralAgentCenterStep) {
        asked += 1
        let id = asked
        waiting.append((id, action, ended))
        take(step(SpiralCallClock.now), askedID: id)
    }

    /// In this order: a cancel comes before the request that replaces what it cancels.
    private func take(_ step: SpiralAgentCenterStep, askedID: Int? = nil) {
        // Before anything starts: a removal still owed for one of these would take the assistant away again.
        step.usedSessions.forEach { owedRemovals?.usedAgain(sessionID: $0) }
        // Queued before the snapshot is told: who hears it may take another step, whose effects come after these.
        effects += step.effects.map { ($0, askedID) }
        look(at: step.nextLookAtMs)
        if let snapshot = step.snapshot {
            snapshotSubject.value.take(snapshot, now: SpiralCallClock.now)
        }
        for undo in step.undoEnds {
            undoEnded?(undo.end)
        }
        guard !isPerforming else { return }
        isPerforming = true
        while !effects.isEmpty {
            let (effect, askedID) = effects.removeFirst()
            perform(effect, askedID: askedID)
        }
        isPerforming = false
    }

    /// The one timer, in place of the last step's.
    private func look(at time: UInt64?) {
        lookTask = time.map { time in
            Task { [weak self] in
                guard await SpiralCallClock.wait(until: time), let self else { return }
                take(center.look(nowMs: SpiralCallClock.now))
            }
        }
    }

    private func perform(_ effect: SpiralAgentCenterEffect, askedID: Int?) {
        switch effect {
        case .request(let ticket, let request):
            start(ticket) { [answer = answerer] in await answer(request) }
        case .cancel(let ticket):
            running[ticket]?.cancel()
        case .invite(let ticket, let agentMxid):
            start(ticket) { [room] in await .done(ok: room.invite(agentMxid)) }
        case .kick(let ticket, let agentMxid):
            start(ticket) { [room] in
                let kick = await room.kick(agentMxid)
                return .kick(ok: kick.isDone, membership: kick.membership)
            }
        case .readRoom(let ticket):
            start(ticket) { [room] in await .room(room: room.read()) }
        case .refreshTranslationFacts(let ticket):
            start(ticket) { [weak self] in await .done(ok: self?.refreshTranslationFacts() ?? false) }
        case .moveTranslationToMyLanguage(let sessionID, let language):
            moveTranslation?(sessionID, language)
        case .toggleJob(let job):
            toggleJob?(job)
        case .ended(let action, let isDone):
            end(action, isDone: isDone, askedID: askedID)
        }
    }

    /// An end in the step a call returned is that call's, though an earlier one of the same action may still wait: Rust
    /// drops a second tap at once. Any other is the oldest's: Rust runs what it kept of one action one after another.
    private func end(_ action: SpiralAgentCenterAction, isDone: Bool, askedID: Int?) {
        guard let index = waiting.firstIndex(where: { $0.id == askedID && $0.action == action }) ?? waiting.firstIndex(where: { $0.action == action }) else {
            return
        }
        waiting.remove(at: index).ended(isDone)
    }

    /// What runs holds what it needs and not the controller: what Rust doesn't cancel goes on after the call.
    private func start(_ ticket: UInt64, _ work: @escaping @MainActor () async -> SpiralAgentCenterAnswer) {
        running[ticket] = Task { [weak self] in
            var answer = await work()
            // Cancelled before anything came: no answer, not a failed one.
            if Task.isCancelled, case .http(status: 0, _, _) = answer { answer = .cancelled }
            guard let self else { return }
            running[ticket] = nil
            take(center.answer(ticket: ticket, answer: answer, nowMs: SpiralCallClock.now))
        }
    }

    /// Answers a request, without the controller.
    private var answerer: @MainActor (SpiralAgentCenterRequest) async -> SpiralAgentCenterAnswer {
        { [agentPlatformService, translationPort, owedRemovals, roomID, agentEdited] request in
            guard let agentPlatformService else { return .http(status: 0, body: "") }
            switch request {
            case .listOwnAgents:
                switch await agentPlatformService.listMyPersonalAgents() {
                case .success(let view):
                    return .ownAgents(agents: view.agents.map(SpiralAgentCenterOwnAgent.init))
                case .failure(let error):
                    MXLog.warning("Agent center: listMyPersonalAgents failed: \(error)")
                    return .ownAgents(agents: nil)
                }
            case .readCatalog:
                return await .catalog(languages: translationPort?.languages())
            case .resume(let agentID):
                var patch = AgentEditPatch()
                patch.paused = false
                switch await agentPlatformService.editAgent(agentID: agentID, patch: patch) {
                case .success(let readModel):
                    agentEdited(readModel)
                    return .resumed(ok: true)
                case .failure(let error):
                    MXLog.warning("Agent center: resume failed for \(agentID): \(error)")
                    return .resumed(ok: false)
                }
            default:
                let send = { await agentPlatformService.agentCenterAnswer(to: request, roomID: roomID) }
                let answer = switch (request, owedRemovals) {
                case (.end(let sessionID), let owedRemovals?): await owedRemovals.end(sessionID: sessionID)
                case (.attach, let owedRemovals?): await owedRemovals.add(send)
                default: await send()
                }
                return .http(status: answer.status, body: answer.body, retryAfterS: answer.retryAfterSeconds)
            }
        }
    }

    // MARK: - The app's own pages

    /// The weekly Limit page for an own agent (Brief 0079 3c), read through the session's store. Nil without a platform.
    func makeUsageViewModel(agentID: String) -> AgentUsageScreenViewModel? {
        guard agentPlatformService != nil, let agentsStore else { return nil }
        return AgentUsageScreenViewModel(agentID: agentID, store: agentsStore)
    }

    /// The consent prompt the sheet shows for "Allow AI" (F3b): Brief 0078's own screen and words.
    func makeAIConsentViewModel() -> AIConsentPromptScreenViewModel? {
        guard agentPlatformService != nil, let agentsStore else { return nil }
        return AIConsentPromptScreenViewModel(store: agentsStore, privacyURL: SpiralEnvironment.current.privacyURL)
    }

    // MARK: - Translation for everyone (Brief 0085)

    /// Publishes "my language" with the call membership (ADR-0094 A.1).
    func publishMyLanguage(_ language: String) async -> Bool {
        await translationPort?.publishMyLanguage(language, roomID: roomID) ?? false
    }

    /// Reads the chat's tool. A read that fails keeps what was known, and says so.
    private func refreshTranslationFacts() async -> Bool {
        guard let translationPort, case .success(let tool) = await translationPort.tool(roomID: roomID) else { return false }
        snapshotSubject.value.translationFacts.tool = tool
        return true
    }
}

private extension SpiralAgentCenterOwnAgent {
    init(_ agent: PersonalAgentSummary) {
        self.init(id: agent.id, mxid: agent.matrixUserID, displayName: agent.displayName, avatarMxc: agent.avatarMXC, lifecycleState: agent.lifecycleState)
    }
}

/// The call's "Перевод звонков" screen reads and stores the chat's tool through the call (row 14).
extension NativeAgentCenterController: CallTranslationToolServiceProtocol {
    func languages() async -> [SpiralCatalogLanguage]? {
        snapshot.availableLanguages.isEmpty ? await translationPort?.languages() : snapshot.availableLanguages
    }

    func translationTool() async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError> {
        await translationPort?.tool(roomID: roomID) ?? .failure(.unavailable)
    }

    /// Stores this chat's personal tool "Call translation" (A.5, row 14), then reads it back: a store that failed part way
    /// changed the room too (one own tool off, the next not), and the call shows what the room says now. Only the call lab
    /// reaches this; from a call nobody is asked about AI, so `consent` isn't used.
    func storeTranslationTool(_ tool: NativeCallTranslationTool,
                              change: NativeCallTranslationToolChange,
                              consent: CallTranslationAIConsent?) async -> NativeCallTranslationToolWrite {
        guard let translationPort else { return .failed }
        let written = await translationPort.setTool(tool, isLanguage: change == .language, roomID: roomID)
        if case .stored(let blocked) = written {
            var tool = tool
            if blocked != nil { tool.translatesIfNobodyDoes = false }
            snapshotSubject.value.translationFacts.tool = tool.isEnabled ? tool : nil
        }
        _ = await refreshTranslationFacts()
        return written
    }
}

// MARK: - The app's words for Rust's facts

extension SpiralAgentCenterArtifact {
    /// Capturing right now. `isEnabled` alone stays true after a stop: the artifact still exists and is still published.
    var isLive: Bool {
        isEnabled && !isStopped
    }
}

extension AILimitPause {
    init(_ pause: SpiralAgentPause) {
        self = switch pause {
        case .until(let atEpochMs): .until(Date(timeIntervalSince1970: TimeInterval(atEpochMs) / 1000))
        case .untilChanged: .untilChanged
        }
    }
}

/// The AI limit stopped the owner's own assistant mid-call (D7, D10), or paused one of its categories. The call screen
/// says it in one line to the owner only; the others just stop hearing the assistant.
extension SpiralAgentCenterLimitStop {
    /// «Перевод на паузе до понедельника», «Лимит ИИ на эту неделю исчерпан».
    func line(now: Date = .now, calendar: Calendar = .current) -> String {
        switch self {
        case .limitReached(let isWeekly):
            return isWeekly ? UntranslatedL10n.screenNativeCallLimitUsedUpThisWeek : UntranslatedL10n.screenNativeCallLimitUsedUp
        case .categoryPaused(let category, let untilEpochMs):
            let until = untilEpochMs.map { AgentLimitWording.until(Date(timeIntervalSince1970: TimeInterval($0) / 1000), now: now, calendar: calendar) }
            // Translation stops on its own; any other cap ends the assistant's part of the call.
            if AgentUsage.Category(serverValue: category) == .callTranslation {
                return until.map(UntranslatedL10n.screenNativeCallLimitTranslationPausedUntil) ?? UntranslatedL10n.screenNativeCallLimitTranslationPaused
            }
            return until.map(UntranslatedL10n.screenNativeCallLimitAssistantPausedUntil) ?? UntranslatedL10n.screenNativeCallLimitAssistantPaused
        }
    }
}

extension SpiralTranslationRefusal {
    /// Why translation can't be turned on (ADR-0094 A.2): the per-call cap reads as a pause without a date.
    var line: String {
        switch reason {
        case .aiLimit: SpiralAgentCenterLimitStop.limitReached(isWeekly: false).line()
        case .translationPaused, .callCap: SpiralAgentCenterLimitStop.categoryPaused(category: "call_translation", untilEpochMs: pauseUntilEpochMs).line()
        }
    }
}
