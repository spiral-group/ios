//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0063 closeout): pins for THE agent register every
// call surface reads. Two halves — the ladder that picks the block's event
// (Phase 1 of the call UI plan, moved here unchanged) and the rules that
// make the "REST read as a live fact" bug class impossible: live facts
// come from the roster + document only, REST is control only, and the one
// bridge between them is the owner's time-bounded optimism.

struct NativeCallAgentPresentationTests {
    private let agentMxid = "@assistant-alice:spiral.md"
    private let secondAgentMxid = "@assistant-bob:spiral.md"

    private func agent(_ mxid: String) -> NativeCallParticipant {
        NativeCallParticipant(id: "\(mxid):AGENT",
                              userID: mxid,
                              role: .agent,
                              mediaState: .connected,
                              isSpeaking: false,
                              isAudioEnabled: true,
                              isLocal: false)
    }

    private func session(_ mxid: String,
                         isEnding: Bool = false,
                         recording: Bool = false,
                         recordingDelivery: String? = nil,
                         summary: Bool = false,
                         languages: [String] = [],
                         isTranslationPaused: Bool = false,
                         isTalkAvailable: Bool = false) -> NativeAgentCenterFixture.Session {
        var session = NativeCallScreen_Previews.session("session-\(mxid)", of: mxid, isRecording: recording)
        session.state = isEnding ? "ending" : "active"
        session.recording.delivery = recordingDelivery
        session.summary.isEnabled = summary
        session.isTalkAvailable = isTalkAvailable
        if let language = languages.first {
            session.translation = NativeAgentCenterFixture.Session.translation(into: language, isPaused: isTranslationPaused)
        }
        return session
    }

    private func derive(agents: [NativeCallParticipant],
                        documents: [String: SpiralAgentState] = [:],
                        speaking: Set<String> = [],
                        sessions: [NativeAgentCenterFixture.Session] = [],
                        writes: [String: SpiralAgentOverrides] = [:],
                        falteredAgents: Set<String> = [],
                        profiles: [String: NativeCallMemberProfile] = [:],
                        candidates: [SpiralAgentCenterOwnAgent] = [],
                        ownUserID: String? = nil,
                        ownAgentMxids: [String] = []) -> NativeCallAgentPresentation {
        let fixture = NativeAgentCenterFixture()
        fixture.sessions = sessions
        fixture.ownAgents = candidates + ownAgentMxids.map { .init(id: $0, mxid: $0, displayName: "", avatarMxc: nil, lifecycleState: "active") }
        fixture.load()
        var rest = fixture.snapshot()
        rest.overrides = writes
        return NativeCallAgentPresentation.derive(live: .init(callAgents: .make(participants: agents, documents: documents, speaking: speaking),
                                                              falteredAgents: falteredAgents,
                                                              memberProfiles: profiles,
                                                              ownUserID: ownUserID),
                                                  rest: rest)
    }

    /// Question 395: the owner's session goes on with translation paused by its cap; the call line says so, and only
    /// for the owner's own session.
    @Test
    func aPausedTranslationGivesTheOwnersLine() {
        let own = session(agentMxid, summary: true, languages: ["uk"], isTranslationPaused: true)
        #expect(derive(agents: [agent(agentMxid)], sessions: [own]).limitStop == .categoryPaused(category: "call_translation", untilEpochMs: nil))
        #expect(derive(agents: [agent(secondAgentMxid)], sessions: []).limitStop == nil)
    }

    /// The owner's writes still standing in for the document, as Rust answers them (`SpiralAgentCenter.overrides`).
    private func write(languages: [String]? = nil, recording: Bool? = nil, summary: Bool? = nil, conversation: Bool? = nil,
                       isLeaving: Bool = false) -> SpiralAgentOverrides {
        .init(languages: languages, recording: recording, summary: summary, conversation: conversation, isLeaving: isLeaving)
    }

    // MARK: - Presence (the roster is the only membership source)

    @Test
    func noAgentInTheRosterMeansNoAgentAndNoBlock() {
        let presentation = derive(agents: [], sessions: [session(agentMxid, recording: true)])

        #expect(presentation.agents.isEmpty)
        // REST's session is control only: it can join, it cannot BE.
        #expect(presentation.joining.map(\.agentMxid) == [agentMxid])
    }

    /// Attach accepted, agent not in the roster yet: a joining card, never a
    /// "Ready" agent with controls that would race the attach.
    @Test
    func aRestSessionWhoseAgentHasNotArrivedIsJoining() {
        let presentation = derive(agents: [agent(secondAgentMxid)],
                                  sessions: [session(agentMxid), session(secondAgentMxid)])

        #expect(presentation.agents.map(\.mxid) == [secondAgentMxid])
        #expect(presentation.joining.map(\.agentMxid) == [agentMxid])
    }

    /// Decision 182 — the agent is in the call but its runtime holds the
    /// gate (too few people): the block says it waits for people, and it
    /// does not claim to record. A live gate, or none in the document, reads
    /// as before.
    @Test
    func anAgentWhoseRuntimeWaitsForPeopleSaysSo() {
        let waiting = derive(agents: [agent(agentMxid)],
                             documents: [agentMxid: .make(recording: false, callGate: .waiting)])
        #expect(waiting.agents.first?.shown.event == .idle(role: .waitingForPeople, languages: []))
        #expect(waiting.agents.first?.shown.isRecording == false)

        for gate in [SpiralAgentCallGate.live, nil] {
            let other = derive(agents: [agent(agentMxid)],
                               documents: [agentMxid: .make(recording: true, callGate: gate)])
            #expect(other.agents.first?.shown.event == .idle(role: .recording, languages: []), "\(String(describing: gate))")
        }
    }

    /// Ending ∧ absent: the agent left the media, but the platform still
    /// tears the session down, so it can't be added again yet. Walk F6: it
    /// showed as nothing at all — "No agent has joined" next to "You have no
    /// agents available". It is "Removing…", never an agent card or "Joining…";
    /// the controller re-reads until the session is gone.
    @Test
    func anEndingSessionWhoseAgentLeftTheRosterIsBeingRemoved() {
        let presentation = derive(agents: [], sessions: [session(agentMxid, isEnding: true)])

        #expect(presentation.agents.isEmpty)
        #expect(presentation.joining.isEmpty)
        #expect(presentation.removing.map(\.agentMxid) == [agentMxid])
        #expect(presentation.removing.first?.isEndRequested == true)
    }

    /// REST's `ending` is a CONTROL fact (Remove goes inert), never
    /// presence: REST answering `ending` while the roster still listed the
    /// agent was the eternal "Leaving…". Presence comes from the document
    /// and the owner's bounded write.
    @Test
    func restEndingAloneIsNotLeaving() {
        let presentation = derive(agents: [agent(agentMxid)], sessions: [session(agentMxid, isEnding: true)])

        #expect(presentation.agents.first?.shown.presence == .present)
        #expect(presentation.agents.first?.control?.isEndRequested == true)
    }

    /// v3: the document says leaving before the participant disconnects —
    /// every device sees it, no REST involved.
    @Test
    func theDocumentsLifecycleMakesTheAgentLeavingOnEveryDevice() {
        let presentation = derive(agents: [agent(agentMxid)],
                                  documents: [agentMxid: .make(languages: ["en"], lifecycle: .leaving)])

        #expect(presentation.agents.first?.shown.presence == .leaving)
        #expect(presentation.agents.first?.control == nil)
    }

    // MARK: - Own vs foreign (REST decides control, never presence)

    @Test
    func controlSplitsOwnFromForeignWithoutAffectingTheRoster() {
        let presentation = derive(agents: [agent(agentMxid), agent(secondAgentMxid)],
                                  sessions: [session(agentMxid)])

        #expect(presentation.ownAgents.map(\.mxid) == [agentMxid])
        #expect(presentation.foreignAgents.map(\.mxid) == [secondAgentMxid])
        #expect(presentation.foreignAgents.first?.control == nil)
    }

    /// Audit F7 — the person's own agents list says "mine": a late or failed session read never draws one's own
    /// assistant as someone else's, and the pill keeps "Your assistant".
    @Test
    func ownAgentsComeFromTheOwnAgentsListNotTheSessionRead() {
        let presentation = derive(agents: [agent(secondAgentMxid), agent(agentMxid)], ownAgentMxids: [agentMxid])

        #expect(presentation.ownAgents.map(\.mxid) == [agentMxid])
        #expect(presentation.ownAgents.first?.control == nil)
        #expect(presentation.foreignAgents.map(\.mxid) == [secondAgentMxid])
        #expect(presentation.ownAgents.map { NativeCallAgentBlockState($0, among: presentation.agents).isOwn } == [true])
    }

    /// Critique item 1 — "You hear" only while a translation covers someone other than you.
    @Test
    func youHearOnlyWhenSomeoneElseIsTranslated() {
        let me = "@me:spiral.md"
        let other = "@mira:spiral.md"
        let onlyMe = derive(agents: [agent(agentMxid)],
                            documents: [agentMxid: .make(languages: ["en"], speakers: [me])])
        #expect(!onlyMe.translatesSomeone(otherThan: me, among: [me, other]))

        let everyone = derive(agents: [agent(agentMxid)], documents: [agentMxid: .make(languages: ["en"], speakers: [me, other])])
        #expect(everyone.translatesSomeone(otherThan: me, among: [me, other]))
        #expect(!everyone.translatesSomeone(otherThan: me, among: [me]))
    }

    // MARK: - Live facts come from the document only

    /// The recorder's own REST session must NOT read as a recording by itself: that
    /// is what made the owner's phone say "Recording" while the peer's said
    /// "Ready" (2026-09-02). Only the document — or a fresh owner write.
    @Test
    func restRecordingAloneIsNotARecording() {
        let presentation = derive(agents: [agent(agentMxid)], sessions: [session(agentMxid, recording: true)])

        #expect(presentation.agents.first?.shown.isRecording == false)
        #expect(presentation.agents.first?.live.isRecording == false)
        #expect(presentation.agents.first?.shown.event == .idle(role: nil, languages: []))
    }

    @Test
    func theDocumentsRecordingClaimShowsOnEveryDevice() {
        let presentation = derive(agents: [agent(agentMxid)], documents: [agentMxid: .make(recording: true)])

        #expect(presentation.agents.first?.shown.isRecording == true)
        #expect(presentation.agents.first?.shown.event == .idle(role: .recording, languages: []))
    }

    /// Brief 0080 — "the assistant talks" is a disclosure: it comes from
    /// the document, so every device shows it, the owner's or not.
    @Test
    func theDocumentsConversationTellsEveryDeviceTheAgentTalks() {
        let foreign = derive(agents: [agent(agentMxid)], documents: [agentMxid: .make(conversation: true)])
        #expect(foreign.agents.first?.control == nil)
        #expect(foreign.agents.first?.live.isConversationActive == true)
        #expect(foreign.agents.first?.shown.isConversationActive == true)
        #expect(foreign.agents.first?.shown.event == .idle(role: .conversation, languages: []))

        let silent = derive(agents: [agent(agentMxid)], documents: [agentMxid: .make(recording: true)])
        #expect(silent.agents.first?.shown.isConversationActive == false)
    }

    // MARK: - The bridge: owner optimism, time-bounded

    @Test
    func anUnexpiredOwnerWriteOverridesTheDocument() {
        let presentation = derive(agents: [agent(agentMxid)],
                                  sessions: [session(agentMxid, recording: true)],
                                  writes: [agentMxid: write(recording: true)])

        #expect(presentation.agents.first?.shown.isRecording == true)
        #expect(presentation.agents.first?.live.isRecording == false)
    }

    @Test
    func aTranslationWriteBridgesTheLanguagesUntilTheDocumentAgrees() {
        let optimistic = derive(agents: [agent(agentMxid)],
                                sessions: [session(agentMxid, languages: ["uk"])],
                                writes: [agentMxid: write(languages: ["uk"])])
        #expect(optimistic.agents.first?.shown.languages == ["uk"])
        #expect(optimistic.agents.first?.shown.event == .idle(role: nil, languages: ["uk"]))

        // Disable: the write says "empty", which beats a stale document.
        let disabled = derive(agents: [agent(agentMxid)],
                              documents: [agentMxid: .make(languages: ["uk"])],
                              writes: [agentMxid: write(languages: [])])
        #expect(disabled.agents.first?.shown.languages == [])
        #expect(disabled.agents.first?.shown.isTranslating == false)
    }

    /// Brief 0080 — the owner's switch is bridged like any other until the
    /// document agrees; REST only says whether the switch is offered.
    @Test
    func aConversationWriteBridgesUntilTheDocumentAgrees() {
        let restOnly = derive(agents: [agent(agentMxid)], sessions: [session(agentMxid, isTalkAvailable: true)])
        #expect(restOnly.agents.first?.shown.isConversationActive == false)
        #expect(restOnly.agents.first?.control?.conversation.isAvailable == true)

        let optimistic = derive(agents: [agent(agentMxid)],
                                sessions: [session(agentMxid, isTalkAvailable: true)],
                                writes: [agentMxid: write(conversation: true)])
        #expect(optimistic.agents.first?.live.isConversationActive == false)
        #expect(optimistic.agents.first?.shown.isConversationActive == true)
        #expect(optimistic.agents.first?.shown.event == .idle(role: .conversation, languages: []))

        // Silencing: the write says "silent", which beats a stale document.
        let silenced = derive(agents: [agent(agentMxid)],
                              documents: [agentMxid: .make(conversation: true)],
                              writes: [agentMxid: write(conversation: false)])
        #expect(silenced.agents.first?.shown.isConversationActive == false)

    }

    @Test
    func aLeavingWriteMakesTheAgentLeavingBeforeRestOrTheDocumentSaySo() {
        let presentation = derive(agents: [agent(agentMxid)],
                                  sessions: [session(agentMxid)],
                                  writes: [agentMxid: write(isLeaving: true)])

        #expect(presentation.agents.first?.shown.presence == .leaving)
    }

    /// Summary has a document form (v3). The owner's REST flag is control:
    /// alone it names nothing; the owner's fresh write bridges.
    @Test
    func summaryComesFromTheDocumentOrTheOwnersWriteNeverFromRestAlone() {
        let fromDocument = derive(agents: [agent(agentMxid)], documents: [agentMxid: .make(summaryArmed: true)])
        #expect(fromDocument.agents.first?.shown.event == .idle(role: .summary, languages: []))
        #expect(fromDocument.agents.first?.shown.isSummaryArmed == true)

        let fromRest = derive(agents: [agent(agentMxid)], sessions: [session(agentMxid, summary: true)])
        #expect(fromRest.agents.first?.shown.event == .idle(role: nil, languages: []))
        #expect(fromRest.agents.first?.shown.isSummaryArmed == false)

        let fromWrite = derive(agents: [agent(agentMxid)],
                               sessions: [session(agentMxid, summary: true)],
                               writes: [agentMxid: write(summary: true)])
        #expect(fromWrite.agents.first?.shown.event == .idle(role: .summary, languages: []))
    }

    /// Only the agent whose lane faltered says so — the other agent's
    /// translation is still playing (Brief 0066 rev. 2, per-agent falter).
    @Test
    func aFalteredTranslationShowsOriginalOnItsOwnAgentOnly() {
        let presentation = derive(agents: [agent(agentMxid), agent(secondAgentMxid)],
                                  documents: [agentMxid: .make(languages: ["en"]), secondAgentMxid: .make(languages: ["de"])],
                                  falteredAgents: [agentMxid])

        #expect(presentation.agents.first { $0.mxid == agentMxid }?.shown.event == .original)
        #expect(presentation.agents.first { $0.mxid == secondAgentMxid }?.shown.event != .original)
    }

    @Test
    func theBlockProjectsItsAgent() throws {
        let presentation = derive(agents: [agent(agentMxid), agent(secondAgentMxid)],
                                  documents: [agentMxid: .make(recording: true)],
                                  profiles: [agentMxid: .init(displayName: "Alice's Assistant")])
        let block = try NativeCallAgentBlockState(#require(presentation.agents.first), among: presentation.agents)

        #expect(block.name == "Alice's Assistant")
        #expect(block.agentUserID == agentMxid)
        #expect(block.event == .idle(role: .recording, languages: []))
        #expect(block.otherAgentUserIDs == [secondAgentMxid], "the second sits stacked behind, no ordinal")
        #expect(!block.isOwn, "no session this device controls")
    }

    // MARK: - Names and the panel

    @Test
    func theNameIsProfileThenCandidateThenTheMxidRule() {
        let profile = derive(agents: [agent(agentMxid)],
                             profiles: [agentMxid: .init(displayName: "Marta's Assistant")],
                             candidates: [.init(id: "a", mxid: agentMxid, displayName: "Assistant", avatarMxc: nil, lifecycleState: "active")])
        #expect(profile.agents.first?.displayName == "Marta's Assistant")

        let candidate = derive(agents: [agent(agentMxid)],
                               candidates: [.init(id: "a", mxid: agentMxid, displayName: "Assistant", avatarMxc: nil, lifecycleState: "active")])
        #expect(candidate.agents.first?.displayName == "Assistant")

        #expect(derive(agents: [agent(agentMxid)]).agents.first?.displayName == "Assistant Alice")
    }

    @Test
    func attachedCandidatesAreNotOfferedAgain() {
        let presentation = derive(agents: [agent(agentMxid)],
                                  sessions: [session(agentMxid)],
                                  candidates: [.init(id: "a", mxid: agentMxid, displayName: "A", avatarMxc: nil, lifecycleState: "active"),
                                               .init(id: "b", mxid: secondAgentMxid, displayName: "B", avatarMxc: nil, lifecycleState: "active")])

        #expect(presentation.panel.candidates.map(\.mxid) == [secondAgentMxid])
    }

    @Test
    func controlLookupCoversPresentAndJoiningSessions() {
        let presentation = derive(agents: [agent(agentMxid)],
                                  sessions: [session(agentMxid), session(secondAgentMxid)])

        #expect(presentation.control(sessionID: "session-\(agentMxid)")?.agentMxid == agentMxid)
        #expect(presentation.control(sessionID: "session-\(secondAgentMxid)")?.agentMxid == secondAgentMxid)
        #expect(presentation.control(sessionID: "nope") == nil)
    }
}
