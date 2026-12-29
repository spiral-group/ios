//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0063): the call screen's derived state as ONE
// PURE FUNCTION of ALL its inputs.
//
// Why: the previous design recomputed the roster, the listening state
// and the media subscriptions from scattered imperative triggers
// (`updateParticipants()` / `reconcileTrackSubscriptions()` sprinkled
// through every event handler plus cross-layer pokes). Every input
// source added by a slice needed its own set of manual triggers, and
// every forgotten trigger was a live defect the operator had to find by
// hand: the stale listening picker after an agent left, the frozen
// "Listening in …" header after a CAS disable, the missing Agent badge
// on a mid-call attach.
//
// Now: event handlers only WRITE INPUTS through the session's single
// `updateInputs` funnel; this module derives everything, always, on any
// input change. The "forgot to recompute" class of defects is gone by
// construction — there are no triggers left to forget.

import Foundation
import MatrixRustSDK

/// Every fact the derived call state depends on. All of it lives here —
/// if a future slice adds a new source of truth it MUST become an input
/// so the derivation stays total.
nonisolated struct NativeCallDerivationInputs: Equatable {
    /// MatrixRTC memberships — the roster's source of truth.
    var memberships: [MatrixRTCParticipant] = []
    /// Identities whose call membership ended during this call while their media is still on the SFU (bug S2):
    /// a kicked assistant's runtime takes a moment to hang up. Folded in by `departedIdentities(previous:inputs:)`.
    var departedIdentities: Set<String> = []
    /// The person on a group's stage (question 383), whose camera deserves the top layer.
    var stagedUserID: String?
    /// The call was there before this device: its ring was answered here, or it was joined. False for one begun here; nil while
    /// the start doesn't know yet (`settleWhetherTheJoinRings`).
    var isJoined: Bool?
    /// The chat of a call with nobody but assistants; nil in one with people.
    var chat: SpiralAssistantChat?
    /// What is known of which agents are the person's own (`OwnAgentIDs`).
    var ownAgents = SpiralOwnAgents.notRead
    /// Identities whose media key arrived (E2EE readiness).
    var identitiesWithKeys: Set<String> = []
    /// Identities whose frames stopped decrypting AFTER a key arrived —
    /// the transport's E2EE health signal. Presentation-only: the roster
    /// shows them waiting for encryption instead of silently connected.
    var identitiesWithEncryptionFailure: Set<String> = []
    /// The transport's own connection, as it says it (AGENT-PLATFORM, 1.0.5): a reconnect empties the SFU's roster and
    /// nobody left. Read before and after the participants, so an emptied roster never comes with a link still up.
    var link: SpiralCallLink = .connecting
    /// The transport's remote peers (SFU presence + speaking/mute).
    var transportParticipants: [NativeCallTransportParticipant] = []
    /// Every remote audio publication (translation routing + liveness).
    var transportTracks: [NativeCallTransportTrack] = []
    var isLocalSpeaking = false
    /// G10 — the transport reports our link degraded.
    var localConnectionQuality: NativeCallConnectionQuality = .unknown
    var isMicrophoneEnabled = true
    /// Whether OUR camera publishes. Read from the engine on every input
    /// write, never from the last request.
    var isCameraEnabled = false
    /// AGENT-PLATFORM (1.0.5): our camera is off only because the call can't be seen (`NativeCallVisibility`). It is
    /// still the person's camera, so the call stays a video call (`hasActiveVideo`) while it is paused.
    var isCameraPausedUnseen = false
    /// Brief 0068: we put the call on hold — our own row/tile must say so
    /// rather than "muted", which is what the muted publication underneath
    /// would otherwise read as.
    var isLocalOnHold = false
    /// Brief 0068 Slice 2: the hold is CallKit's (a second Spiral call is
    /// active and shares the one audio engine), so nothing of this call may
    /// play — the subscription plan empties. An audio-session interruption
    /// (a GSM call) leaves the plan alone: its engine is already parked by
    /// the deactivation, and a full unsubscribe/re-subscribe walk would only
    /// delay the audio coming back.
    var holdSilencesMedia = false
    /// The identity the transport assigned us; nil until connected.
    var transportLocalIdentity: String?
    /// Our MatrixRTC identity (`<mxid>:<device>`).
    var ownIdentity = ""
    /// The user's personal listening switch (client-only, per call).
    var listeningChoice: NativeCallListeningChoice = .original
    var isRoomEncrypted = false

    /// Our Matrix user, by our membership where there is one.
    var ownUserID: String {
        memberships.last { $0.identity == ownIdentity }?.userID ?? spiralCallUserOfIdentity(identity: ownIdentity)
    }

    /// Everybody on the SFU, for whom the call is with (`spiral_call_party`): the departed too, whose membership ended. A
    /// membership can blip (a spuriously fired delayed leave, published again a moment later), and that mustn't end a call
    /// whose other side is still talking.
    var connections: [SpiralCallConnection] {
        let membershipsByIdentity = Dictionary(memberships.map { ($0.identity, $0) }) { _, latest in latest }
        return transportParticipants.map { participant in
            SpiralCallConnection(userId: membershipsByIdentity[participant.identity]?.userID ?? spiralCallUserOfIdentity(identity: participant.identity),
                                 isLivekitAgent: participant.isAgent,
                                 hasLiveMedia: participant.isAudioEnabled || participant.isCameraEnabled || participant.isSpeaking,
                                 isAuthorized: NativeCallStateDerivation.isMediaAuthorized(identity: participant.identity,
                                                                                           membershipsByIdentity: membershipsByIdentity,
                                                                                           identitiesWithKeys: identitiesWithKeys,
                                                                                           isRoomEncrypted: isRoomEncrypted))
        }
    }
}

/// The media-subscription half of the derived state: enough to decide,
/// per track, whether it should be subscribed. Pure and Equatable so
/// the executor can skip a no-op application.
/// Identifies one publication for exclusion decisions. Deliberately not
/// `NativeCallTransportTrack`, whose `isSubscribed` flips as the plan is
/// applied and would make the key unstable.
nonisolated struct NativeCallTrackKey: Hashable {
    let identity: String
    // periphery:ignore - used via the synthesized Hashable conformance
    let trackID: String
    let name: String
}

nonisolated struct NativeCallSubscriptionPlan: Equatable {
    let authorizedIdentities: Set<String>
    // periphery:ignore - used via the synthesized Equatable conformance
    /// EVERY publication currently on the SFU, subscribed or not.
    ///
    /// The plan is desired state and the executor skips a plan equal to the
    /// applied one — so without the publication set, a lane published AFTER
    /// the plan settled produced an identical plan and was never subscribed.
    /// That is exactly when a per-speaker translation lane appears (the
    /// agent joins, then publishes the lane when it first airs), which made
    /// the agent audible in the recording and silent in the call while its
    /// wave — driven by the server's speaking signal, not by subscriptions
    /// — kept moving. Found on a device, 2026-08-21.
    let publications: Set<NativeCallTrackKey>
    /// The language heard; nil is the original.
    let channel: String?
    /// The participants that publish an agent document, by identity, as Rust reads them: a translation track plays only
    /// while its publisher's own document lists it (ADR-0094 A.6). A track name proves nothing, anyone in the call can
    /// publish `lt:uk:@victim`.
    let agents: [String: SpiralCallParticipant]
    /// The gain of every remote audio track by its SID (Rust's `track_gains`), which the transport writes exactly: full,
    /// quiet under a translation this device hears, or silent for a track it doesn't play.
    let trackGains: [String: Float]
    /// Identities whose video this device wants to receive. Video is
    /// expensive, so it is subscribed for what is actually on screen — in a
    /// 1:1 that is simply every authorized peer.
    let visibleVideoIdentities: Set<String>
    /// The staged person's devices in a group (question 383): the top layer for them, the lowest for the strip.
    /// Empty without a stage, and the quality follows the number of videos instead.
    let stagedVideoIdentities: Set<String>
    let ownUserID: String
    let isRoomEncrypted: Bool

    /// Whether this device leaves the track alone. Read against the track itself, not a list in the plan: a track
    /// published after the plan was derived is judged by the same walk that meets it.
    func isTrackExcluded(_ track: NativeCallTransportTrack) -> Bool {
        switch track.kind {
        case .audio: audioVerdict(track) != .play
        case .video: isUnencrypted(track) || !visibleVideoIdentities.contains(track.identity)
        }
    }

    /// AGENT-PLATFORM (1.0.5, SDK spiral.10): Rust's, one for both apps: media the server declares unencrypted in an
    /// encrypted call, a lane its publisher's document doesn't list, one's own lane, another language's.
    private func audioVerdict(_ track: NativeCallTransportTrack) -> SpiralCallAudioVerdict {
        spiralCallAudioTrack(name: track.name,
                             isScreenShareAudio: track.source == .screenShareAudio,
                             publisher: agents[track.identity],
                             channel: channel,
                             ownUserId: ownUserID,
                             isCallEncrypted: isRoomEncrypted,
                             isTrackEncrypted: track.isEncrypted)
    }

    /// An encrypted call plays encrypted media only, video too (operator 2026-12-21 «Спільне правило»).
    /// `isRoomEncrypted` is what the transport was set up with at the call's start: the flow resolves the room's state
    /// first and takes a still-unknown one as encrypted (`NativeCallConfiguration.isCallEncrypted`).
    private func isUnencrypted(_ track: NativeCallTransportTrack) -> Bool {
        spiralCallMediaIsUnencrypted(isCallEncrypted: isRoomEncrypted, isTrackEncrypted: track.isEncrypted)
    }

    /// What the log says about the track. Never its identity or name: a lane's name carries its speaker and language.
    func logLine(for track: NativeCallTransportTrack) -> String {
        let verdict = if !authorizedIdentities.contains(track.identity) {
            "refused (unauthorized)"
        } else if isUnencrypted(track) {
            "refused (unencrypted)"
        } else if track.kind == .audio, audioVerdict(track) == .stale {
            "refused (stale)"
        } else if isTrackExcluded(track) {
            "refused (policy)"
        } else {
            "allowed"
        }
        return "Call media \(verdict): \(track.kind) \(track.trackID)"
    }
}

nonisolated struct NativeCallDerivedState: Equatable {
    let participants: [NativeCallParticipant]
    let listening: SpiralCallListening
    let subscriptionPlan: NativeCallSubscriptionPlan
    /// Whether anybody currently publishes camera video. This drives live
    /// presentation and audio-session mode; call intent remains per-member.
    let hasActiveVideo: Bool
    /// Slice 5 — what a video call renders, in tile order (us last, so the
    /// local preview sits on top of the remote picture). Derived here rather
    /// than assembled in the view so the "which stream belongs to whom"
    /// decision is testable and has ONE owner.
    let videoTiles: [NativeCallVideoTile]
    /// The agents' published state documents, verbatim, by identity. An
    /// attach, a detach and every applied reconfigure rewrite this — which is
    /// exactly when the Agent Center's REST snapshot goes stale. Attributes
    /// are the canonical live register (ADR-0071 D8); the panel's controls,
    /// catalogs and candidates still come from REST, so this says WHEN to
    /// re-read, never WHAT to show.
    let agentStateDocuments: [String: String]
    /// The call's agents, in one value (see `NativeCallAgents`).
    let agents: NativeCallAgents
    /// The live link-quality ladder: the meta line's signal bars, and
    /// G10's "Poor connection" note when it degrades.
    let connectionQuality: NativeCallConnectionQuality
}

/// Every live fact the call shows of its agents. One value, so a document's change and a speaking change cannot race
/// each other out of order. THE live register: the presentation reads agents from here, never from REST.
nonisolated struct NativeCallAgents: Equatable {
    /// Who is effectively in the call, with the agents' documents and the languages people publish (Rust's
    /// `spiral_call_roster`). A reconnect hides the agents and nobody left, so whatever the call shows reads this, never
    /// the SFU's own roster.
    var roster = SpiralCallRoster.empty
    /// Agents audibly producing sound right now, live. The wave is `claimed ∧ speaking`: the runtime squelches
    /// between-utterance silence, so the speaking envelope IS "the interpreter airs now", in both translation styles.
    /// Never a timer.
    var speaking: Set<String> = []
    /// Somebody the call is with has answered it, once and for good, by Rust's `spiral_call_party` and nothing else: until
    /// then an assistant waits, whatever its document says, unless that says it records.
    var isAnswered = false
}

/// Whom a call in a chat with nobody but assistants is with, Rust's `spiral_call_party`: the chat's agents who aren't the
/// person's, and only where there is none, their own. One's own beside somebody else's is a helper brought there once. It may
/// change until the chat's members and the person's own agents are read, and not once it is answered after that.
nonisolated struct NativeCallParty: Equatable {
    /// Empty in a call with people.
    var agents: [String] = []
    /// The call is with one's own assistant and no other agent is in the chat, so it is the assistant's page (question 383).
    /// False while nothing says so: only the ordinary call's screen can remove an agent.
    var areOwn = false
}

nonisolated enum NativeCallStateDerivation {
    /// The whole derived state, in named passes over the inputs and Rust's look at them. Each pass is a pure function, so
    /// a reader can follow one concern at a time and the compiler keeps them honest.
    static func derive(_ allInputs: NativeCallDerivationInputs, look: NativeCallLook) -> NativeCallDerivedState {
        let inputs = withoutDeparted(allInputs)
        let membershipsByIdentity = Dictionary(inputs.memberships.map { ($0.identity, $0) }) { _, latest in latest }
        let ownUserID = inputs.ownUserID
        let agentUserIDs = Set(look.roster.agents)
        let listening = look.listening
        let authorized = deriveAuthorized(inputs, membershipsByIdentity: membershipsByIdentity)
        let plan = deriveSubscriptionPlan(inputs,
                                          authorized: authorized,
                                          listening: listening,
                                          membershipsByIdentity: membershipsByIdentity,
                                          ownUserID: ownUserID)
        let participants = deriveRoster(inputs,
                                        membershipsByIdentity: membershipsByIdentity,
                                        agentUserIDs: agentUserIDs,
                                        translatedSpeakers: Set(listening.covered.keys))
        let videoTiles = deriveVideoTiles(inputs, participants: participants)
        let agentStateDocuments = inputs.transportParticipants.reduce(into: [String: String]()) { documents, participant in
            documents[participant.identity] = agentUserIDs.contains(userID(of: participant.identity, in: membershipsByIdentity)) ? participant.agentState : nil
        }

        return NativeCallDerivedState(participants: participants,
                                      listening: listening,
                                      subscriptionPlan: plan,
                                      hasActiveVideo: participants.contains(where: \.isVideoEnabled) || inputs.isCameraPausedUnseen,
                                      videoTiles: videoTiles,
                                      agentStateDocuments: agentStateDocuments,
                                      agents: NativeCallAgents(roster: look.roster,
                                                               speaking: speakingAgents(inputs, agentUserIDs: agentUserIDs, membershipsByIdentity: membershipsByIdentity),
                                                               isAnswered: look.party.isAnswered),
                                      connectionQuality: inputs.localConnectionQuality)
    }

    // MARK: - Passes

    /// Bug S2: someone whose call membership ended is out of the call at once, though their client takes a
    /// moment to leave the SFU. Every pass reads the remaining media only; whether the call goes on without them is Rust's
    /// (`connections`).
    private static func withoutDeparted(_ inputs: NativeCallDerivationInputs) -> NativeCallDerivationInputs {
        guard !inputs.departedIdentities.isEmpty else { return inputs }
        var inputs = inputs
        inputs.transportParticipants.removeAll { inputs.departedIdentities.contains($0.identity) }
        inputs.transportTracks.removeAll { inputs.departedIdentities.contains($0.identity) }
        return inputs
    }

    private static func speakingAgents(_ inputs: NativeCallDerivationInputs,
                                       agentUserIDs: Set<String>,
                                       membershipsByIdentity: [String: MatrixRTCParticipant]) -> Set<String> {
        Set(inputs.transportParticipants.filter(\.isSpeaking).map { userID(of: $0.identity, in: membershipsByIdentity) })
            .intersection(agentUserIDs)
    }

    /// Bug S2: the identities whose call membership ended while their media lingers on the SFU. The SDK counts
    /// only joined members of the room, so a kick takes the assistant's membership out at once; its LiveKit
    /// participant stays until its runtime hangs up, and an agent kind on the SFU is otherwise shown before its
    /// membership arrives. A membership that comes back, or media that leaves the SFU, ends the entry.
    static func departedIdentities(previous: NativeCallDerivationInputs,
                                   inputs: NativeCallDerivationInputs) -> Set<String> {
        let current = Set(inputs.memberships.map(\.identity))
        let ended = Set(previous.memberships.map(\.identity)).subtracting(current)
        let onTransport = Set(inputs.transportParticipants.map(\.identity))
        return previous.departedIdentities.union(ended).subtracting(current).intersection(onTransport)
    }

    private static func deriveAuthorized(_ inputs: NativeCallDerivationInputs,
                                         membershipsByIdentity: [String: MatrixRTCParticipant]) -> Set<String> {
        Set(inputs.transportParticipants
            .map(\.identity)
            .filter { identity in
                isMediaAuthorized(identity: identity,
                                  membershipsByIdentity: membershipsByIdentity,
                                  identitiesWithKeys: inputs.identitiesWithKeys,
                                  isRoomEncrypted: inputs.isRoomEncrypted)
            })
    }

    private static func deriveSubscriptionPlan(_ inputs: NativeCallDerivationInputs,
                                               authorized allAuthorized: Set<String>,
                                               listening: SpiralCallListening,
                                               membershipsByIdentity: [String: MatrixRTCParticipant],
                                               ownUserID: String) -> NativeCallSubscriptionPlan {
        // Brief 0068 Slice 2: held behind another Spiral call, nothing of
        // this one may play — the two share the one audio engine. Video too:
        // bandwidth for nothing. The resume re-derives.
        let authorized: Set<String> = inputs.holdSilencesMedia ? [] : allAuthorized
        // Duplicate-tolerant: this is a pure function over externally
        // supplied arrays, and `uniqueKeysWithValues` would TRAP on a
        // repeated identity rather than degrade.
        let userIDByIdentity = Dictionary(inputs.transportParticipants.map { participant in
            (participant.identity, userID(of: participant.identity, in: membershipsByIdentity))
        }) { _, latest in latest }

        // Slice 5: every authorized peer that publishes a camera is on
        // screen in a 1:1 and in a small group, so visibility is simply
        // authorization. A larger group would narrow this to the tiles the
        // layout actually shows — the plan is the place that decides.
        let visibleVideoIdentities = Set(inputs.transportTracks
            .filter { $0.kind == .video && authorized.contains($0.identity) }
            .map(\.identity))

        let publications = Set(inputs.transportTracks.map {
            NativeCallTrackKey(identity: $0.identity, trackID: $0.trackID, name: $0.name)
        })

        // Silent: who speaks now changes no track's verdict, so it must not make a new plan.
        let agents = inputs.transportParticipants.filter { $0.agentState != nil }.reduce(into: [String: SpiralCallParticipant]()) { agents, participant in
            var agent = participant.rustValue
            agent.isSpeaking = false
            agents[participant.identity] = agent
        }

        return NativeCallSubscriptionPlan(authorizedIdentities: authorized,
                                          publications: publications,
                                          channel: listening.channel,
                                          agents: agents,
                                          trackGains: Dictionary(listening.trackGains.map { ($0.sid, $0.gain) }) { _, latest in latest },
                                          visibleVideoIdentities: visibleVideoIdentities,
                                          stagedVideoIdentities: inputs.stagedUserID.map { staged in
                                              visibleVideoIdentities.filter { userIDByIdentity[$0] == staged }
                                          } ?? [],
                                          ownUserID: ownUserID,
                                          isRoomEncrypted: inputs.isRoomEncrypted)
    }

    private static func deriveRoster(_ inputs: NativeCallDerivationInputs,
                                     membershipsByIdentity: [String: MatrixRTCParticipant],
                                     agentUserIDs: Set<String>,
                                     translatedSpeakers: Set<String>) -> [NativeCallParticipant] {
        let localIdentity = inputs.transportLocalIdentity ?? inputs.ownIdentity
        let localUserID = userID(of: localIdentity, in: membershipsByIdentity)
        var participants = [NativeCallParticipant(id: localIdentity,
                                                  userID: localUserID,
                                                  role: .human,
                                                  mediaState: .connected,
                                                  isSpeaking: inputs.isLocalSpeaking,
                                                  isAudioEnabled: inputs.isMicrophoneEnabled,
                                                  isLocal: true,
                                                  isVideoEnabled: inputs.isCameraEnabled,
                                                  isOnHold: inputs.isLocalOnHold)]

        let remoteByIdentity = Dictionary(inputs.transportParticipants.map { ($0.identity, $0) }) { _, latest in latest }
        let activeVideoIdentities = Set(inputs.transportTracks
            .filter { $0.kind == .video && !$0.isMuted }
            .map(\.identity))
        // Refused media reads as frames that don't decrypt: waiting for encryption, never silently connected.
        // AGENT-PLATFORM (1.0.5, R-B): Rust's rule, as the plan's.
        let unencryptedIdentities = Set(inputs.transportTracks
            .filter { spiralCallMediaIsUnencrypted(isCallEncrypted: inputs.isRoomEncrypted, isTrackEncrypted: $0.isEncrypted) }
            .map(\.identity))
        var membershipsByUserID = Dictionary(grouping: inputs.memberships.filter { membership in
            membership.userID != localUserID
        }, by: \.userID)

        // An agent can be in the call before its membership syncs, or without its media while the call reconnects: who is
        // an agent, and still effectively here, is Rust's to say. Nobody else is surfaced before authorization.
        for agent in agentUserIDs where agent != localUserID && membershipsByUserID[agent] == nil {
            let identities = inputs.transportParticipants.map(\.identity).filter { userID(of: $0, in: membershipsByIdentity) == agent }
            membershipsByUserID[agent] = (identities.isEmpty ? [agent] : identities).map { .init(userID: agent, deviceID: "", identity: $0) }
        }

        participants += membershipsByUserID.map { userID, memberships in
            let ordered = memberships.sorted { $0.identity < $1.identity }
            let representative = ordered.first { activeVideoIdentities.contains($0.identity) }
                ?? ordered.first { remoteByIdentity[$0.identity]?.isSpeaking == true }
                ?? ordered.first { remoteByIdentity[$0.identity] != nil }
                ?? ordered[0]
            let media = ordered.compactMap { remoteByIdentity[$0.identity] }
            let hasHealthyMedia = ordered.contains { membership in
                remoteByIdentity[membership.identity] != nil
                    && (!inputs.isRoomEncrypted
                        || inputs.identitiesWithKeys.contains(membership.identity)
                        && !inputs.identitiesWithEncryptionFailure.contains(membership.identity)
                        && !unencryptedIdentities.contains(membership.identity))
            }
            let mediaState: NativeCallParticipant.MediaState = if media.isEmpty {
                .connecting
            } else if !hasHealthyMedia {
                .waitingForKeys
            } else {
                .connected
            }

            // A held peer (Brief 0068): every device of theirs announced a
            // hold — silence is not speech, a dark camera is not video.
            let isOnHold = !media.isEmpty && media.allSatisfy(\.isOnHold)
            let isReconnecting = !media.isEmpty && media.allSatisfy { $0.connectionQuality == .lost }
            return NativeCallParticipant(id: representative.identity,
                                         userID: userID,
                                         role: agentUserIDs.contains(userID) ? .agent : .human,
                                         mediaState: mediaState,
                                         isSpeaking: !isOnHold && media.contains(where: \.isSpeaking),
                                         isAudioEnabled: media.contains(where: \.isAudioEnabled),
                                         isLocal: false,
                                         isTranslated: translatedSpeakers.contains(userID),
                                         isVideoEnabled: !isOnHold
                                             && (media.contains(where: \.isCameraEnabled)
                                                 || ordered.contains { activeVideoIdentities.contains($0.identity) }),
                                         isOnHold: isOnHold,
                                         isReconnecting: isReconnecting)
        }.sorted { $0.userID < $1.userID }
        return participants
    }

    /// Pairs each participant with the stream to draw for them.
    ///
    /// A participant whose camera is off still gets a tile — the call shows
    /// who is there, and a muted camera is a state, not an absence. Remote
    /// tiles come first so the local preview can be laid on top.
    private static func deriveVideoTiles(_ inputs: NativeCallDerivationInputs,
                                         participants: [NativeCallParticipant]) -> [NativeCallVideoTile] {
        let videoTracksByIdentity = Dictionary(grouping: inputs.transportTracks.filter {
            // AGENT-PLATFORM (1.0.5, R-B): Rust's rule, the same for video as for audio.
            $0.kind == .video && $0.isSubscribed && !$0.isMuted
                && !spiralCallMediaIsUnencrypted(isCallEncrypted: inputs.isRoomEncrypted, isTrackEncrypted: $0.isEncrypted)
        }, by: \.identity)

        return participants
            // G1 — an agent is never a tile. It is disclosed by the capsule
            // and the Agent Center; a tile would make it a peer on screen.
            .filter { $0.role != .agent }
            .sorted { !$0.isLocal && $1.isLocal }
            .map { participant in
                guard participant.isVideoEnabled else {
                    return NativeCallVideoTile(participant: participant, source: nil)
                }
                if participant.isLocal {
                    return NativeCallVideoTile(participant: participant,
                                               source: .init(identity: participant.id, trackID: "", isLocal: true))
                }
                let tracks = videoTracksByIdentity[participant.id] ?? []
                guard let track = tracks.first(where: { $0.source == .screenShareVideo })
                    ?? tracks.first(where: { $0.source == .camera })
                    ?? tracks.first else {
                    // Camera reported on, publication not seen yet: render
                    // the placeholder rather than an empty frame.
                    return NativeCallVideoTile(participant: participant, source: nil)
                }
                return NativeCallVideoTile(participant: participant,
                                           source: .init(identity: track.identity,
                                                         trackID: track.trackID,
                                                         isLocal: false,
                                                         source: track.source),
                                           isStreamPaused: track.isStreamPaused)
            }
    }

    /// Membership + (for E2EE rooms) an arrived media key.
    static func isMediaAuthorized(identity: String,
                                  membershipsByIdentity: [String: MatrixRTCParticipant],
                                  identitiesWithKeys: Set<String>,
                                  isRoomEncrypted: Bool) -> Bool {
        guard membershipsByIdentity[identity] != nil else { return false }
        return !isRoomEncrypted || identitiesWithKeys.contains(identity)
    }

    /// The user behind a call identity: by its membership, else by the identity's own shape (Rust's rule).
    private static func userID(of identity: String, in membershipsByIdentity: [String: MatrixRTCParticipant]) -> String {
        membershipsByIdentity[identity]?.userID ?? spiralCallUserOfIdentity(identity: identity)
    }
}
