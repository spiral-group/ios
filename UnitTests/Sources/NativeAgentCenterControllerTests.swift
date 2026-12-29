//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (1.0.5, R8): the call's Agent Center as the app drives it. What it decides is Rust's, pinned by
// `SpiralAgentCenterVectorsTests`; here is the adapter: requests sent, answers handed back, ends told to who asked, the
// timer, and what goes on after the call.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NativeAgentCenterControllerTests {
    private static let agentMxid = "@assistant-red:spiral.md"
    private let service = AgentPlatformServiceMock()
    private let backend = AgentCenterBackendStub()
    private let room = RoomStub()

    init() {
        service.agentCenterAnswerToRoomIDClosure = { [backend] request, _ in await backend.answer(to: request) }
        service.listMyPersonalAgentsReturnValue = .success(.init(agents: [PersonalAgentSummary(id: "agent-1", matrixUserID: Self.agentMxid,
                                                                                                displayName: "Red's Assistant", avatarMXC: nil,
                                                                                                visibility: "private", lifecycleState: "active")],
                                                                 provisioningStatus: .ready))
    }

    @Test
    func aReadAsksInRustsOrderAndPublishesWhatItRead() async {
        let port = TranslationPortStub()
        port.tool = .success(NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: true))
        let controller = makeController(port: port)
        #expect(controller.snapshot.isConfigured, "the dock's button is there from the first frame")
        #expect(!controller.snapshot.isAvailable)

        await controller.reloaded()

        #expect(backend.log == ["sessions", "controls session-1"])
        #expect(controller.snapshot.isAvailable)
        #expect(controller.snapshot.sessions.map(\.sessionId) == ["session-1"])
        #expect(controller.snapshot.candidates.map(\.name) == ["Red's Assistant"])
        #expect(controller.snapshot.candidates.first?.isRoomMember == true)
        #expect(controller.snapshot.canRemoveOthersFromChat)
        #expect(controller.snapshot.availableLanguages == port.catalog)
        #expect(controller.snapshot.translationFacts.tool?.language == "uk")
    }

    @Test
    func withoutAPlatformNothingIsReadAndNothingIsOffered() async {
        let controller = NativeAgentCenterController(agentPlatformService: nil, roomID: "!room:spiral.md", room: .none)
        #expect(!controller.snapshot.isConfigured)
        await controller.reloaded()
        #expect(!controller.snapshot.isAvailable)
    }

    /// Rust drops a tap for the state already being written and ends it at once. That end is the second tap's: the first
    /// one still waits, and hears its own.
    @Test
    func anEndGoesToTheTapWhoseStepSaidIt() async {
        let controller = makeController()
        await controller.reloaded()
        let answer = Hold()
        backend.hold = answer
        var ends: [String] = []

        controller.setSwitch(sessionID: "session-1", control: .summary, enabled: true) { ends.append("first \($0)") }
        controller.setSwitch(sessionID: "session-1", control: .summary, enabled: true) { ends.append("second \($0)") }
        #expect(ends == ["second false"])
        #expect(controller.snapshot.actionsInFlight == [.switch(sessionId: "session-1", control: .summary)])

        await answer.untilHeld()
        answer.open()
        await waitUntil { ends.count == 2 }
        #expect(ends == ["second false", "first true"])
        #expect(controller.snapshot.actionsInFlight.isEmpty)
    }

    /// The latest tap wins: the write it replaces is cancelled, and its cancelled answer is no failure.
    @Test
    func aNewerTapCancelsTheWriteItReplaces() async {
        let controller = makeController()
        await controller.reloaded()
        let answer = Hold()
        backend.hold = answer
        controller.setSwitch(sessionID: "session-1", control: .summary, enabled: true)
        await answer.untilHeld()

        controller.setSwitch(sessionID: "session-1", control: .summary, enabled: false)
        await waitUntil { answer.isCancelled }
        #expect(answer.isCancelled)

        await waitUntil { controller.snapshot.actionsInFlight.isEmpty }
        #expect(backend.writes.last == "summary disabled")
        #expect(controller.snapshot.lastError == nil)
    }

    /// The person left while their assistant was being removed: the removal reaches the server, or the assistant would go
    /// on recording. A switch's write still out is cancelled.
    @Test
    func leavingTheCallLetsARemovalFinishAndCancelsAWrite() async {
        var controller: NativeAgentCenterController? = makeController()
        await controller?.reloaded()
        var ends = [String]()
        let write = Hold()
        backend.hold = write
        controller?.setSwitch(sessionID: "session-1", control: .recording, enabled: true) { _ in ends.append("write") }
        await write.untilHeld()
        let removal = Hold()
        backend.hold = removal
        controller?.remove(sessionID: "session-1") { _ in ends.append("removal") }
        await removal.untilHeld()

        controller?.stop()
        #expect(ends == ["write", "removal"], "one step's effects, in its order")
        controller = nil

        await waitUntil { write.isCancelled }
        #expect(write.isCancelled)
        #expect(!removal.isCancelled)
        removal.open()
        await waitUntil { backend.log.last == "ended session-1" }
        #expect(backend.log.last == "ended session-1")
    }

    /// A removal the server never answers outlives the call: the account sends it again. What the server answered then is read
    /// again by a call on screen.
    @Test
    func aRemovalWithoutAnAnswerIsTheAccounts() async {
        var stored: String?
        let removals = OwedAssistantRemovals(stored: nil, store: { stored = $0 }, reachability: Empty().eraseToAnyPublisher()) { [backend] in
            await backend.answer(to: .end(sessionId: $0))
        }
        backend.endsAreLost = true
        let first = makeController(owedRemovals: removals)
        await first.reloaded()
        var ends: [Bool] = []
        first.remove(sessionID: "session-1") { ends.append($0) }
        await waitUntil { ends == [false] }
        #expect(ends == [false], "the sheet says so, as before")
        first.stop()
        #expect(stored?.contains("session-1") == true)
        
        // The next call takes the session up again: Rust says so, and the removal is forgotten.
        let second = makeController(owedRemovals: removals)
        await second.reloaded()
        second.setSwitch(sessionID: "session-1", control: .summary, enabled: true)
        #expect(stored == nil)
    }

    @Test
    func afterTheCallAnActionEndsAtOnceAndAsksNothing() async {
        let controller = makeController()
        await controller.reloaded()
        controller.stop()
        let asked = backend.log.count
        var ends: [Bool] = []

        controller.setSwitch(sessionID: "session-1", control: .summary, enabled: true) { ends.append($0) }

        #expect(ends == [false])
        try? await Task.sleep(for: .milliseconds(50))
        #expect(backend.log.count == asked)
    }

    /// A session still tearing down is read again in a second, with nobody asking: the one timer.
    @Test
    func theTimerLooksWhenRustSays() async {
        backend.state = "ending"
        let controller = makeController()
        await controller.reloaded()
        #expect(controller.snapshot.sessions.first?.isEnding == true)

        backend.state = nil
        await waitUntil(seconds: 10) { controller.snapshot.sessions.isEmpty }
        #expect(controller.snapshot.sessions.isEmpty)
    }

    /// The owner's tap stands in for the document until it is written, for the agent's row and nothing else.
    @Test
    func anOwnersWriteStandsInForTheDocument() async {
        let controller = makeController()
        await controller.reloaded()
        let answer = Hold()
        backend.hold = answer

        controller.setSwitch(sessionID: "session-1", control: .recording, enabled: true)

        #expect(controller.snapshot.overrides[Self.agentMxid]?.recording == true)
        #expect(controller.snapshot.actionsInFlight == [.switch(sessionId: "session-1", control: .recording)])
        await answer.untilHeld()
        answer.open()
    }

    @Test
    func resumingAnAssistantTellsTheAgentsTab() async {
        let edited = AgentReadModel(agentID: "agent-1", matrixUserID: Self.agentMxid, displayName: "Red's Assistant", avatarMXC: nil,
                                    kind: "personal_assistant", visibility: "private", lifecycleState: "active", organizationID: "org",
                                    roomCount: 1, activeToolCount: 0, configVersionNumber: 1, persona: nil, paused: false, ownerDMReachable: true)
        service.editAgentAgentIDPatchReturnValue = .success(edited)
        var told: [String] = []
        let controller = makeController { told.append($0.agentID) }
        await controller.reloaded()

        let isDone = await withCheckedContinuation { continuation in
            controller.resume(agentID: "agent-1") { continuation.resume(returning: $0) }
        }

        #expect(isDone)
        #expect(told == ["agent-1"])
        #expect(service.editAgentAgentIDPatchReceivedArguments?.patch.paused == false)
    }

    @Test
    func aRefusedRemovalFromTheChatStaysOnThatAssistant() async {
        let controller = makeController()
        await controller.reloaded()
        var ends: [Bool] = []
        controller.removeFromChat(agentMxid: "@assistant-blue:spiral.md") { ends.append($0) }
        await waitUntil { ends.count == 1 }
        #expect(ends == [false])
        #expect(controller.snapshot.lastErrorScope == .foreign(agentMxid: "@assistant-blue:spiral.md"))
    }

    /// «Try again» on a refused start: Rust asks for the button's own tap.
    @Test
    func tryingAgainTogglesTheJobAsATapDoes() async {
        let controller = makeController()
        await controller.reloaded()
        backend.refusesWrites = true
        var ends: [Bool] = []
        controller.setSwitch(sessionID: "session-1", control: .summary, enabled: true) { ends.append($0) }
        await waitUntil { ends.count == 1 }
        #expect(ends == [false])
        #expect(controller.snapshot.lastError == .rejected(detail: "not now"))

        var toggled: [SpiralAssistantJob] = []
        controller.toggleJob = { toggled.append($0) }
        controller.tryAgain(job: .summary, facts: .init(isTranslationOn: false, isSummaryOn: false, isRecordingOn: false, isTalking: false,
                                                        ownLanguage: nil, myLanguage: "uk"))
        #expect(toggled == [.summary])
    }

    /// «Try again» on a language move that failed: the session and the language Rust names reach the app.
    @Test
    func tryingAgainMovesThatSessionToThatLanguage() async {
        let controller = makeController()
        await controller.reloaded()
        var moves: [String] = []
        controller.moveTranslation = { moves.append("\($0) \($1)") }

        controller.tryAgain(job: .translation, facts: .init(isTranslationOn: true, isSummaryOn: false, isRecordingOn: false, isTalking: false,
                                                            ownLanguage: "en", myLanguage: "uk"))
        #expect(moves == ["session-1 uk"])
    }

    /// «Undo» of the chat's «Call translation»: how it ended is told apart from its end, by which alone a failure couldn't be
    /// told from a wish that something newer took the place of.
    @Test
    func howAnUndoEndedIsTold() async {
        let controller = makeController()
        await controller.reloaded()
        var ends: [SpiralAgentCenterUndoEnd] = []
        controller.undoEnded = { ends.append($0) }

        backend.source = "room_tool"
        backend.refusesWrites = true
        await controller.reloaded()
        controller.undoChatTranslation(agentMxid: Self.agentMxid)
        await waitUntil { ends.count == 1 }
        #expect(ends == [.failed])
        #expect(controller.snapshot.lastErrorScope == .session(sessionId: "session-1", row: .translation))

        backend.refusesWrites = false
        controller.undoChatTranslation(agentMxid: Self.agentMxid)
        await waitUntil { ends.count == 2 }
        #expect(ends == [.failed, .done])
        #expect(backend.writes == ["translation disabled"])

        // The call is over with the wish still kept.
        backend.state = nil
        let next = makeController()
        next.undoEnded = { ends.append($0) }
        next.undoChatTranslation(agentMxid: Self.agentMxid)
        next.stop()
        #expect(ends == [.failed, .done, .replaced])
    }

    /// Whose the agents are is known once the platform's list came, an empty one too, and not by a read that failed.
    @Test
    func anUnreadListOfOnesOwnAgentsIsNoEmptyOne() async {
        backend.state = nil
        service.listMyPersonalAgentsReturnValue = .failure(.serverError(status: 503))
        let controller = makeController()
        await controller.reloaded()
        #expect(!controller.snapshot.isOwnAgentsRead)
        // The platform answered about the call, so this was «no assistant» until spiral.15.
        #expect(controller.snapshot.isAvailable)
        #expect(controller.snapshot.stage(roster: .empty, ownAgents: [], pickedAgentID: nil) == .unavailable)

        service.listMyPersonalAgentsReturnValue = .success(.init(agents: [], provisioningStatus: .ready))
        await controller.reloaded()
        #expect(controller.snapshot.isOwnAgentsRead)
        #expect(controller.snapshot.ownAgentMxids.isEmpty)
        #expect(controller.snapshot.stage(roster: .empty, ownAgents: [], pickedAgentID: nil) == .noAssistant)
    }

    /// The platform refuses an assistant that isn't in an invite-only chat: this person's client invites it, and the add
    /// goes again.
    @Test
    func anAssistantOutsideTheChatIsInvitedByThisClientThenAdded() async {
        backend.state = nil
        backend.needsInvite = true
        room.members = []
        let controller = makeController()
        await controller.reloaded()
        var ends: [Bool] = []

        controller.attach(agentID: "agent-1", params: .init(translation: nil, recording: false, summary: true, conversation: false)) { ends.append($0) }
        await waitUntil { ends.count == 1 }

        #expect(room.invited == [Self.agentMxid])
        #expect(backend.log.filter { $0 == "add agent-1" }.count == 2)
        #expect(ends == [true])
    }

    /// The person's own client kicks somebody else's assistant out of the chat; the room says so by leaving it out.
    @Test
    func aRemovalFromTheChatKicksAndIsDone() async {
        room.kicks = true
        let controller = makeController()
        await controller.reloaded()
        var ends: [Bool] = []

        controller.removeFromChat(agentMxid: "@assistant-blue:spiral.md") { ends.append($0) }
        await waitUntil { ends.count == 1 }

        #expect(room.kicked == ["@assistant-blue:spiral.md"])
        #expect(ends == [true])
        #expect(controller.snapshot.lastError == nil)
    }

    /// The server refuses to kick one who is already out: Rust hears how they stand to the room, and says which refusal is
    /// a removal.
    @Test
    func aRefusedKickOfOneAlreadyOutIsDone() async {
        for (membership, isDone) in [(SpiralAgentCenterMembership?.some(.leave), true), (.ban, true), (.join, false), (nil, false)] {
            let room = RoomStub()
            room.membership = membership
            let controller = makeController(room: room)
            await controller.reloaded()
            var ends: [Bool] = []

            controller.removeFromChat(agentMxid: "@assistant-blue:spiral.md") { ends.append($0) }
            await waitUntil { ends.count == 1 }

            #expect(ends == [isDone], "\(String(describing: membership))")
            #expect((controller.snapshot.lastError == nil) == isDone, "\(String(describing: membership))")
        }
    }

    /// Every membership Matrix has reaches Rust as it is; one it doesn't have is unknown, never out.
    @Test
    func aMembershipReachesRustAsItIs() {
        let known: [(MembershipState, SpiralAgentCenterMembership)] = [(.join, .join), (.invite, .invite), (.knock, .knock), (.leave, .leave), (.ban, .ban)]
        for (membership, expected) in known {
            #expect(SpiralAgentCenterMembership(membership) == expected)
        }
        #expect(SpiralAgentCenterMembership(.custom(value: "away")) == nil)
    }

    /// A room that couldn't be read is not a room without the assistant, nor one where the person may kick.
    @Test
    func aRoomThatCouldntBeReadOffersNoRemoval() async {
        room.members = nil
        let controller = makeController()
        #expect(await controller.reloaded())
        #expect(room.reads > 0)
        #expect(controller.snapshot.isAvailable)
        #expect(controller.snapshot.canRemoveOthersFromChat == false)
    }

    /// A step asked for by whoever hears a snapshot or an end: its effects come after those of the step being told, and each
    /// end goes to its own tap. By kicks: they start in order on this actor, where requests may overtake each other.
    @Test
    func aStepAskedForFromInsideAnotherWaitsItsTurn() async {
        room.kicks = true
        let controller = makeController()
        await controller.reloaded()
        let first = "@assistant-blue:spiral.md"
        let second = "@assistant-green:spiral.md"
        let third = "@assistant-grey:spiral.md"
        var ends: [String] = []
        var hasAsked = false
        let subscription = controller.snapshotPublisher.sink { snapshot in
            // Inside the first tap's own snapshot.
            guard !hasAsked, snapshot.actionsInFlight == [.removeFromChat(agentMxid: first)] else { return }
            hasAsked = true
            controller.removeFromChat(agentMxid: second) { ends.append("second \($0)") }
        }

        controller.removeFromChat(agentMxid: first) { isDone in
            ends.append("first \(isDone)")
            // Inside an end.
            controller.removeFromChat(agentMxid: third) { ends.append("third \($0)") }
        }
        #expect(hasAsked)
        await waitUntil { ends.count == 3 }

        #expect(room.kicked == [first, second, third], "in the order asked")
        #expect(ends == ["first true", "second true", "third true"])
        #expect(controller.snapshot.actionsInFlight.isEmpty)
        subscription.cancel()
    }

    /// Review (lane BW): a store that failed part way changed the room (turning off every own tool, the first went and
    /// the next didn't). The call shows what the room says now, not what it showed before.
    @Test
    func aTranslationToolStoreThatFailedPartWayShowsWhatTheRoomSays() async {
        let port = TranslationPortStub()
        let shown = NativeCallTranslationTool(isEnabled: true, language: "en", translatesIfNobodyDoes: true, toolID: "t1", agentID: "agent-1")
        let left = NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: true, toolID: "t2", agentID: "agent-2")
        port.tool = .success(shown)
        let controller = makeController(port: port)
        await controller.reloaded()
        #expect(controller.snapshot.translationFacts.tool == shown)

        port.storeFailsLeaving = .success(left)
        let written = await controller.storeTranslationTool(NativeCallTranslationTool(isEnabled: false, language: ""), change: .main, consent: nil)

        #expect(written == .failed)
        #expect(controller.snapshot.translationFacts.tool == left)
    }

    // MARK: - The app's words

    @Test
    func theLineSaysWhatStoppedAndUntilWhen() {
        let monday = Date(timeIntervalSince1970: 1_794_787_200)
        let until = Int64(monday.timeIntervalSince1970 * 1000)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let thursday = monday.addingTimeInterval(-3.5 * 86400)

        #expect(SpiralAgentCenterLimitStop.limitReached(isWeekly: true).line() == UntranslatedL10n.screenNativeCallLimitUsedUpThisWeek)
        #expect(SpiralAgentCenterLimitStop.limitReached(isWeekly: false).line() == UntranslatedL10n.screenNativeCallLimitUsedUp)
        #expect(SpiralAgentCenterLimitStop.categoryPaused(category: "call_translation", untilEpochMs: until).line(now: thursday, calendar: utc)
            == UntranslatedL10n.screenNativeCallLimitTranslationPausedUntil(UntranslatedL10n.screenAgentUsageUntilMonday))
        #expect(SpiralAgentCenterLimitStop.categoryPaused(category: "call_translation", untilEpochMs: nil).line() == UntranslatedL10n.screenNativeCallLimitTranslationPaused)
        #expect(SpiralAgentCenterLimitStop.categoryPaused(category: "calls", untilEpochMs: until).line(now: thursday, calendar: utc)
            == UntranslatedL10n.screenNativeCallLimitAssistantPausedUntil(UntranslatedL10n.screenAgentUsageUntilMonday))
        #expect(SpiralAgentCenterLimitStop.categoryPaused(category: "a newer one", untilEpochMs: nil).line() == UntranslatedL10n.screenNativeCallLimitAssistantPaused)
    }

    // MARK: - Helpers

    private func makeController(port: NativeCallTranslationPortProtocol = TranslationPortStub(),
                                room: RoomStub? = nil,
                                owedRemovals: OwedAssistantRemovals? = nil,
                                agentEdited: @escaping @MainActor (AgentReadModel) -> Void = { _ in }) -> NativeAgentCenterController {
        let room = room ?? self.room
        return NativeAgentCenterController(agentPlatformService: service,
                                           roomID: "!room:spiral.md",
                                           room: NativeAgentCenterRoom { [room] in
                                               room.reads += 1
                                               return room.members.map { .init(members: $0 + room.invited, canKick: true) }
                                           } invite: { [room] agent in
                                               room.invited.append(agent)
                                               return true
                                           } kick: { [room] agent in
                                               room.kicked.append(agent)
                                               return (room.kicks, room.membership)
                                           },
                                           translationPort: port,
                                           owedRemovals: owedRemovals,
                                           agentEdited: agentEdited)
    }

    private func waitUntil(seconds: Int = 5, _ condition: () -> Bool) async {
        for _ in 0..<(seconds * 200) where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

extension NativeAgentCenterController {
    /// A read, until it ends.
    @discardableResult
    func reloaded() async -> Bool {
        await withCheckedContinuation { continuation in
            reload { continuation.resume(returning: $0) }
        }
    }
}

@MainActor
private final class RoomStub {
    /// Nil: it couldn't be read.
    var members: [String]? = ["@assistant-red:spiral.md"]
    var kicks = false
    /// Of whoever a refused kick was for.
    var membership: SpiralAgentCenterMembership?
    var reads = 0
    var invited: [String] = []
    var kicked: [String] = []
}

/// One session of one's own assistant, as the backend answers for it.
@MainActor
private final class AgentCenterBackendStub {
    /// Nil: no session.
    var state: String? = "active"
    var refusesWrites = false
    /// Who turned the translation on; nil: it is off.
    var source: String?
    /// The next add wants the agent invited first.
    var needsInvite = false
    /// A removal gets no answer.
    var endsAreLost = false
    /// Holds the next write or removal.
    var hold: Hold?
    private(set) var log: [String] = []
    private(set) var writes: [String] = []
    private var revision = 1

    func answer(to request: SpiralAgentCenterRequest) async -> PlatformAnswer {
        switch request {
        case .listSessions:
            log.append("sessions")
            let items = state.map { [["id": "session-1", "agent_mxid": "@assistant-red:spiral.md", "room_id": "!room:spiral.md", "state": $0]] } ?? []
            return json(200, ["items": items])
        case .readControls(let sessionID):
            log.append("controls \(sessionID)")
            return json(200, controls)
        case .putControl(_, let control, let body):
            let hold = takeHold()
            guard await hold?.isAnswered() ?? true else { return PlatformAnswer(status: 0, body: "") }
            if refusesWrites { return json(422, ["type": "/errors/rejected", "detail": "not now"]) }
            let write = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
            writes.append("\(control) \(write?["state"] as? String ?? "")")
            if control == "translation" { source = nil }
            revision += 1
            return json(200, ["controls": controls])
        case .end where endsAreLost:
            return PlatformAnswer(status: 0, body: "")
        case .end(let sessionID):
            let hold = takeHold()
            _ = await hold?.isAnswered()
            log.append("ended \(sessionID)")
            state = nil
            return PlatformAnswer(status: 204, body: "")
        case .joinCheck:
            return json(200, ["reason": "ok"])
        case .attach(let agentID, _):
            log.append("add \(agentID)")
            if needsInvite {
                needsInvite = false
                return json(422, ["type": "/errors/agent-invite-required", "detail": "invite it first"])
            }
            state = "active"
            return json(202, ["session_id": "session-1"])
        case .readProgress, .readUsage, .listOwnAgents, .readCatalog, .resume:
            return json(404, ["type": "/errors/not-found"])
        }
    }

    private func takeHold() -> Hold? {
        defer { hold = nil }
        return hold
    }

    private var controls: [String: Any] {
        ["session_id": "session-1",
         "effective": source.map { ["source": $0, "for_language": "uk", "lanes": [["speaker": "@bob:spiral.md", "input": "voice", "language": "uk"]]] }
             ?? ["source": "off", "lanes": [Any]()] as [String: Any],
         "call_artifacts": ["recording_enabled": false, "recording_stopped": false, "summary_enabled": false],
         "conversation": ["active": false, "available": true, "revision": revision],
         "overrides": [["control": "recording", "state": "disabled", "revision": revision], ["control": "summary", "state": "disabled", "revision": revision]]]
    }

    private func json(_ status: UInt16, _ body: [String: Any]) -> PlatformAnswer {
        PlatformAnswer(status: status, body: String(decoding: (try? JSONSerialization.data(withJSONObject: body)) ?? Data(), as: UTF8.self))
    }
}

/// An answer that waits to be let go, and says whether it was cancelled first.
@MainActor
private final class Hold {
    private(set) var isCancelled = false
    private var isHeld = false
    private var isOpen = false

    func isAnswered() async -> Bool {
        isHeld = true
        while !isOpen {
            do {
                try await Task.sleep(for: .milliseconds(2))
            } catch {
                isCancelled = true
                return false
            }
        }
        return true
    }

    func untilHeld() async {
        while !isHeld {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func open() {
        isOpen = true
    }
}

/// The translation port's sources (ADR-0094), in memory.
final class TranslationPortStub: NativeCallTranslationPortProtocol {
    var catalog: [SpiralCatalogLanguage]? = [.init(code: "en", displayName: "English"),
                                                    .init(code: "uk", displayName: "Ukrainian"),
                                                    .init(code: "zh-Hans", displayName: "Chinese (Simplified)")]
    var tool: Result<NativeCallTranslationTool?, NativeCallTranslationPortError> = .success(nil)
    /// When set, a store fails part way and leaves the room's tool as this.
    var storeFailsLeaving: Result<NativeCallTranslationTool?, NativeCallTranslationPortError>?
    private(set) var published: [String] = []
    private(set) var stored: [NativeCallTranslationTool] = []

    func languages() async -> [SpiralCatalogLanguage]? {
        catalog
    }

    func publishMyLanguage(_ language: String, roomID: String) async -> Bool {
        published.append(language)
        return true
    }

    func tool(roomID: String) async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError> {
        tool
    }

    func setTool(_ tool: NativeCallTranslationTool, isLanguage: Bool, roomID: String) async -> NativeCallTranslationToolWrite {
        stored.append(tool)
        if let storeFailsLeaving {
            self.tool = storeFailsLeaving
            return .failed
        }
        self.tool = .success(tool.isEnabled ? tool : nil)
        return .stored(blocked: nil)
    }
}
