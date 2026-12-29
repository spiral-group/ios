//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

#if DEBUG || SPIRAL_STAGING

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0083, question 401; Brief 0085, question 403): the lab's mocked platform changes its state the
// way the sheet and the call's translation expect.

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NativeCallAssistantsLabBackendTests {
    private typealias Backend = NativeCallAssistantsLabBackend

    @Test
    func anAddedAssistantJoinsTheRosterWithItsDocument() async throws {
        let backend = makeBackend(.onePerson)

        let sessionID = try await backend.attachVoiceAgent(agentID: Backend.agentID, params: listening).value("session_id")
        #expect(try await backend.voiceSessionProgress(sessionID: sessionID).value("state") == "pending_join")
        #expect(backend.roster.participants.contains { $0.userID == Backend.myAgent } == false)

        await waitUntil { backend.ownSession?.phase == .active }
        #expect(try await backend.voiceSessionProgress(sessionID: sessionID).value("state") == "active")
        #expect(backend.roster.participants.contains { $0.userID == Backend.myAgent })
        #expect(backend.roster.agents.roster.document(of: Backend.myAgent)?.isSummaryArmed == true)
    }

    /// ADR-0094 D2/D3: your `for_language` intent claims only the lanes nobody else airs; with all of them taken it
    /// stands by, and the document says so (v6, read by the app's parser).
    @Test
    func yourIntentClaimsWhatIsFreeOrStandsBy() async throws {
        let backend = makeBackend(.group)
        backend.syncDuration = .milliseconds(10)
        let sessionID = try await activeSession(backend)

        #expect(await backend.setVoiceTranslation(sessionID: sessionID, params: .forLanguage(language: "uk"), revision: 0).status == 200)
        await waitUntil { backend.roster.agents.roster.document(of: Backend.myAgent)?.translation.isActive == true }
        // Mira speaks English and Alex German; Bohdan speaks Ukrainian, so he isn't translated into it.
        #expect(backend.roster.agents.roster.document(of: Backend.myAgent)?.translation.lanes.map(\.speaker).sorted() == [Backend.alex, Backend.mira])

        backend.startOwnStandby()
        let standby = try await backend.voiceSessionControls(sessionID: backend.ownSession?.id ?? "").object("effective")
        #expect(standby["standby"] as? Bool == true)
        #expect(backend.roster.agents.roster.document(of: Backend.myAgent)?.translation.isStandby == true)
    }

    /// A.2: the pocket interpreter only in the owner's chat, `for_language` only between people; a paused category
    /// refuses an enabling write and changes nothing; a 503 answers once.
    @Test
    func enablingWritesAreRefusedTheContractsWay() async throws {
        let backend = makeBackend(.group)
        let sessionID = try await activeSession(backend)

        let interpreter = await backend.setVoiceTranslation(sessionID: sessionID, params: .pocket(pair: ["uk", "en"]), revision: 0)
        #expect(interpreter.status == 422)
        #expect(try interpreter.value("type") == "/errors/translation-intent-unavailable")
        #expect(try interpreter.value("room_kind") == "group")

        backend.nextFailure = .serviceUnavailable
        #expect(await backend.setVoiceTranslation(sessionID: sessionID, params: .forLanguage(language: "uk"), revision: 0).status == 503)
        #expect(await backend.setVoiceTranslation(sessionID: sessionID, params: .forLanguage(language: "uk"), revision: 0).status == 200)

        backend.exhaustOwnLimit()
        let revision = backend.ownSession?.overrideRevision ?? 0
        let paused = await backend.setVoiceTranslation(sessionID: sessionID, params: .forLanguage(language: "uk"), revision: revision)
        #expect(paused.status == 422)
        #expect(try paused.value("reason") == "translation_paused")
        #expect(backend.ownSession?.stopped == .translationPaused)
    }

    /// Scenarios 3 and 4.1, D6: Bohdan's assistant translates Mira into Ukrainian; it stops on its owner leaving and,
    /// with nothing else to do, leaves with that reason.
    @Test
    func someoneElsesLaneStartsAndStopsWithItsReason() async {
        let backend = makeBackend(.group)
        #expect(backend.membershipLanguages == [Backend.mira: "en", Backend.alex: "de", Backend.bohdan: "uk"])

        backend.startForeignTranslation()
        let translation = backend.roster.agents.roster.document(of: Backend.bohdanAgent)?.translation
        #expect(translation?.lanes == [SpiralTranslationLane(speaker: Backend.mira, language: "uk")])
        #expect(translation?.owner == Backend.bohdan)

        backend.stopForeignTranslation(reason: .ownerLeft)
        #expect(backend.roster.agents.roster.document(of: Backend.bohdanAgent)?.leavingReason == .ownerLeft)
        await waitUntil { backend.roster.agents.roster.document(of: Backend.bohdanAgent) == nil }
        #expect(backend.roster.agents.roster.document(of: Backend.bohdanAgent) == nil)
    }

    /// One that records stays, its translation stopped.
    @Test
    func aRecordingAssistantStaysWithItsTranslationStopped() {
        let backend = makeBackend(.personWithAssistant)
        backend.startForeignTranslation()

        backend.stopForeignTranslation(reason: .ownerLeft)

        let translation = backend.roster.agents.roster.document(of: Backend.johnAgent)?.translation
        #expect(translation?.stoppedReason == .ownerLeft)
        #expect(translation?.lanes.isEmpty == true)
        #expect(backend.roster.agents.roster.document(of: Backend.johnAgent)?.isRecording == true)
    }

    /// Scenario 9.4: an assistant called while the call rings joins once someone answers.
    @Test
    func anAssistantCalledWhileItRingsComesOnTheAnswer() async throws {
        let backend = makeBackend(.onePerson)
        backend.setRinging(true)

        _ = await backend.attachVoiceAgent(agentID: Backend.agentID, params: listening)
        try await Task.sleep(for: .milliseconds(50))
        #expect(backend.ownSession?.phase == .joining)

        backend.setRinging(false)
        await waitUntil { backend.ownSession?.phase == .active }
        #expect(backend.ownSession?.phase == .active)
    }

    /// Scenario 5: the chat's tool is stored and published, and so is "my language".
    @Test
    func theToolAndMyLanguageAreStored() async throws {
        let backend = makeBackend(.onePerson)
        let tool = NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: true)

        #expect(await backend.setTool(tool, isLanguage: false, roomID: Backend.roomID) == .stored(blocked: nil))
        #expect(await backend.publishMyLanguage("uk", roomID: Backend.roomID))

        #expect(try await backend.tool(roomID: Backend.roomID).get() == tool)
        #expect(await backend.roster.languages[Backend.me] == "uk")
    }

    @Test
    func theWeeklyLimitOnAnAddEndsTheJoinAndStaysForTheNextCheck() async throws {
        let backend = makeBackend(.onePerson)
        backend.nextFailure = .weeklyLimit

        let sessionID = try await backend.attachVoiceAgent(agentID: Backend.agentID, params: listening).value("session_id")
        #expect(backend.nextFailure == .none, "the failure answers one action")

        await waitUntil { backend.ownSession == nil }
        #expect(try await backend.voiceSessionProgress(sessionID: sessionID).value("end_reason") == "budget_reached")
        #expect(try await backend.voiceJoinCheck(agentID: Backend.agentID).value("reason") == "budget_reached")
        #expect(try await backend.fetchAgentUsage(agentID: Backend.agentID).get().current.limitReached)
        #expect(await backend.answer(to: .listSessions).body == #"{"items":[]}"#)
    }

    @Test
    func aStaleRevisionConflictsAndStoppingARecordingKeepsIt() async throws {
        let backend = makeBackend(.onePerson)
        let sessionID = try await activeSession(backend, params: .init(translation: nil, recording: true, summary: false, conversation: false))

        #expect(await backend.setVoiceSwitch(sessionID: sessionID, control: .recording, enabled: false, revision: 7).status == 409)

        let stopped = try await backend.setVoiceSwitch(sessionID: sessionID, control: .recording, enabled: false, revision: 1).object("controls")
        let artifacts = try #require(stopped["call_artifacts"] as? [String: Any])
        #expect(artifacts["recording_enabled"] as? Bool == true)
        #expect(artifacts["recording_stopped"] as? Bool == true)
        #expect(artifacts["recording_delivery"] as? String == "delivered")
        #expect(backend.ownSession?.recording.revision == 2)
        #expect(backend.roster.agents.roster.document(of: Backend.myAgent)?.isRecording == false)
    }

    @Test
    func aRemovedAssistantLeavesThroughEnding() async throws {
        let backend = makeBackend(.onePerson)
        let sessionID = try await activeSession(backend)

        #expect(await backend.endVoiceSession(sessionID: sessionID).status == 204)
        #expect(await backend.answer(to: .listSessions).body.contains(#""state":"ending""#))
        #expect(backend.roster.agents.roster.document(of: Backend.myAgent)?.lifecycle == .leaving)

        await waitUntil { backend.ownSession == nil }
        #expect(try await backend.voiceSessionProgress(sessionID: sessionID).value("end_reason") == "manual")
        #expect(backend.roster.participants.contains { $0.userID == Backend.myAgent } == false)
    }

    @Test
    func onlyAModeratorRemovesSomeoneElsesAssistant() async {
        let member = makeBackend(.personWithAssistant, role: .member)
        #expect(await member.kick(Backend.johnAgent) == false)
        #expect(member.foreignAssistants.count == 1)

        let moderator = makeBackend(.personWithAssistant, role: .moderator)
        #expect(await moderator.kick(Backend.johnAgent))
        #expect(moderator.foreignAssistants.isEmpty)
        #expect(moderator.roster.agents.roster.document(of: Backend.johnAgent) == nil)
    }

    @Test
    func aNetworkErrorAnswersOneActionOnly() async {
        let backend = makeBackend(.onePerson)
        backend.nextFailure = .network

        #expect(await backend.attachVoiceAgent(agentID: Backend.agentID, params: listening).status == 0)
        #expect(await backend.attachVoiceAgent(agentID: Backend.agentID, params: listening).status == 202)
    }

    @Test
    func aPausedAssistantIsRefusedUntilResumed() async throws {
        let backend = Backend(cast: .onePerson, role: .moderator, latency: .none, isPaused: true)
        #expect(try await backend.voiceJoinCheck(agentID: Backend.agentID).value("reason") == "paused")

        var patch = AgentEditPatch()
        patch.paused = false
        _ = try await backend.editAgent(agentID: Backend.agentID, patch: patch).get()

        #expect(try await backend.voiceJoinCheck(agentID: Backend.agentID).value("reason") == "ok")
        #expect(try await backend.listMyPersonalAgents().get().agents.first?.lifecycleState == "active")
    }

    // MARK: - Helpers

    private let listening = SpiralAttachParams(translation: nil, recording: false, summary: true, conversation: false)

    private func makeBackend(_ cast: Backend.Cast, role: Backend.Role = .moderator) -> Backend {
        Backend(cast: cast, role: role, latency: .none, joinDuration: .milliseconds(10), leaveDuration: .milliseconds(10))
    }

    private func activeSession(_ backend: Backend, params: SpiralAttachParams? = nil) async throws -> String {
        let sessionID = try await backend.attachVoiceAgent(agentID: Backend.agentID, params: params ?? listening).value("session_id")
        await waitUntil { backend.ownSession?.phase == .active }
        return sessionID
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private extension PlatformAnswer {
    func object(_ key: String) throws -> [String: Any] {
        try #require(json()[key] as? [String: Any])
    }

    func value(_ key: String) throws -> String {
        try #require(json()[key] as? String)
    }

    private func json() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
    }
}

#endif
