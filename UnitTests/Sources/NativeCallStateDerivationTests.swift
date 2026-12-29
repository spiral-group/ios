//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// Pins for the pure function the whole call screen is derived from.
/// It takes `Equatable` inputs and returns `Equatable` outputs, so it is
/// the cheapest place in the feature to encode a rule — every defect the
/// pre-merge audit found in the roster, the listening channel or the
/// subscription plan is reproducible here in a few lines.
struct NativeCallStateDerivationTests {
    private let agentIdentity = "@agent:matrix.org:AGENT"
    private let bobIdentity = "@bob:matrix.org:BOB"

    /// A v6 document as the runtime publishes it (ADR-0094 A.6): one translation function with its style and its
    /// lanes — every human of these tests into each language, unless `speakers` names them. Inactive, it stands by.
    private func agentDocument(languages: [String],
                               active: Bool = true,
                               style: String = "simultaneous",
                               speakers: [String] = ["@alice:matrix.org", "@bob:matrix.org", "@carol:matrix.org"],
                               lifecycle: String = "live") -> [String: String] {
        let lanes = active
            ? speakers.flatMap { speaker in languages.map { #"{"speaker":"\#(speaker)","input":"voice","language":"\#($0)"}"# } }.joined(separator: ",")
            : ""
        let intent = languages.count == 2
            ? #""pocket":["\#(languages[0])","\#(languages[1])"]"#
            : #""for_language":"\#(languages.first ?? "")""#
        let functions = languages.isEmpty
            ? "[]"
            : #"[{"kind":"translation","active":\#(active),\#(intent),"style":"\#(style)","lanes":[\#(lanes)]}]"#
        return [spiralAgentStateAttribute(): #"{"v":6,"agent":true,"lifecycle":"\#(lifecycle)","functions":\#(functions)}"#]
    }

    private func inputs(agentAttributes: [String: String] = [:],
                        tracks: [NativeCallTransportTrack] = [],
                        choice: NativeCallListeningChoice = .language("uk")) -> NativeCallDerivationInputs {
        var inputs = NativeCallDerivationInputs()
        inputs.ownIdentity = "@alice:matrix.org:DEVICE"
        inputs.transportLocalIdentity = "@alice:matrix.org:DEVICE"
        inputs.memberships = [.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: bobIdentity),
                              .init(userID: "@agent:matrix.org", deviceID: "AGENT", identity: agentIdentity)]
        inputs.transportParticipants = [.init(identity: bobIdentity, isSpeaking: false, isAudioEnabled: true),
                                        .init(identity: agentIdentity, isSpeaking: false, isAudioEnabled: true,
                                              attributes: agentAttributes)]
        inputs.transportTracks = tracks
        inputs.listeningChoice = choice
        return inputs
    }

    /// AGENT-PLATFORM (1.0.5): a camera paused while the call can't be seen is still the person's camera: the call
    /// stays a video call (the audio mode, the speaker, CallKit, the floating window's anchor), with no picture.
    @Test
    func aCameraPausedWhileUnseenKeepsTheCallAVideoCall() {
        var paused = inputs()
        #expect(!derive(paused).hasActiveVideo)

        paused.isCameraPausedUnseen = true
        let derived = derive(paused)
        #expect(derived.hasActiveVideo)
        #expect(derived.participants.first { $0.isLocal }?.isVideoEnabled != true, "no picture of ours is shown")
    }

    /// Audit B4: the state document was applied to the picker only, so a
    /// disabled translation stopped being offered while its stale lane
    /// stayed subscribed — audible over the raw microphone, because an
    /// empty picker resolves the channel to `.everything`, which excludes
    /// nothing.
    @Test
    func aStaleTranslationLaneIsExcludedFromSubscriptions() {
        let stale = NativeCallTransportTrack(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true)
        let microphone = NativeCallTransportTrack(identity: bobIdentity, name: "microphone", isSubscribed: true)
        let state = derive(inputs(agentAttributes: agentDocument(languages: []),
                                  tracks: [stale, microphone]))

        #expect(state.listening.producedLanguages.isEmpty)
        // A language nobody produces is heard as the original (Brief 0085).
        #expect(state.listening.channel == nil)
        #expect(state.subscriptionPlan.isTrackExcluded(.init(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true)))
        #expect(!state.subscriptionPlan.isTrackExcluded(.init(identity: bobIdentity, name: "microphone", isSubscribed: true)))
        // A stale lane must not mark its speaker as translated either —
        // that would hide the raw voice (fail silent).
        #expect(state.listening.covered.isEmpty)
        #expect(state.participants.first { $0.userID == "@bob:matrix.org" }?.isTranslated == false)
    }

    /// Security pass 2, L3: the server declares a track's encryption, so an authorised member's clear track reaches us in
    /// an encrypted call. It's never played or drawn, whoever sends it, and they read as waiting for encryption.
    @Test
    func anUnencryptedTrackIsRefusedInAnEncryptedCall() throws {
        let microphone = NativeCallTransportTrack(identity: bobIdentity, name: "microphone", isSubscribed: true, trackID: "TR_mic", source: .microphone)
        let camera = NativeCallTransportTrack(identity: bobIdentity, name: "camera", isSubscribed: true, kind: .video, trackID: "TR_cam", source: .camera)
        var clearMicrophone = microphone
        clearMicrophone.isEncrypted = false
        var clearCamera = camera
        clearCamera.isEncrypted = false

        func derive(_ tracks: [NativeCallTransportTrack], isRoomEncrypted: Bool) -> NativeCallDerivedState {
            var inputs = inputs(tracks: tracks)
            inputs.isRoomEncrypted = isRoomEncrypted
            inputs.identitiesWithKeys = [bobIdentity, agentIdentity]
            return self.derive(inputs)
        }

        let encrypted = derive([microphone, camera], isRoomEncrypted: true)
        #expect(!encrypted.subscriptionPlan.isTrackExcluded(microphone))
        #expect(!encrypted.subscriptionPlan.isTrackExcluded(camera))
        #expect(encrypted.subscriptionPlan.isTrackExcluded(clearMicrophone), "also one published after this plan was made")
        #expect(encrypted.participants.first { $0.id == bobIdentity }?.mediaState == .connected)
        #expect(encrypted.videoTiles.first { $0.participant.id == bobIdentity }?.source != nil)

        let refused = derive([clearMicrophone, clearCamera], isRoomEncrypted: true)
        #expect(refused.subscriptionPlan.isTrackExcluded(clearMicrophone))
        #expect(refused.subscriptionPlan.isTrackExcluded(clearCamera))
        #expect(refused.subscriptionPlan.trackGains == ["TR_mic": 0], "sent unasked, it stays silent")
        #expect(refused.participants.first { $0.id == bobIdentity }?.mediaState == .waitingForKeys)
        let tile = try #require(refused.videoTiles.first { $0.participant.id == bobIdentity })
        #expect(tile.source == nil, "a clear picture the server sent unasked is not drawn")

        let unencrypted = derive([clearMicrophone, clearCamera], isRoomEncrypted: false)
        #expect(!unencrypted.subscriptionPlan.isTrackExcluded(clearMicrophone))
        #expect(!unencrypted.subscriptionPlan.isTrackExcluded(clearCamera))
        #expect(unencrypted.participants.first { $0.id == bobIdentity }?.mediaState == .connected)
        #expect(unencrypted.videoTiles.first { $0.participant.id == bobIdentity }?.source != nil)
    }

    /// Security pass 2, L5: a lane's name is its speaker and language, so the log names a track by its kind and SID only.
    @Test
    func theMediaPlansLogLinesNameNobody() {
        let allowed = NativeCallTransportTrack(identity: bobIdentity, name: "microphone", isSubscribed: true, trackID: "TR_allowed")
        let stale = NativeCallTransportTrack(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true, trackID: "TR_stale")
        var unencrypted = allowed
        unencrypted.trackID = "TR_clear"
        unencrypted.isEncrypted = false
        let stranger = NativeCallTransportTrack(identity: "@eve:matrix.org:EVE", name: "camera", isSubscribed: false, kind: .video, trackID: "TR_stranger")
        let tracks = [allowed, stale, unencrypted, stranger]
        var inputs = inputs(agentAttributes: agentDocument(languages: []), tracks: tracks)
        inputs.isRoomEncrypted = true
        inputs.identitiesWithKeys = [bobIdentity, agentIdentity]
        let plan = derive(inputs).subscriptionPlan

        #expect(tracks.map(plan.logLine) == ["Call media allowed: audio TR_allowed",
                                             "Call media refused (stale): audio TR_stale",
                                             "Call media refused (unencrypted): audio TR_clear",
                                             "Call media refused (unauthorized): video TR_stranger"])
    }

    /// Bug S2: an assistant kicked from the room leaves the call at once — the SDK takes its membership out, and
    /// its media, still on the SFU until its runtime hangs up, must not bring it back as a participant.
    @Test
    func anAgentWhoseMembershipEndedIsGoneThoughItsMediaLingers() {
        var inCall = inputs(agentAttributes: agentDocument(languages: ["uk"]))
        inCall.transportParticipants = [.init(identity: bobIdentity, isSpeaking: false, isAudioEnabled: true),
                                        .init(identity: agentIdentity, isSpeaking: true, isAudioEnabled: true,
                                              isAgent: true, attributes: agentDocument(languages: ["uk"]))]
        var kicked = inCall
        kicked.memberships.removeAll { $0.userID == "@agent:matrix.org" }
        kicked.departedIdentities = NativeCallStateDerivation.departedIdentities(previous: inCall, inputs: kicked)

        let state = derive(kicked)

        #expect(kicked.departedIdentities == [agentIdentity])
        #expect(state.participants.map(\.userID) == ["@alice:matrix.org", "@bob:matrix.org"])
        #expect(state.agents.roster.documents.isEmpty)
        #expect(state.agentStateDocuments.isEmpty)
        #expect(state.listening.covered.isEmpty, "its claim no longer quiets anyone's voice")
        #expect(!state.subscriptionPlan.authorizedIdentities.contains(agentIdentity))
    }

    /// A membership can blip — a spuriously fired delayed leave, re-published a moment later. Whom the call is with is read
    /// from the media on the SFU too, so neither a talking peer nor an agent ends the call in between.
    @Test
    func aMembershipBlipDoesNotEndTheCall() {
        var inCall = inputs()
        inCall.transportParticipants = [.init(identity: bobIdentity, isSpeaking: true, isAudioEnabled: true),
                                        .init(identity: agentIdentity, isSpeaking: false, isAudioEnabled: true, isAgent: true)]
        var blip = inCall
        blip.memberships = []
        blip.departedIdentities = NativeCallStateDerivation.departedIdentities(previous: inCall, inputs: blip)
        #expect(blip.departedIdentities == [bobIdentity, agentIdentity])

        #expect(party(blip).isHere)
        #expect(party(blip, chat: Self.unreadChat).isHere)
        #expect(derive(blip).participants.map(\.userID) == ["@alice:matrix.org"], "the roster still drops them")
    }

    /// LiveKit can beat MatrixRTC to the client: an agent on the SFU that never had a membership has not departed.
    @Test
    func anAgentAheadOfItsMembershipIsNotDeparted() {
        var arriving = inputs(agentAttributes: agentDocument(languages: ["uk"]))
        arriving.memberships.removeAll { $0.userID == "@agent:matrix.org" }
        arriving.transportParticipants = [.init(identity: agentIdentity, isSpeaking: false, isAudioEnabled: true, isAgent: true)]

        #expect(NativeCallStateDerivation.departedIdentities(previous: arriving, inputs: arriving).isEmpty)
        #expect(derive(arriving).participants.contains { $0.userID == "@agent:matrix.org" })
    }

    /// A departure ends when the membership comes back (re-added) or the media leaves the SFU.
    @Test
    func aDepartureEndsWithAReturnOrTheHangUp() {
        let inCall = inputs()
        var kicked = inCall
        kicked.memberships.removeAll { $0.userID == "@agent:matrix.org" }
        kicked.departedIdentities = NativeCallStateDerivation.departedIdentities(previous: inCall, inputs: kicked)
        #expect(kicked.departedIdentities == [agentIdentity])

        var stillLingering = kicked
        stillLingering.isLocalSpeaking = true
        #expect(NativeCallStateDerivation.departedIdentities(previous: kicked, inputs: stillLingering) == [agentIdentity],
                "an unrelated input change keeps it")

        var back = kicked
        back.memberships = inCall.memberships
        #expect(NativeCallStateDerivation.departedIdentities(previous: kicked, inputs: back).isEmpty)

        var hungUp = kicked
        hungUp.transportParticipants.removeAll { $0.identity == agentIdentity }
        #expect(NativeCallStateDerivation.departedIdentities(previous: kicked, inputs: hungUp).isEmpty)
    }

    /// Question 383: the plan names the staged person's video devices, and no one's without a stage.
    @Test
    func thePlanNamesTheStagedPersonsVideo() {
        var camera = NativeCallTransportTrack(identity: bobIdentity, name: "camera", isSubscribed: true)
        camera.kind = .video
        var staged = inputs(tracks: [camera])
        #expect(derive(staged).subscriptionPlan.stagedVideoIdentities.isEmpty)

        staged.stagedUserID = "@bob:matrix.org"
        #expect(derive(staged).subscriptionPlan.stagedVideoIdentities == [bobIdentity])

        staged.stagedUserID = "@carol:matrix.org"
        #expect(derive(staged).subscriptionPlan.stagedVideoIdentities.isEmpty)
    }

    @Test
    func aClaimedTranslationLaneStaysSubscribedAndMarksItsSpeaker() {
        let live = NativeCallTransportTrack(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true, trackID: "TR_lane")
        let microphone = NativeCallTransportTrack(identity: bobIdentity, name: "microphone", isSubscribed: true, trackID: "TR_mic")
        let state = derive(inputs(agentAttributes: agentDocument(languages: ["uk"]),
                                  tracks: [live, microphone]))

        #expect(state.listening.producedLanguages == ["uk"])
        #expect(state.listening.channel == "uk")
        #expect(state.listening.covered == ["@bob:matrix.org": "uk"])
        #expect(!state.subscriptionPlan.isTrackExcluded(.init(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true)))
        // Brief 0066: Bob's raw microphone STAYS subscribed and is ducked
        // on the device — the plan names every track's gain.
        #expect(!state.subscriptionPlan.isTrackExcluded(.init(identity: bobIdentity, name: "microphone", isSubscribed: true)))
        #expect(state.subscriptionPlan.trackGains == ["TR_lane": 1, "TR_mic": 0.15])
        #expect(state.participants.first { $0.userID == "@bob:matrix.org" }?.isTranslated == true)
    }

    // MARK: - Consecutive airing (`agent-<lang>`) — found by ear, 0063 device day

    /// The half that must NOT be shared with the simultaneous style: a
    /// consecutive rendering airs AFTER the speaker stops, so ducking their
    /// live microphone would blank the voice and then play the rendering
    /// into a silence nobody asked for. Only `lt:` lanes may duck.
    @Test
    func aConsecutiveTrackNeverDucksTheLiveMicrophone() {
        let aired = NativeCallTransportTrack(identity: agentIdentity, name: "lt:uk", isSubscribed: true, trackID: "TR_clip")
        let microphone = NativeCallTransportTrack(identity: bobIdentity, name: "microphone", isSubscribed: true, trackID: "TR_mic")
        let state = derive(inputs(agentAttributes: agentDocument(languages: ["uk"], style: "consecutive"),
                                  tracks: [aired, microphone]))

        #expect(state.listening.covered.isEmpty,
                "an Interpreter claim covers nobody for ducking, whatever its booths say")
        #expect(state.subscriptionPlan.trackGains == ["TR_clip": 1, "TR_mic": 1])
        #expect(!state.subscriptionPlan.isTrackExcluded(.init(identity: bobIdentity, name: "microphone", isSubscribed: true)),
                "the live voice must stay audible while the interpreter waits for a pause")
    }

    /// Two simultaneous lanes in different languages for the same speaker
    /// (Brief 0085: two listeners' choices): only the chosen one is heard.
    @Test
    func onlyTheChosenLanguagesLaneIsSubscribed() {
        let uk = NativeCallTransportTrack(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true)
        let de = NativeCallTransportTrack(identity: agentIdentity, name: "lt:de:@bob:matrix.org", isSubscribed: true)
        let state = derive(inputs(agentAttributes: agentDocument(languages: ["uk", "de"]),
                                  tracks: [uk, de]))
        #expect(state.listening.channel == "uk")
        #expect(!state.subscriptionPlan.isTrackExcluded(.init(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true)))
        #expect(state.subscriptionPlan.isTrackExcluded(.init(identity: agentIdentity, name: "lt:de:@bob:matrix.org", isSubscribed: true)))
        #expect(state.listening.covered["@bob:matrix.org"] == "uk")
    }

    /// Audit B11: before the own membership syncs the local row rendered
    /// `<mxid>:<device>` as the user ID — i.e. for the whole connecting
    /// and ringing window, which is exactly when it is looked at.
    @Test
    func theLocalRowNeverRendersADeviceSuffixedIdentity() {
        var withoutOwnMembership = inputs()
        withoutOwnMembership.transportLocalIdentity = "@alice:matrix.org:DEVICE"
        let state = derive(withoutOwnMembership)
        #expect(state.participants.first(where: \.isLocal)?.userID == "@alice:matrix.org")
    }

    /// Audit B10: a pure derivation must degrade, never trap, on
    /// externally supplied arrays.
    @Test
    func duplicateTransportIdentitiesDoNotTrap() {
        var duplicated = inputs()
        duplicated.transportParticipants.append(.init(identity: bobIdentity, isSpeaking: true, isAudioEnabled: false))
        let state = derive(duplicated)
        #expect(state.participants.contains { $0.userID == "@bob:matrix.org" })
    }

    /// Security (pre-merge review): a track name proves nothing. A person
    /// publishing `lt:uk:@bob` would be heard as Bob's translation — over
    /// Bob's real voice, ducked by an agent that does cover him. A
    /// publisher with no document is never subscribed for it.
    @Test
    func aTranslationTrackFromAPublisherWithoutADocumentIsNeverSubscribed() {
        let forged = NativeCallTransportTrack(identity: bobIdentity, name: "lt:uk:@carol:matrix.org", isSubscribed: true)
        let agentLane = NativeCallTransportTrack(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true)
        let state = derive(inputs(tracks: [forged, agentLane]))

        #expect(state.listening.producedLanguages.isEmpty)
        #expect(state.subscriptionPlan.isTrackExcluded(.init(identity: bobIdentity, name: "lt:uk:@carol:matrix.org", isSubscribed: true)))
        #expect(state.subscriptionPlan.isTrackExcluded(.init(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true)))
    }

    /// A.6: an agent's track is heard only for a lane its own document
    /// lists — Bob's, in this language. Its document airing Ukrainian for
    /// others is no licence for a lane it doesn't list.
    @Test
    func anAgentsTrackItsDocumentDoesNotListIsNeverSubscribed() {
        let listed = NativeCallTransportTrack(identity: agentIdentity, name: "lt:uk:@carol:matrix.org", isSubscribed: true)
        let unlisted = NativeCallTransportTrack(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true)
        let state = derive(inputs(agentAttributes: agentDocument(languages: ["uk"], speakers: ["@carol:matrix.org"]),
                                  tracks: [listed, unlisted]))

        #expect(!state.subscriptionPlan.isTrackExcluded(.init(identity: agentIdentity, name: "lt:uk:@carol:matrix.org", isSubscribed: true)))
        #expect(state.subscriptionPlan.isTrackExcluded(.init(identity: agentIdentity, name: "lt:uk:@bob:matrix.org", isSubscribed: true)))
        #expect(state.listening.covered.isEmpty, "nobody listed covers Bob, so his voice isn't ducked")
    }

    /// Brief 0068 Slice 1: a peer that announced a hold is never speaking
    /// and never live video, whatever the transport reports underneath —
    /// and only when EVERY device of theirs is held (one phone on hold, a
    /// laptop still talking, is a talking peer).
    @Test
    func aHeldPeerIsNeitherSpeakingNorVideoUntilEveryDeviceResumes() {
        var held = inputs()
        held.transportParticipants = [.init(identity: bobIdentity, isSpeaking: true, isAudioEnabled: true,
                                            isCameraEnabled: true, isOnHold: true)]
        let bob = derive(held).participants.first { $0.userID == "@bob:matrix.org" }
        #expect(bob?.isOnHold == true)
        #expect(bob?.isSpeaking == false)
        #expect(bob?.isVideoEnabled == false)

        var twoDevices = inputs()
        twoDevices.memberships.append(.init(userID: "@bob:matrix.org", deviceID: "LAPTOP", identity: "@bob:matrix.org:LAPTOP"))
        twoDevices.transportParticipants = [.init(identity: bobIdentity, isSpeaking: false, isAudioEnabled: false, isOnHold: true),
                                            .init(identity: "@bob:matrix.org:LAPTOP", isSpeaking: true, isAudioEnabled: true)]
        let bobTwice = derive(twoDevices).participants.first { $0.userID == "@bob:matrix.org" }
        #expect(bobTwice?.isOnHold == false, "one device still talking is a talking peer")
        #expect(bobTwice?.isSpeaking == true)
    }

    /// Brief 0068 Slice 3: the SFU losing a peer's link is a fact their row
    /// can state — and only when every device of theirs is gone.
    @Test
    func aPeerWhoseLinkTheSFULostIsReconnecting() {
        var lost = inputs()
        lost.transportParticipants = [.init(identity: bobIdentity, isSpeaking: false, isAudioEnabled: true,
                                            connectionQuality: .lost)]
        let bob = derive(lost).participants.first { $0.userID == "@bob:matrix.org" }
        #expect(bob?.isReconnecting == true)

        var poor = inputs()
        poor.transportParticipants = [.init(identity: bobIdentity, isSpeaking: false, isAudioEnabled: true,
                                            connectionQuality: .poor)]
        let bobPoor = derive(poor).participants.first { $0.userID == "@bob:matrix.org" }
        #expect(bobPoor?.isReconnecting == false, "poor is degraded, not gone")
    }

    /// Brief 0068 Slice 2: a CallKit hold silences this call entirely —
    /// nothing subscribed — while presence still counts its people; an
    /// audio-session interruption leaves the plan alone.
    @Test
    func aCallKitHoldEmptiesTheSubscriptionPlanButNotThePresence() {
        var held = inputs()
        held.isLocalOnHold = true
        held.holdSilencesMedia = true
        let silenced = derive(held)
        #expect(silenced.subscriptionPlan.authorizedIdentities.isEmpty)
        #expect(party(held).isAnswered, "a call we hold still has its people in it")

        var interrupted = inputs()
        interrupted.isLocalOnHold = true
        let untouched = derive(interrupted)
        #expect(untouched.subscriptionPlan.authorizedIdentities.contains(bobIdentity),
                "a GSM interruption's engine is already parked; the plan stays")
    }

    @Test
    func liveKitAgentKindClassifiesAnIdleAgentWithoutADocument() {
        var idleAgent = inputs()
        idleAgent.transportParticipants = [.init(identity: bobIdentity, isSpeaking: false, isAudioEnabled: true),
                                           .init(identity: agentIdentity,
                                                 isSpeaking: false,
                                                 isAudioEnabled: false,
                                                 isAgent: true)]

        let state = derive(idleAgent)

        #expect(state.participants.first { $0.userID == "@agent:matrix.org" }?.role == .agent)
    }

    @Test
    func sameNameRepublishChangesTheSubscriptionPlan() {
        let old = NativeCallTransportTrack(identity: agentIdentity,
                                           name: "lt:uk:@bob:matrix.org",
                                           isSubscribed: false,
                                           trackID: "TR_old")
        let new = NativeCallTransportTrack(identity: agentIdentity,
                                           name: "lt:uk:@bob:matrix.org",
                                           isSubscribed: false,
                                           trackID: "TR_new")

        let oldPlan = derive(inputs(tracks: [old])).subscriptionPlan
        let newPlan = derive(inputs(tracks: [new])).subscriptionPlan

        #expect(oldPlan != newPlan)
    }

    // MARK: - Brief 0066 rev. 2 — coverage IS ducking, statically

    private let carolIdentity = "@carol:matrix.org:CAROL"

    /// Alice (us), Bob, Carol and one agent, no lanes published yet: the
    /// document alone decides who is quiet for us.
    private func groupInputs(agentAttributes: [String: String],
                             tracks: [NativeCallTransportTrack] = [],
                             choice: NativeCallListeningChoice = .language("en")) -> NativeCallDerivationInputs {
        var inputs = inputs(agentAttributes: agentAttributes, tracks: tracks, choice: choice)
        inputs.memberships.append(.init(userID: "@carol:matrix.org", deviceID: "CAROL", identity: carolIdentity))
        inputs.transportParticipants.append(.init(identity: carolIdentity, isSpeaking: false, isAudioEnabled: true))
        return inputs
    }

    /// Scenario 1b — the same booth from Bob's chair: Alice is quiet for
    /// him from the moment the document says so, no lane needed.
    @Test
    func aBoothCoveringAnotherSpeakerDucksThemBeforeTheirFirstWord() {
        let document = agentDocument(languages: ["en"], speakers: ["@bob:matrix.org"])
        let microphone = NativeCallTransportTrack(identity: bobIdentity, name: "microphone", isSubscribed: true, trackID: "TR_mic")
        let state = derive(groupInputs(agentAttributes: document, tracks: [microphone]))

        #expect(state.listening.covered == ["@bob:matrix.org": "en"])
        #expect(state.subscriptionPlan.trackGains == ["TR_mic": 0.15])
        #expect(state.participants.first { $0.userID == "@bob:matrix.org" }?.isTranslated == true)
        #expect(state.participants.first { $0.userID == "@carol:matrix.org" }?.isTranslated == false)
    }

    // MARK: - Rust's folds, carried from look to look (1.0.5)

    /// The session's memories reach the next look: a speaker whose lane never airs is heard in full after 4 s of speech,
    /// at the time the look before named, with nothing new to read.
    @Test
    func theFoldsRememberAcrossLooksAndNameTheNext() {
        let microphone = NativeCallTransportTrack(identity: bobIdentity, name: "microphone", isSubscribed: true, trackID: "TR_mic")
        var inputs = groupInputs(agentAttributes: agentDocument(languages: ["en"], speakers: ["@bob:matrix.org"]), tracks: [microphone])
        inputs.link = .up
        inputs.transportParticipants[0] = .init(identity: bobIdentity, isSpeaking: true, isAudioEnabled: true)

        var folds = NativeCallFolds()
        let first = folds.look(at: inputs, now: 1000)
        #expect(NativeCallStateDerivation.derive(inputs, look: first.look).subscriptionPlan.trackGains == ["TR_mic": 0.15])
        #expect(first.nextLookAt == 5050)

        let released = folds.look(at: inputs, now: 5050)
        #expect(NativeCallStateDerivation.derive(inputs, look: released.look).subscriptionPlan.trackGains == ["TR_mic": 1])
        #expect(released.nextLookAt == nil)
    }

    /// A full reconnect empties the SFU's roster and nobody left: the assistant stays in the call with its document, its
    /// REC and its languages, while nothing of it is played.
    @Test
    func aLostLinkHidesTheAssistantAndNobodyLeft() {
        var inputs = NativeCallDerivationInputs()
        inputs.ownIdentity = "@alice:matrix.org:DEVICE"
        inputs.link = .up
        inputs.isJoined = true
        inputs.chat = Self.unreadChat
        inputs.transportParticipants = [.init(identity: agentIdentity, isSpeaking: true, isAudioEnabled: true, isAgent: true,
                                              attributes: agentDocument(languages: ["uk"]))]
        var folds = NativeCallFolds()
        let before = NativeCallStateDerivation.derive(inputs, look: folds.look(at: inputs, now: 0).look)

        inputs.link = .reconnecting
        inputs.transportParticipants = []
        let droppedLook = folds.look(at: inputs, now: 1000).look
        let dropped = NativeCallStateDerivation.derive(inputs, look: droppedLook)
        #expect(dropped.agents.roster.documents == before.agents.roster.documents)
        #expect(!dropped.agents.roster.documents.isEmpty)
        #expect(dropped.participants.contains { $0.userID == "@agent:matrix.org" && $0.role == .agent })
        #expect(droppedLook.party.isHere, "the assistant one calls hasn't hung up")
        #expect(!droppedLook.party.isOver)
        #expect(dropped.agents.speaking.isEmpty)
        #expect(dropped.subscriptionPlan.authorizedIdentities.isEmpty)

        inputs.link = .up
        let back = folds.look(at: inputs, now: 2000)
        #expect(back.nextLookAt == 5000, "3 s for it to come back")
        #expect(back.look.party.isHere, "the link is back before the assistant is")
        let gone = folds.look(at: inputs, now: 5000).look
        #expect(gone.roster.agents.isEmpty)
        #expect(gone.party.isOver)
    }

    /// With the link up, an assistant that leaves the SFU is gone at once.
    @Test
    func anAssistantThatHangsUpIsGoneAtOnce() {
        var inputs = NativeCallDerivationInputs()
        inputs.ownIdentity = "@alice:matrix.org:DEVICE"
        inputs.link = .up
        inputs.isJoined = true
        inputs.chat = Self.unreadChat
        inputs.transportParticipants = [.init(identity: agentIdentity, isSpeaking: false, isAudioEnabled: true, isAgent: true)]
        var folds = NativeCallFolds()
        #expect(folds.look(at: inputs, now: 0).look.party.isHere)

        inputs.transportParticipants = []
        #expect(folds.look(at: inputs, now: 1000).look.party.isOver)
    }

    /// The first look of a call whose link is up.
    private func derive(_ inputs: NativeCallDerivationInputs) -> NativeCallDerivedState {
        var inputs = inputs
        inputs.link = .up
        var folds = NativeCallFolds()
        return NativeCallStateDerivation.derive(inputs, look: folds.look(at: inputs, now: 0).look)
    }

    // MARK: - Whom the call is with (Rust's `spiral_call_party`, its cases in `call-presentation-vectors.json`)

    /// Rust's answer for these facts, in their first look with the link up. `chat`: of a call with nobody but assistants.
    private func party(_ inputs: NativeCallDerivationInputs, chat: SpiralAssistantChat? = nil) -> SpiralCallPartyFold {
        var inputs = inputs
        inputs.link = .up
        inputs.isJoined = false
        inputs.chat = chat
        var folds = NativeCallFolds()
        return folds.look(at: inputs, now: 0).look.party
    }

    /// The chat's members aren't loaded and the room names nobody: whoever is in the call says it.
    private static let unreadChat = SpiralAssistantChat(joined: nil, hinted: [])

    private func alone(with participants: [NativeCallTransportParticipant], memberships: [MatrixRTCParticipant] = []) -> NativeCallDerivationInputs {
        var inputs = NativeCallDerivationInputs()
        inputs.ownIdentity = "@alice:matrix.org:DEVICE"
        inputs.transportLocalIdentity = "@alice:matrix.org:DEVICE"
        inputs.memberships = memberships
        inputs.transportParticipants = participants
        return inputs
    }

    /// One's own assistant is whom its chat's call is with, on the SFU and let in, also when it comes with a standard kind and
    /// before its document (review 2026-10-11). Its membership alone, a second ahead of its media, is no answer.
    @Test
    func theAssistantAnswersTheCallInItsChatOnceItIsOnTheSFU() {
        let identity = "@assistant-alice:matrix.org:AGENT"
        let membership = MatrixRTCParticipant(userID: "@assistant-alice:matrix.org", deviceID: "AGENT", identity: identity)

        let announced = alone(with: [], memberships: [membership])
        #expect(!party(announced, chat: Self.unreadChat).isHere)
        #expect(!party(announced, chat: Self.unreadChat).isAnswered)
        #expect(derive(announced).participants.first { $0.userID == "@assistant-alice:matrix.org" }?.role == .agent)

        let there = alone(with: [.init(identity: identity, isSpeaking: false, isAudioEnabled: true, isAgent: false)], memberships: [membership])
        let answered = party(there, chat: Self.unreadChat)
        #expect(answered.isHere)
        #expect(answered.isAnswered)
        #expect(answered.areOwn)
        #expect(!party(there).isHere, "in a call with a person it is nobody the call is with")
        #expect(!party(there).isAnswered)
    }

    /// Whoever isn't let in yet is there and has answered nothing: the media key of an encrypted call hasn't come.
    @Test
    func onlyWhoIsLetInAnswers() {
        var inputs = inputs()
        inputs.isRoomEncrypted = true
        #expect(party(inputs).isHere)
        #expect(!party(inputs).isAnswered)

        inputs.identitiesWithKeys = [bobIdentity]
        #expect(party(inputs).isAnswered)
    }

    /// A muted caller with the camera off whose membership hasn't synced may be somebody still arriving, which the wait of who
    /// joined reads, and holds no call open.
    @Test
    func aSilentConnectionWithoutAMembershipMayBeSomebodyArriving() {
        let silent = party(alone(with: [.init(identity: bobIdentity, isSpeaking: false, isAudioEnabled: false)]))
        #expect(silent.mayBeHere)
        #expect(!silent.isHere)
        #expect(party(alone(with: [.init(identity: bobIdentity, isSpeaking: false, isAudioEnabled: true)])).isHere, "their voice is somebody")
    }

    /// Nobody of these is a person the call could be with: an agent by LiveKit's kind, before any membership says so, and
    /// another device of one's own.
    @Test
    func agentsAndOnesOwnDevicesAreNoPeople() {
        for participant in [NativeCallTransportParticipant(identity: agentIdentity, isSpeaking: true, isAudioEnabled: true, isAgent: true),
                            .init(identity: "@alice:matrix.org:PHONE", isSpeaking: false, isAudioEnabled: true)] {
            #expect(!party(alone(with: [participant])).mayBeHere, "\(participant.identity)")
        }
    }

    // Adding an agent opens `io.element.functional_members` to default-level members too, so the hints are only as
    // good as the room's power levels. The call doesn't read them for who is an agent: that is `isLocalAgent` on a
    // membership or an SFU identity, so a person they name stays a person (defect 4, adjacent). Another server's
    // `@assistant-…` is a person as well (ADR-0082's namespaces are ours alone).
    @Test(arguments: ["@bob:matrix.org", "@assistant-mallory:elsewhere.org"])
    func aPersonTheRoomsHintsNameAsAnAgentIsStillAPerson(userID: String) {
        let identity = "\(userID):DEVICE"
        let inputs = alone(with: [.init(identity: identity, isSpeaking: false, isAudioEnabled: true)],
                           memberships: [.init(userID: userID, deviceID: "DEVICE", identity: identity)])

        #expect(derive(inputs).participants.first { $0.userID == userID }?.role == .human)
        #expect(party(inputs).isHere)
        #expect(!party(inputs, chat: SpiralAssistantChat(joined: ["@alice:matrix.org", userID], hinted: [userID])).isHere, "no assistant")
    }

    /// Until the start knows whether it joins a call or begins one, a look says whom the call would be with and keeps nothing:
    /// a call begun after all has still to be answered.
    @Test
    func aLookBeforeTheStartKnowsWhetherItJoinsAnswersNothing() {
        var inputs = inputs()
        inputs.link = .up
        var folds = NativeCallFolds()
        _ = folds.look(at: inputs, now: 0)

        inputs.transportParticipants = []
        inputs.memberships = []
        inputs.isJoined = false
        let began = folds.look(at: inputs, now: 1000).look.party
        #expect(!began.isAnswered)
        #expect(!began.isOver)
        inputs.isJoined = true
        #expect(folds.look(at: inputs, now: 2000).look.party.isAnswered, "one joined was there before")
    }

    /// Before this device was connected, who has gone may be back in a moment: the look names the time to look again at.
    @Test
    func whoIsGoneBeforeTheConnectIsWaitedFor() {
        var inputs = NativeCallDerivationInputs()
        inputs.ownIdentity = "@alice:matrix.org:DEVICE"
        inputs.isJoined = true
        inputs.memberships = [.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: bobIdentity)]
        var folds = NativeCallFolds()
        _ = folds.look(at: inputs, now: 0)

        inputs.memberships = []
        let gone = folds.look(at: inputs, now: 1000)
        #expect(!gone.look.party.isOver)
        #expect(gone.nextLookAt == 9000)
        #expect(folds.look(at: inputs, now: 9000).look.party.isOver)

        // The first look over the link decides at once.
        var connected = folds
        inputs.link = .up
        #expect(connected.look(at: inputs, now: 9001).look.party.isOver)
    }
}
