//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0063, native call UI Phase 1): the view state's
// derived accessors — G1 (agents are not participants) and G4 (humans and
// agents counted separately). REC (G2) is Rust's: `NativeCallScreenViewModelTests`.

struct NativeCallScreenViewStateTests {
    private let agentMxid = "@assistant-alice:spiral.md"

    @Test
    func theCallBarSaysMutedOnlyWhileTheCallIsLive() {
        var state = NativeCallScreenViewState(roomName: "Bohdan")
        state.isMicrophoneEnabled = false
        for live in [NativeCallScreenState.connecting, .ringing, .connected, .onHold, .reconnecting] {
            state.callState = live
            #expect(state.isMutedInALiveCall, "\(live)")
        }
        state.callState = .ended(status: "Call ended")
        #expect(!state.isMutedInALiveCall)
        state.callState = .connected
        state.isMicrophoneEnabled = true
        #expect(!state.isMutedInALiveCall)
    }

    private func participant(_ userID: String, role: NativeCallParticipant.Role) -> NativeCallParticipant {
        NativeCallParticipant(id: "\(userID):DEVICE",
                              userID: userID,
                              role: role,
                              mediaState: .connected,
                              isSpeaking: false,
                              isAudioEnabled: true,
                              isLocal: false)
    }

    private func state(participants: [NativeCallParticipant],
                       sessions: [NativeAgentCenterFixture.Session] = [],
                       claimed: [String: [String]] = [:],
                       speaking: Set<String> = []) -> NativeCallScreenViewState {
        var state = NativeCallScreenViewState(roomName: "Localization sync")
        state.callState = .connected
        state.participants = participants
        state.setAgents(claimed.mapValues { SpiralAgentState.make(languages: $0) }, speaking: speaking)
        state.agentCenter = NativeCallScreen_Previews.agentCenter(ofSessions: sessions)
        return state
    }

    private func session(recording: Bool) -> NativeAgentCenterFixture.Session {
        NativeCallScreen_Previews.session("session-1", of: agentMxid, isRecording: recording)
    }

    // MARK: - The assistant's own page (question 383)

    /// The page is for a call with one's own assistant and nobody else: from the ring, before anyone has joined, and
    /// back to the call's usual layout the moment a person joins, so their face and camera show.
    @Test
    func theAssistantsPageIsOnlyForACallWithNobodyElse() {
        let me = NativeCallParticipant(id: "@alice:spiral.md:ALICE", userID: "@alice:spiral.md", role: .human,
                                       mediaState: .connected, isSpeaking: false, isAudioEnabled: true, isLocal: true)
        let assistant = participant(agentMxid, role: .agent)
        let bob = participant("@bob:spiral.md", role: .human)

        var ringing = state(participants: [])
        ringing.scope = .assistant
        ringing.party = .init(agents: [agentMxid], areOwn: true)
        #expect(ringing.isAssistantPage, "from the ring: no jump when the assistant joins")

        var alone = state(participants: [me, assistant])
        alone.scope = .assistant
        alone.party = .init(agents: [agentMxid], areOwn: true)
        #expect(alone.isAssistantPage)

        var joined = state(participants: [me, assistant, bob])
        joined.scope = .assistant
        joined.party = .init(agents: [agentMxid], areOwn: true)
        #expect(!joined.isAssistantPage, "a person joined: the usual layout, their camera shows")

        #expect(joined.stagePeer?.userID == "@bob:spiral.md", "once the page ends, the person takes the stage")

        // Somebody else's agent (1.0.5): the ordinary call from the first frame, the agent on its stage.
        var foreign = state(participants: [])
        foreign.scope = .assistant
        foreign.party = .init(agents: [agentMxid])
        #expect(!foreign.isAssistantPage)
        foreign.participants = [me, assistant]
        #expect(!foreign.isAssistantPage)
        #expect(foreign.stagePeer?.userID == agentMxid)

        var direct = state(participants: [me, bob])
        direct.scope = .direct
        #expect(!direct.isAssistantPage)

        var group = state(participants: [me, assistant])
        group.scope = .group
        #expect(!group.isAssistantPage)

        #expect(alone.stagePeer?.userID == agentMxid, "the page centres on the assistant")
    }

    /// Question 400: the assistant's page takes its colour as the avatar shows it, from the ring (the DM's one hero) to
    /// the call (the agent); a person's call, a group and the page once a person joined keep their own field.
    @Test
    func theAssistantsPageTakesTheAssistantsColour() {
        let me = NativeCallParticipant(id: "@alice:spiral.md:ALICE", userID: "@alice:spiral.md", role: .human,
                                       mediaState: .connected, isSpeaking: false, isAudioEnabled: true, isLocal: true)
        let assistant = participant(agentMxid, role: .agent)
        let bob = participant("@bob:spiral.md", role: .human)

        var ringing = state(participants: [])
        ringing.scope = .assistant
        ringing.party = .init(agents: [agentMxid], areOwn: true)
        ringing.roomAvatar = .heroes([UserProfile(userID: agentMxid)])
        #expect(ringing.backdropContentID == agentMxid)
        #expect(NativeCallBackdrop.Fill(contentID: ringing.backdropContentID) == .agent(id: agentMxid))

        var alone = state(participants: [me, assistant])
        alone.scope = .assistant
        alone.party = .init(agents: [agentMxid], areOwn: true)
        #expect(alone.backdropContentID == agentMxid)

        var joined = state(participants: [me, assistant, bob])
        joined.scope = .assistant
        joined.party = .init(agents: [agentMxid], areOwn: true)
        joined.roomAvatar = .heroes([UserProfile(userID: agentMxid)])
        #expect(joined.backdropContentID == nil)

        var direct = state(participants: [me, bob])
        direct.scope = .direct
        direct.roomAvatar = .heroes([UserProfile(userID: "@bob:spiral.md")])
        #expect(direct.backdropContentID == nil)

        var group = state(participants: [me, assistant])
        group.scope = .group
        #expect(group.backdropContentID == nil)
    }

    // MARK: - Who is on the 1:1 stage (decision 342)

    private func tile(_ userID: String,
                      isLocal: Bool = false,
                      hasPicture: Bool = false,
                      mediaState: NativeCallParticipant.MediaState = .connected,
                      isCameraEnabled: Bool = false,
                      isMuted: Bool = false,
                      isOnHold: Bool = false,
                      isReconnecting: Bool = false) -> NativeCallVideoTile {
        var person = NativeCallParticipant(id: "\(userID):DEVICE",
                                           userID: userID,
                                           role: .human,
                                           mediaState: mediaState,
                                           isSpeaking: false,
                                           isAudioEnabled: !isMuted,
                                           isLocal: isLocal)
        person.isVideoEnabled = hasPicture || isCameraEnabled
        person.isOnHold = isOnHold
        person.isReconnecting = isReconnecting
        return NativeCallVideoTile(participant: person,
                                   source: hasPicture ? .init(identity: person.id, trackID: "", isLocal: isLocal) : nil)
    }

    @Test
    func aSettledPeerWithTheirCameraOffFillsTheStageWithOurVideoInTheCorner() {
        let local = tile("@alice:spiral.md", isLocal: true, hasPicture: true)
        let peer = tile("@bob:spiral.md")

        let stage = NativeCallVideoStage.tiles(remote: peer, local: local, isPeerSettled: true, isSelfVideoLarge: false)

        #expect(stage.large == peer)
        #expect(stage.small == local)
    }

    @Test
    func aPeerWithAPictureTakesTheStage() {
        let local = tile("@alice:spiral.md", isLocal: true, hasPicture: true)
        let peer = tile("@bob:spiral.md", hasPicture: true)

        let stage = NativeCallVideoStage.tiles(remote: peer, local: local, isPeerSettled: false, isSelfVideoLarge: false)

        #expect(stage.large == peer)
        #expect(stage.small == local)
    }

    @Test(arguments: [true, false])
    func theManualSwapPutsUsOnTheStage(peerHasPicture: Bool) {
        let local = tile("@alice:spiral.md", isLocal: true, hasPicture: true)
        let peer = tile("@bob:spiral.md", hasPicture: peerHasPicture)

        let stage = NativeCallVideoStage.tiles(remote: peer, local: local, isPeerSettled: true, isSelfVideoLarge: true)

        #expect(stage.large == local)
        #expect(stage.small == peer)
    }

    @Test
    func ourCameraKeepsTheStageUntilThePeerAnswers() {
        let local = tile("@alice:spiral.md", isLocal: true, hasPicture: true)

        let stage = NativeCallVideoStage.tiles(remote: nil, local: local, isPeerSettled: false, isSelfVideoLarge: false)

        #expect(stage.large == local)
        #expect(stage.small == nil)
    }

    @Test
    func ourCameraKeepsTheStageUntilThePeerSettles() {
        let local = tile("@alice:spiral.md", isLocal: true, hasPicture: true)
        let peer = tile("@bob:spiral.md")

        let stage = NativeCallVideoStage.tiles(remote: peer, local: local, isPeerSettled: false, isSelfVideoLarge: false)

        #expect(stage.large == local)
        #expect(stage.small == peer)
    }

    @Test
    func aCameraIsOffOnlyWhenThePeerIsConnectedWithNoCamera() {
        #expect(NativeCallVideoStage.isCameraOff(tile("@bob:spiral.md")))
        #expect(!NativeCallVideoStage.isCameraOff(tile("@bob:spiral.md", hasPicture: true)))
        #expect(!NativeCallVideoStage.isCameraOff(tile("@bob:spiral.md", mediaState: .connecting)))
        #expect(!NativeCallVideoStage.isCameraOff(tile("@bob:spiral.md", mediaState: .waitingForKeys)))
        #expect(!NativeCallVideoStage.isCameraOff(tile("@bob:spiral.md", isCameraEnabled: true)))
    }

    @Test
    func thePersonIsOnTheStageOnlyAsTheSettledPeerWithNoPicture() {
        let local = tile("@alice:spiral.md", isLocal: true, hasPicture: true)
        var state = NativeCallScreenViewState(roomName: "Bohdan")
        state.videoTiles = [tile("@bob:spiral.md"), local]

        #expect(!state.isPersonOnStage, "not settled: our camera has the stage")

        state.isPeerSettled = true
        #expect(state.isPersonOnStage)

        state.bindings.isSelfVideoLarge = true
        #expect(!state.isPersonOnStage, "swapped: our camera has the stage")

        state.bindings.isSelfVideoLarge = false
        state.videoTiles = [tile("@bob:spiral.md", hasPicture: true), local]
        #expect(!state.isPersonOnStage, "their picture has the stage")

        state.videoTiles = [local]
        #expect(!state.isPersonOnStage, "no peer")
    }

    // MARK: - The microphone mark (AGENT-PLATFORM (1.0.5))

    /// One rule for every mark and for VoiceOver: a microphone that is off is the person's own doing only once their media is
    /// here and they don't hold.
    @Test @MainActor
    func onlySomebodyReallyOnTheCallReadsAsMuted() {
        func isMuted(_ tile: NativeCallVideoTile) -> Bool {
            let spoken = NativeCallVideoTileView(tile: tile, renderer: nil, displayName: "Bohdan", cornerRadius: 0).accessibilityLabel
            #expect(spoken.contains(UntranslatedL10n.a11yNativeCallParticipantMuted) == tile.participant.isMuted, "VoiceOver says what the mark shows")
            #expect(tile.stageFacts.isMuted == tile.participant.isMuted)
            return tile.participant.isMuted
        }

        #expect(isMuted(tile("@bob:spiral.md", isMuted: true)))
        #expect(!isMuted(tile("@bob:spiral.md")), "speaking, or about to")
        #expect(!isMuted(tile("@bob:spiral.md", mediaState: .connecting, isMuted: true)), "no media yet")
        #expect(!isMuted(tile("@bob:spiral.md", mediaState: .waitingForKeys, isMuted: true)), "their key isn't here")
        #expect(!isMuted(tile("@bob:spiral.md", isMuted: true, isOnHold: true)), "on hold")
    }

    // MARK: - What the stage says of the person

    @Test @MainActor
    func theStageSaysNothingOfAPersonWithNothingToSay() {
        let facts = tile("@bob:spiral.md").stageFacts

        #expect(!facts.isMuted)
        #expect(facts.state == nil)
    }

    @Test @MainActor
    func theStageShowsAMutedPeer() {
        let facts = tile("@bob:spiral.md", isMuted: true).stageFacts

        #expect(facts.isMuted)
        #expect(facts.state == nil)
    }

    @Test @MainActor
    func theStageSaysOnHoldRatherThanMuted() {
        let facts = tile("@bob:spiral.md", isMuted: true, isOnHold: true).stageFacts

        #expect(!facts.isMuted)
        #expect(facts.state == UntranslatedL10n.screenNativeCallStatusOnHold)
    }

    @Test @MainActor
    func theStageSaysReconnectingOverALostLink() {
        let facts = tile("@bob:spiral.md", isMuted: true, isReconnecting: true).stageFacts

        #expect(facts.isMuted)
        #expect(facts.state == UntranslatedL10n.screenNativeCallParticipantReconnecting)
    }

    @Test(arguments: [NativeCallParticipant.MediaState.connecting, .waitingForKeys]) @MainActor
    func theStageSaysReconnectingWhenMediaDrops(mediaState: NativeCallParticipant.MediaState) {
        let facts = tile("@bob:spiral.md", mediaState: mediaState, isMuted: true).stageFacts

        #expect(!facts.isMuted, "with its media gone, a peer only reads as muted")
        #expect(facts.state == UntranslatedL10n.screenNativeCallParticipantReconnecting)
    }

    // MARK: - G1: agents are not participants

    /// The roster renders humans only. An agent is disclosed by the header
    /// count, the block and the sheet — never as a peer with a badge.
    @Test
    func agentsAreFilteredOutOfTheRenderedRoster() {
        let state = state(participants: [participant("@alice:spiral.md", role: .human),
                                         participant("@bob:spiral.md", role: .human),
                                         participant(agentMxid, role: .agent)])

        #expect(state.humanParticipants.map(\.userID) == ["@alice:spiral.md", "@bob:spiral.md"])
        #expect(state.agentParticipants.map(\.userID) == [agentMxid])
        #expect(!state.humanParticipants.contains { $0.role == .agent })
    }

    /// The block exists only when an agent is actually in the call.
    @Test
    func theBlockIsAbsentWithoutAnAgent() {
        let state = state(participants: [participant("@alice:spiral.md", role: .human),
                                         participant("@bob:spiral.md", role: .human)])

        #expect(state.agentBlock == nil)
    }

    @Test
    func theBlockAppearsWhenAnAgentJoins() {
        let state = state(participants: [participant("@alice:spiral.md", role: .human),
                                         participant(agentMxid, role: .agent)],
                          claimed: [agentMxid: ["en"]],
                          speaking: [agentMxid])

        #expect(state.agentBlock?.event == .airing(airing: .translation(languages: ["en"])))
    }

    @Test
    func theAgentBlockUsesTheMatrixProfileName() {
        var state = state(participants: [participant(agentMxid, role: .agent)])
        state.memberProfiles[agentMxid] = .init(displayName: "Marta's Assistant")

        #expect(state.agentBlock?.name == "Marta's Assistant")
    }

    /// Rust hears of a person who joined, by the roster, before it hears that the interpreter's pair is gone: else it drops
    /// a pair it still owes.
    @Test
    func aPersonIsToldByTheRosterAfterTheParticipants() {
        let bob = participant("@bob:spiral.md", role: .human)
        var state = state(participants: [participant(agentMxid, role: .agent)])
        #expect(!state.isRosterBehindThePeople, "nobody else")

        state.participants.append(bob)
        #expect(state.isRosterBehindThePeople)

        state.setAgents()
        #expect(!state.isRosterBehindThePeople)
    }

    /// One's own assistant leads the pill, whoever comes first in the roster: Rust is told whose are the person's.
    @Test
    func onesOwnAssistantLeadsThePill() {
        let foreign = "@assistant-aaron:spiral.md"
        var state = state(participants: [participant(foreign, role: .agent), participant(agentMxid, role: .agent)],
                          sessions: [session(recording: false)])
        state.setAgents()

        #expect(state.agents.agents.first?.mxid == foreign, "precondition")
        #expect(state.agentBlock?.agentUserID == agentMxid)
    }

    // MARK: - The minimized bar's wave

    /// The bar's wave lights for ANY sound — a human peer or an agent —
    /// not only an airing interpreter (operator request 2026-08-21).
    @Test
    func theBarWaveLightsForAnySpeaker() {
        var state = state(participants: [participant("@bob:spiral.md", role: .human)])
        #expect(!state.isAnyoneSpeaking)

        state.participants = [NativeCallParticipant(id: "@bob:spiral.md:BOB",
                                                    userID: "@bob:spiral.md",
                                                    role: .human,
                                                    mediaState: .connected,
                                                    isSpeaking: true,
                                                    isAudioEnabled: true,
                                                    isLocal: false)]
        #expect(state.isAnyoneSpeaking)

        // An agent's sound counts too — a ROSTER agent: the speaking
        // signal is a media fact and cannot exist for one that is not here.
        state.participants = [participant("@agent:spiral.md", role: .agent)]
        state.setAgents(speaking: ["@agent:spiral.md"])
        #expect(state.isAnyoneSpeaking)
    }

    // MARK: - G4: separate counts

    @Test
    func theStatusLineCountsHumansAndAgentsSeparately() {
        let state = state(participants: [participant("@alice:spiral.md", role: .human),
                                         participant("@bob:spiral.md", role: .human),
                                         participant("@carol:spiral.md", role: .human),
                                         participant("@dan:spiral.md", role: .human),
                                         participant(agentMxid, role: .agent),
                                         participant("@assistant-bob:spiral.md", role: .agent)])

        #expect(state.statusText == "4 people · 2 agents")
    }

    /// Singulars matter — `1 agent`, not `1 agents`.
    @Test
    func oneAgentIsSingular() {
        let state = state(participants: [participant("@alice:spiral.md", role: .human),
                                         participant("@bob:spiral.md", role: .human),
                                         participant(agentMxid, role: .agent)])

        #expect(state.statusText == "2 people · 1 agent")
    }

    /// No agent, no agent clause.
    @Test
    func peopleOnlyCallsSayNothingAboutAgents() {
        let state = state(participants: [participant("@alice:spiral.md", role: .human),
                                         participant("@bob:spiral.md", role: .human)])

        #expect(state.statusText == "2 people")
    }

    /// An agent must not make a one-person call look populated — but it must
    /// not go unmentioned either, because it can be recording.
    @Test
    func aloneWithAnAgentStillReadsAsWaiting() {
        let state = state(participants: [participant("@alice:spiral.md", role: .human),
                                         participant(agentMxid, role: .agent)])

        #expect(state.statusText == "\(UntranslatedL10n.screenNativeCallStatusWaiting) · 1 agent")
    }

    /// A call WITH one's own assistant is not "waiting for others" (operator
    /// report 2026-09-11): the line under its name is what the assistant is
    /// doing — the Agent Center's head line, idle here — never a head-count.
    @Test
    func aCallWithTheAssistantReadsItsStatusNotAHeadCount() {
        // Alice is the local person: a remote one would end the assistant's page (question 383).
        let alice = NativeCallParticipant(id: "@alice:spiral.md:ALICE", userID: "@alice:spiral.md", role: .human,
                                          mediaState: .connected, isSpeaking: false, isAudioEnabled: true, isLocal: true)
        var state = state(participants: [alice, participant(agentMxid, role: .agent)])
        state.scope = .assistant
        state.party = .init(agents: [agentMxid], areOwn: true)

        #expect(state.stagePeer?.userID == agentMxid, "the assistant is the face the 1:1 stage centres on")
        #expect(state.statusText == UntranslatedL10n.screenNativeCallAgentBlockIdle)
        #expect(!state.statusText.contains(UntranslatedL10n.screenNativeCallStatusWaiting))
    }

    /// A call with somebody else's agent stays that agent's when one's own is brought to it: its name and its line, before it
    /// has joined too. The pill leads with one's own; the call's peer is whom it was started with.
    @Test
    func aCallWithSomebodyElsesAgentKeepsItOnTheStage() {
        let alice = NativeCallParticipant(id: "@alice:spiral.md:ALICE", userID: "@alice:spiral.md", role: .human,
                                          mediaState: .connected, isSpeaking: false, isAudioEnabled: true, isLocal: true)
        let called = "@assistant-zoe:spiral.md"
        var state = state(participants: [alice, participant(agentMxid, role: .agent), participant(called, role: .agent)],
                          sessions: [session(recording: false)])
        state.scope = .assistant
        state.party = .init(agents: [called])
        state.setAgents([agentMxid: .make(recording: true), called: .make(conversation: true)])

        #expect(state.stagePeer?.userID == called)
        #expect(state.statusText == UntranslatedL10n.screenNativeCallAgentCenterTalking)
        #expect(state.agentBlock?.agentUserID == agentMxid)

        state.participants = [alice, participant(agentMxid, role: .agent)]
        state.setAgents([agentMxid: .make(recording: true)])
        #expect(state.stagePeer == nil, "it hasn't joined: the room's name stands, not one's own assistant")
        #expect(state.statusText != UntranslatedL10n.screenNativeCallAgentCenterRecordingLive)
    }

    @Test("With a person there after the assistant left, the line counts the people, never «0 agents»")
    func theAssistantLeavesAPersonBehind() {
        let alice = NativeCallParticipant(id: "@alice:spiral.md:ALICE", userID: "@alice:spiral.md", role: .human,
                                          mediaState: .connected, isSpeaking: false, isAudioEnabled: true, isLocal: true)
        let bob = participant("@bob:spiral.md", role: .human)
        var state = state(participants: [alice, bob, participant(agentMxid, role: .agent)])
        state.scope = .assistant
        state.party = .init(agents: [agentMxid], areOwn: true)
        #expect(state.statusText == UntranslatedL10n.screenNativeCallAgentBlockIdle)

        state.participants = [alice, bob]
        #expect(state.statusText == "2 people")

        // Another agent is still there: both are counted.
        state.participants = [alice, bob, participant("@assistant-zoe:spiral.md", role: .agent)]
        #expect(state.statusText == "2 people · 1 agent")

        state.participants = [alice]
        #expect(state.statusText == UntranslatedL10n.screenNativeCallStatusWaiting)
    }

    @Test
    func aloneWithoutAnAgentIsPlainWaiting() {
        let state = state(participants: [participant("@alice:spiral.md", role: .human)])

        #expect(state.statusText == UntranslatedL10n.screenNativeCallStatusWaiting)
    }

    // MARK: - Phase 2 (G3): every agent in the call, own vs foreign

    private func session(mxid: String) -> NativeAgentCenterFixture.Session {
        NativeCallScreen_Previews.session("session-\(mxid)", of: mxid)
    }

    /// An agent in the roster with no controllable session is someone
    /// else's: it renders read-only, from the roster and the document alone.
    /// The operator's stuck "Leaving…" (2026-09-03): the peer saw the agent
    /// leave, the owner's sheet kept the leaving row forever, because the
    /// REST snapshot had read the session mid-teardown and nothing reloaded
    /// again. The roster is the truth every device sees the instant the
    /// runtime disconnects — a LEAVING session whose agent is gone from it
    /// is gone from the sheet too, without waiting for REST.
    @Test
    func aLeavingSessionWhoseAgentLeftTheRosterIsGone() {
        var leaving = session(mxid: agentMxid)
        leaving.state = "ending"

        // Still in the roster: still leaving — the row stays, honestly.
        let stillHere = state(participants: [participant("@alice:spiral.md", role: .human),
                                             participant(agentMxid, role: .agent)],
                              sessions: [leaving])
        #expect(stillHere.agents.ownAgents.map(\.mxid) == [agentMxid])
        // REST's `ending` inerts Remove; it does not SAY leaving — the
        // document and the owner's bounded write do.
        #expect(stillHere.agents.ownAgents.first?.control?.isEndRequested == true)

        // Gone from the roster: gone from the sheet, REST or no REST.
        let gone = state(participants: [participant("@alice:spiral.md", role: .human)],
                         sessions: [leaving])
        #expect(gone.agents.ownAgents.isEmpty)
        #expect(gone.agents.joining.isEmpty)
    }

    @Test
    func aRosterAgentWithoutAnOwnedSessionIsForeign() {
        let foreignMxid = "@assistant-marta:spiral.md"
        var state = state(participants: [participant("@alice:spiral.md", role: .human),
                                         participant(agentMxid, role: .agent),
                                         participant(foreignMxid, role: .agent)],
                          sessions: [session(mxid: agentMxid)],
                          claimed: [foreignMxid: ["en"]])
        state.memberProfiles = [foreignMxid: .init(displayName: "Marta's Assistant")]

        #expect(state.agents.ownAgents.map(\.mxid) == [agentMxid])
        #expect(state.agents.foreignAgents.map(\.mxid) == [foreignMxid])
        #expect(state.agents.foreignAgents.first?.displayName == "Marta's Assistant")
        #expect(state.agents.foreignAgents.first?.shown.languages == ["en"])
    }

    /// Without a profile name the cosmetic MXID fallback still names the
    /// agent rather than showing a raw identifier as the title.
    @Test
    func aForeignAgentFallsBackToTheCosmeticName() {
        let foreignMxid = "@assistant-marta:spiral.md"
        let state = state(participants: [participant(foreignMxid, role: .agent)])

        #expect(state.agents.foreignAgents.first?.displayName == "Assistant Marta")
    }

    /// An agent the user controls never appears in the foreign list —
    /// one agent, one row.
    @Test
    func anOwnedAgentIsNeverListedAsForeign() {
        let state = state(participants: [participant(agentMxid, role: .agent)],
                          sessions: [session(mxid: agentMxid)])

        #expect(state.agents.ownAgents.map(\.mxid) == [agentMxid])
        #expect(state.agents.foreignAgents.isEmpty)
    }

    /// The call's identity comes from the SCOPE, never from the roster. The
    /// header shipped deriving it from `humanParticipants.first`, so a group
    /// call wore whichever member — or, before agents were classified, which
    /// AGENT — happened to sort first, under the group's own name.
    @Test
    func aGroupCallIsIdentifiedByTheRoomAndNotByAParticipant() {
        var group = state(participants: [participant("@bob:matrix.org", role: .human)])
        group.scope = .group
        group.roomAvatar = .room(id: "!design:matrix.org", name: "Design team", avatarURL: nil)

        #expect(group.scope == .group)
        // `.room`, not `.heroes`: a group pictures itself.
        guard case .room(_, let name, _) = group.roomAvatar else {
            Issue.record("a group call must carry a room avatar, got \(group.roomAvatar)")
            return
        }
        #expect(name == "Design team")
    }

    /// A DM keeps the peer's face — the SDK already encodes that as `.heroes`,
    /// so the call header agrees with the room list instead of inventing its
    /// own rule.
    @Test
    func aDirectCallKeepsThePeerAvatar() {
        var direct = state(participants: [participant("@bob:matrix.org", role: .human)])
        direct.scope = .direct
        direct.roomAvatar = .heroes([.init(userID: "@bob:matrix.org",
                                           displayName: "Bohdan",
                                           avatarURL: nil)])

        #expect(direct.scope == .direct)
        guard case .heroes(let heroes) = direct.roomAvatar else {
            Issue.record("a DM keeps its hero avatar, got \(direct.roomAvatar)")
            return
        }
        #expect(heroes.map(\.id) == ["@bob:matrix.org"])
    }

    /// A connected call says nothing about the channel in prose — the signal
    /// bars carry it. Only states the bars cannot show keep a detail line.
    @Test
    func aConnectedCallNarratesNoConnectionProse() {
        var poor = state(participants: [participant("@bob:matrix.org", role: .human)])
        poor.connectionQuality = .poor

        #expect(poor.isConnectionPoor)
        #expect(poor.statusDetail == nil)
        #expect(!poor.statusDetailIsDegraded)
    }

    // MARK: - «Продолжить» on a stopped translation

    /// The call's first read is out, and unanswered.
    private static var unread: NativeAgentCenterSnapshot {
        let fixture = NativeAgentCenterFixture()
        _ = fixture.center.reload(nowMs: fixture.now)
        return fixture.snapshot()
    }

    /// 1.0.5 (review of `fix/1.0.5-load-flakes`): «Продолжить» tapped before your assistants are read found none
    /// and did nothing. The menu's track and the capsule's action wait, disabled, until the list is read.
    @Test @MainActor
    func continuingAStoppedTranslationWaitsUntilYourAssistantsAreRead() {
        var state = state(participants: [participant("@bob:matrix.org", role: .human)])
        state.stoppedTrackLanguages = ["uk"]
        state.agentCenter = Self.unread
        let stop = SpiralCapsuleEvent.stopped(language: "uk", producer: agentMxid, owner: nil, reason: .ended)

        #expect(state.translation.menu.contains(.stopped(language: "uk", canContinue: false)))
        #expect(!NativeCallCapsuleEventCopy(stop, viewState: state).isActionEnabled)

        state.agentCenter = NativeCallScreen_Previews.agentCenter()
        #expect(state.translation.menu.contains(.stopped(language: "uk", canContinue: true)))
        #expect(NativeCallCapsuleEventCopy(stop, viewState: state).isActionEnabled)
    }

    /// 1.0.5 (review): a first read that failed waits for nothing: «Продолжить» stays enabled, and its tap opens
    /// the sheet on the unavailable card.
    @Test @MainActor
    func afterAFailedReadContinuingAStoppedTranslationIsEnabled() {
        var state = state(participants: [participant("@bob:matrix.org", role: .human)])
        state.stoppedTrackLanguages = ["uk"]
        let failed = NativeAgentCenterFixture()
        failed.isReachable = false
        failed.load()
        state.agentCenter = failed.snapshot()
        #expect(state.agentCenter.lastError == .unavailable)
        let stop = SpiralCapsuleEvent.stopped(language: "uk", producer: agentMxid, owner: nil, reason: .ended)

        #expect(state.translation.menu.contains(.stopped(language: "uk", canContinue: true)))
        #expect(NativeCallCapsuleEventCopy(stop, viewState: state).isActionEnabled)

        // Closing the sheet clears the error, not that the read finished (a scoped check).
        failed.run(failed.center.clearError())
        state.agentCenter = failed.snapshot()
        #expect(state.agentCenter.lastError == nil)
        #expect(state.translation.menu.contains(.stopped(language: "uk", canContinue: true)))
        #expect(NativeCallCapsuleEventCopy(stop, viewState: state).isActionEnabled)
    }

    /// With no agent platform there is no list to wait for: «Продолжить» opens the sheet on «no assistant», as before.
    @Test @MainActor
    func withNoAgentPlatformContinuingAStoppedTranslationStaysEnabled() {
        var state = state(participants: [participant("@bob:matrix.org", role: .human)])
        state.stoppedTrackLanguages = ["uk"]
        state.agentCenter = NativeAgentCenterSnapshot()

        #expect(state.translation.menu.contains(.stopped(language: "uk", canContinue: true)))
    }
}
