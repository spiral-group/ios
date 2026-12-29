//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import AVFoundation
import Combine
import Foundation
import MatrixRustSDK
import UIKit

// AGENT-PLATFORM (Brief 0063): the single owner of a native call.
//
// It composes the MatrixRTC protocol session (membership, SFU authorization,
// media keys) with the LiveKit media transport, and leaves the audio session
// itself to CallKit: the media engine is only allowed to run inside a CallKit
// activation window.

enum NativeCallSessionState: Equatable {
    case connecting
    /// Outgoing only: the room has been notified and we are waiting for a
    /// remote participant to join.
    case ringing
    case connected
    /// G10 — a system audio interruption (a GSM call) took the session; the
    /// call resumes when it ends. Info, never critical — nothing is broken.
    case onHold
    case reconnecting
    case ended(reason: NativeCallEndReason)
}

extension NativeCallSessionState {
    /// Whether a hold means anything from this state.
    ///
    /// `.connected` is the obvious one. `.connecting` and `.reconnecting`
    /// are the ones that were missing and that matter more: both are about
    /// to take an audio route, so an interruption there is the difference
    /// between a call that resumes and a call that reports itself live with
    /// no audio (audit A5-5).
    ///
    /// Terminal states are excluded — holding something already ended is
    /// meaningless — and `.onHold` is excluded because holding twice would
    /// overwrite the state we are meant to restore.
    ///
    /// `.ringing` is excluded deliberately rather than by oversight. It is
    /// an outgoing call waiting for a remote to join, so it can transition
    /// to `.connected` on its own at any moment; restoring a remembered
    /// `.ringing` after an interruption could then undo a join that landed
    /// while we were held. Getting that right needs the two transitions to
    /// be ordered against each other, which is more than this repair is
    /// for.
    var canBeHeld: Bool {
        switch self {
        case .connecting, .connected, .reconnecting:
            true
        default:
            false
        }
    }
}

enum NativeCallEndReason: Equatable {
    case userHungUp
    case remoteEnded
    case declined
    case unanswered
    /// Phase 4 — every other human left a group call. An agent alone does
    /// not hold a conference open (`18 · Call states`).
    case everyoneLeft
    /// The transport dropped and could not re-establish itself in time.
    case connectionLost
    case failed(NativeCallFailure)

    /// The tone confirming how the call finished, matching what phone users
    /// expect: an end beep for a conversation, a busy cue for a refusal.
    var endTone: NativeCallTone? {
        switch self {
        case .userHungUp, .remoteEnded, .connectionLost, .everyoneLeft: .ended
        case .declined, .unanswered: .busy
        case .failed: nil
        }
    }
}

/// Why a call could not be placed or carried on — named, so the alert that
/// reports it is localised like every other call surface (the messages
/// used to be English literals on the reason).
enum NativeCallFailure: Equatable {
    case couldNotJoin
    /// AGENT-PLATFORM (1.0.4, the ring bound): the join couldn't reach the room in time — its members unread, its
    /// ring not started, or the SDK silent past the ceiling. Not the SFU's `couldNotConnect`.
    case couldNotConnectToCall
    /// The same, for a person answering or joining a call already running: they didn't start one.
    case couldNotConnectToJoin
    /// AGENT-PLATFORM (1.0.5, SDK spiral.5/.6): the ring wasn't placed, over the one person Rust named. The screen
    /// words it (it knows the name) and offers to set them aside and call again.
    case ringRefused(NativeCallRingRefusal)
    /// AGENT-PLATFORM (1.0.5): the ring wasn't placed: its key couldn't be shared.
    case ringKeysNotShared
    case serverUnreachable
    case couldNotConnect
    case audioReset
    case disconnected

    /// Why a join failed, as the call says it. AGENT-PLATFORM (1.0.5): a refused ring is said with its person.
    init(joinError: MatrixRTCSessionError, notifyRoom: Bool) {
        self = switch joinError {
        // The starter's words only for the one who starts the call (a fresh call included).
        case .joinConnection: notifyRoom ? .couldNotConnectToCall : .couldNotConnectToJoin
        case .ringRefused(let refusal): .ringRefused(refusal)
        case .ringKeysNotShared: .ringKeysNotShared
        case .roomInvalid, .sdkError: .couldNotJoin
        }
    }

    var localizedDescription: String {
        switch self {
        case .couldNotJoin: UntranslatedL10n.screenNativeCallFailureJoin
        case .couldNotConnectToCall: UntranslatedL10n.screenNativeCallFailureJoinConnection
        case .couldNotConnectToJoin: UntranslatedL10n.screenNativeCallFailureJoiningConnection
        // The screen names the person (`NativeCallScreenViewModel.ringRefusedAlert`); this is the words without a name.
        case .ringRefused, .ringKeysNotShared: UntranslatedL10n.screenNativeCallRingRefusedKeys
        case .serverUnreachable: UntranslatedL10n.screenNativeCallFailureServer
        case .couldNotConnect: UntranslatedL10n.screenNativeCallFailureConnect
        case .audioReset: UntranslatedL10n.screenNativeCallFailureAudioReset
        case .disconnected: UntranslatedL10n.screenNativeCallFailureDisconnected
        }
    }
}

@MainActor
protocol NativeCallSessionDelegate: AnyObject {
    func nativeCallSession(_ session: NativeCallSession, didChangeState state: NativeCallSessionState)
    func nativeCallSession(_ session: NativeCallSession, didChangeParticipants participants: [NativeCallParticipant])
    /// The join rang the room; declines for this notification mean the callee
    /// refused the call.
    func nativeCallSession(_ session: NativeCallSession, didSendRingNotification eventID: String)
    /// The produced-translation union or the user's listening choice
    /// changed (Brief 0063 Slice 4) — the picker re-renders.
    func nativeCallSession(_ session: NativeCallSession, didChangeListening listening: SpiralCallListening)
    /// Slice 5 — who is on screen and which stream belongs to them.
    func nativeCallSession(_ session: NativeCallSession, didChangeVideoTiles tiles: [NativeCallVideoTile])
    /// An agent attached, left, or the runtime applied a reconfigure — the
    /// Agent Center's REST snapshot is stale (ADR-0071 D8).
    func nativeCallSessionDidChangeAgentState(_ session: NativeCallSession)
    /// Phase 1 — the call's agents changed, by their documents, the languages people publish or who speaks (see
    /// `NativeCallAgents`): everything the call shows of its assistants reads this.
    func nativeCallSession(_ session: NativeCallSession, didChangeAgents agents: NativeCallAgents)
    /// Whom the call is with, in a chat with nobody but assistants; told before anything else of the same moment.
    func nativeCallSession(_ session: NativeCallSession, didChangeParty party: NativeCallParty)
    /// Camera video is live for at least one participant.
    func nativeCallSession(_ session: NativeCallSession, didChangeActiveVideo hasActiveVideo: Bool, isSpeakerEnabled: Bool)
    /// The transport's link-quality verdict changed — the meta line's
    /// signal bars render the ladder, G10's note reads its low end.
    func nativeCallSession(_ session: NativeCallSession, didChangeConnectionQuality quality: NativeCallConnectionQuality)
    /// A video call's camera could not start at connect time and the call
    /// went on as audio (audit T3). The screen owes the user that sentence —
    /// silence here meant "asked for video, got audio, no explanation" — and
    /// the camera button remains the retry. Never for a camera iOS doesn't
    /// allow (1.0.5): that is said at a tap on its button alone. Default
    /// no-op: only the call screen has a face to say it with.
    func nativeCallSessionDidDowngradeToAudio(_ session: NativeCallSession)
}

extension NativeCallSessionDelegate {
    func nativeCallSession(_ session: NativeCallSession, didChangeParty party: NativeCallParty) { }
    func nativeCallSessionDidDowngradeToAudio(_ session: NativeCallSession) { }
}

/// A participant as rendered by the call UI.
nonisolated struct NativeCallParticipant: Identifiable, Hashable {
    /// Agents are derived into the roster so presence, subscriptions and the
    /// agent block can all read one list — but they are NEVER rendered among
    /// the humans (plan §5.1). The screen filters on this role; disclosure is
    /// the header count, the agent block and the Agent Center.
    enum Role: Hashable {
        case human
        case agent
    }

    /// Where this participant's media stands, derived from the one native
    /// snapshot: MatrixRTC membership first, LiveKit transport and media keys
    /// layered on top.
    enum MediaState: Hashable {
        /// An active MatrixRTC membership exists but their transport has not
        /// reached the SFU yet.
        case connecting
        /// The transport is up but this room is encrypted and their media key
        /// has not arrived, so nothing they send can be decrypted yet.
        case waitingForKeys
        case connected
    }

    let id: String
    let userID: String
    let role: Role
    let mediaState: MediaState
    let isSpeaking: Bool
    let isAudioEnabled: Bool
    let isLocal: Bool
    /// B4: a Live agent covers this speaker — their raw voice is quiet under
    /// the translation on this device — and the row shows a translate marker
    /// so the eyes agree with the ears. Always false for agents and the
    /// local user.
    var isTranslated = false
    /// Slice 5: an unmuted camera publication exists for this participant.
    /// A camera is muted rather than unpublished while it is off, so this
    /// is what decides whether a tile renders video or an avatar.
    var isVideoEnabled = false
    /// Brief 0068 Slice 1: the peer announced a hold (or, for the local
    /// participant, we did). Never speaking, never counted as live video
    /// while this is true; the row and the tile say "On hold" instead of
    /// "muted".
    var isOnHold = false
    /// Brief 0068 Slice 3: the SFU lost this peer's link (every device of
    /// theirs). Their row and tile say "Reconnecting…" — the reason their
    /// picture went dark or their voice cut out.
    var isReconnecting = false

    /// AGENT-PLATFORM (1.0.5): what every microphone mark asks. Before their media is here, and under a hold, a microphone that
    /// isn't on says nothing about the person.
    var isMuted: Bool {
        mediaState == .connected && !isOnHold && !isAudioEnabled
    }
}

/// AGENT-PLATFORM (1.0.5): what a call's start is to do with the microphone and the camera, as the person last asked while it
/// was connecting. The transport has neither yet, so a change then would be lost and the start would turn them on after it.
nonisolated struct NativeCallStartIntent {
    enum Step {
        case waiting
        case starting
        case done
    }

    /// Nil once the start has got to it. A call answered on a locked phone can be muted before its session has begun.
    var microphone: Bool? = true
    var isMicrophoneStartedMuted = false
    /// Nil: as the kind of call says.
    var camera: Bool?
    var cameraStep = Step.waiting
}

/// AGENT-PLATFORM (1.0.5): what was last asked of the microphone or of the camera, for as long as it hasn't landed: until then
/// the engine says what was before. A hold that begins meanwhile gives back what was wished, not what the engine says.
private nonisolated struct MediaAsk {
    private(set) var isOn: Bool?
    private var number = 0

    mutating func begin(_ isOn: Bool) -> Int {
        self.isOn = isOn
        number += 1
        return number
    }

    /// It has landed or failed. A newer one goes on.
    mutating func end(_ ask: Int) {
        if isNewest(ask) { isOn = nil }
    }

    func isNewest(_ ask: Int) -> Bool {
        ask == number
    }
}

/// AGENT-PLATFORM (1.0.5): iOS's question for the camera.
private struct CameraQuestion {
    /// The camera is wished for and nobody was asked for it yet: off until the question is answered.
    var isWaitedFor = false
    /// The question while it is up.
    var answer: Task<Bool, Never>?
}

@MainActor
final class NativeCallSession: NSObject {
    private let rtcSession: MatrixRTCSessionProtocol
    /// Read by the screen for the connecting detail line ("Setting up
    /// encryption" only when there is encryption to set up).
    let isRoomEncrypted: Bool
    /// Whether the join notifies the room: the flow's call, except that a
    /// join of a room's call nobody else is in starts a fresh call instead
    /// (`start()`).
    private var notifyRoom: Bool
    /// Answering a ring, not joining a call already running in the room.
    /// Both join without notifying; only a group join may then wait alone
    /// for others (operator question 94).
    private let isAnswer: Bool
    private let configuration: NativeCallConfiguration
    /// "My language" for this device's membership (ADR-0094 A.1): sent with the join, republished when it changes.
    private var language: String?
    /// The language the published membership actually carries: what was sent with the join, then the last republish
    /// that landed. Nil before the join and after the leave.
    private var publishedLanguage: String?
    /// The membership is published: a language change republishes it rather than waiting for the join.
    private var isMembershipPublished = false
    /// Counts the joins this start made and the ones it gave up on: a join's answer counts only while it is the newest.
    private var joinAttempt = 0
    /// A republish is on the wire: a change made meanwhile goes when it returns.
    private var isRepublishingLanguage = false
    /// A failed republish is sent again after this, doubling up to `languageRetryLimit` times while in the call.
    private let languageRetryDelay: Duration
    /// AGENT-PLATFORM (1.0.5): whether the app is in front; a camera that fails to come back outside it stays paused.
    private let isAppActive: @MainActor () -> Bool
    /// AGENT-PLATFORM (1.0.5): how long after it comes on outside the app the camera must be capturing.
    private let cameraCaptureCheckDelay: Duration
    private let cameraPauseRetryDelay: Duration
    /// AGENT-PLATFORM (1.0.5): the turn a look at the camera waits (`scheduleCameraStep`); tests decide whose ends first.
    private let cameraTurn: @MainActor () async -> Void
    /// How long the end cue plays before the teardown; nil for the cue's own length.
    private let endToneDuration: Duration?
    private var languageRetryAttempt = 0
    @CancellableTask private var languageRetryTask: Task<Void, Never>?
    /// ALL inputs the derived state depends on — mutated ONLY through
    /// `updateInputs`, which re-derives everything on every change.
    private var inputs = NativeCallDerivationInputs()
    /// The memories of Rust's rules, and what they last said of `inputs`.
    private var folds = NativeCallFolds()
    private var look = NativeCallLook()
    /// The last applied subscription plan; a derivation that produces the
    /// same plan skips the transport round-trip.
    /// The plan the transport has actually accepted.
    private var appliedSubscriptionPlan: NativeCallSubscriptionPlan?
    /// The newest plan the derivation produced; the worker converges on it.
    private var desiredSubscriptionPlan: NativeCallSubscriptionPlan?
    /// Matches the `m.rtc.notification` lifetime so the caller stops ringing
    /// when the callee's ring does.
    private let unansweredRingDuration: Duration
    /// How long a dropped transport may try to come back before the call is
    /// declared lost, the way phone calls give up rather than hang forever.
    private let reconnectTimeoutDuration: Duration
    /// AGENT-PLATFORM (1.0.4, the ring bound): the most the MatrixRTC join gets. Rust bounds the join itself and
    /// answers a failure within 33 s and a success within 35 s; this ceiling is reached only when the SDK wedges,
    /// and the leave that follows makes Rust's join publish and ring nothing.
    private let joinCeiling: Duration
    /// How long a read the start makes besides the join gets: whether the room's call is only this device's, and
    /// the ring's notification ID.
    private let startReadTimeout: Duration
    /// How long the SFU authorization round trip gets: one HTTP request that
    /// mints a token. At this point it is a dead request, not a slow one.
    private let credentialsTimeout: Duration
    /// How long reaching the SFU gets: the signalling socket, then ICE and
    /// DTLS. Relay fallback on a hostile network legitimately costs several
    /// seconds, so this covers a full attempt and a retry — not an endless one.
    private let transportConnectTimeout: Duration
    /// How long publishing local media gets once the transport is up: starting
    /// the capture device plus a publish round trip over an established
    /// connection. Seconds here mean a wedged device, not a slow network.
    private let mediaPublishTimeout: Duration
    /// How long the MatrixRTC leave gets during teardown. It is a state-event
    /// round trip through the SDK, so a slow network legitimately needs a few
    /// seconds; past that the user is staring at a call they already ended.
    private let leaveTimeout: Duration
    /// How long the transport disconnect gets. Closing a peer connection and
    /// its signalling socket is local work — seconds here mean a wedge, not a
    /// slow network.
    private let transportDisconnectTimeout: Duration
    /// How long an answer, or a DM call joined, waits once its media is up
    /// for anybody to be there (see `updatePeerWait`). Long enough for a
    /// caller's membership to sync after ours; their media is usually on the
    /// SFU before we are.
    private let peerWaitDuration: Duration
    private let transport: NativeCallTransportProtocol
    private var cancellables = Set<AnyCancellable>()
    /// The state a hold interrupted, so resuming restores it rather than
    /// assuming `.connected` (audit A5-5).
    ///
    /// A call can be held while it is still joining or recovering, and both
    /// used to be dropped on the floor: the guard only recognised
    /// `.connected`, so an interruption arriving mid-connect left the
    /// session believing it still owned an audio route iOS had taken. The
    /// join then published the microphone into a session it did not have,
    /// and the user got a call that says "connected" with dead audio and no
    /// held state to come back from.
    private var stateBeforeHold: NativeCallSessionState?

    /// Holding parks audio, not signaling. Join/reconnect progress must
    /// update the resume state without releasing the system's hold.
    private var unheldState: NativeCallSessionState {
        get { state == .onHold ? stateBeforeHold ?? .connected : state }
        set {
            if state == .onHold {
                stateBeforeHold = newValue
            } else {
                state = newValue
            }
        }
    }

    /// A call joined rather than started, from the end of `start()`.
    private var waitsForPeer = false
    // periphery:ignore - auto cancels when reassigned
    @CancellableTask private var peerWaitTask: Task<Void, Never>?
    // periphery:ignore - auto cancels when reassigned
    @CancellableTask private var unansweredRingTask: Task<Void, Never>?
    // periphery:ignore - auto cancels when reassigned
    @CancellableTask private var reconnectTimeoutTask: Task<Void, Never>?
    /// The next look at unchanged inputs: a rule waits on the clock (a speaker still talking under a lane that never airs,
    /// an assistant missing after a reconnect), with no input write of its own to come.
    let nextLook: SpiralCallNextLook
    private let clock: SpiralCallClock
    private var hasLooked = false
    /// The subscription worker. Deliberately NOT `@CancellableTask`: that
    /// wrapper cancels on assignment, and the worker clears its own handle
    /// when it converges — it would cancel itself mid-walk.
    private var trackSubscriptionTask: Task<Void, Never>?
    /// How many media tracks the SFU has subscribed us to on this connection, which the log says in place of whose
    /// (1.0.4 low defect #32). A rejoin starts again from 0.
    private var subscribedTrackCount = 0

    /// Keys that arrived before we knew the participant they belong to are
    /// still installed: the key provider is keyed by identity, not by an
    /// established connection, so late-joining media decrypts immediately.
    private var isConnected = false
    let microphoneAccess: NativeCallMicrophoneAccess
    let cameraAccess: NativeCallCameraAccess
    /// The call was joined with the microphone off because iOS doesn't allow it (yet); cleared once it is turned on.
    private(set) var joinedMuted = false
    /// AGENT-PLATFORM (1.0.5): what the start is to do with the microphone and the camera it hasn't got to yet.
    private var startIntent = NativeCallStartIntent()
    /// Video side effects wait until initial local media has settled. Otherwise
    /// an early membership update flips a video call to audio before its camera
    /// has even been requested.
    private var isInitialMediaReady = false
    /// Teardown latch: `stop` awaits an end tone and two round-trips, so it
    /// must not run twice concurrently (hang-up racing a timeout, or the
    /// transport's own disconnect callback re-entering).
    private var isStopping = false
    /// Camera-switch latch: the capturer restarts its capture session, and
    /// overlapping restarts break it (see `switchCamera`).
    private var isSwitchingCamera = false
    /// One hard-disconnect rejoin per call (see `attemptRejoinOrStop`).
    private var didAttemptRejoin = false
    /// This session's claim on the process-wide audio state, held from `start`
    /// until teardown. Nil once released — or never taken, when the call ends
    /// before it starts.
    private var audioOwner: NativeCallAudioOwner?

    weak var delegate: NativeCallSessionDelegate?

    private(set) var state: NativeCallSessionState = .connecting {
        didSet {
            guard state != oldValue else { return }

            updateTones(from: oldValue)
            delegate?.nativeCallSession(self, didChangeState: state)
        }
    }

    private func updateTones(from oldState: NativeCallSessionState) {
        switch state {
        case .ringing:
            NativeCallAudio.isRingbackActive = true
            NativeCallAudio.playTone(.ringback)
        case .connected:
            NativeCallAudio.stopTone()
            NativeCallAudio.isRingbackActive = false

            switch oldState {
            case .ringing, .reconnecting:
                NativeCallAudio.playTone(.connected)
            default:
                break
            }
        case .reconnecting:
            NativeCallAudio.playTone(.reconnecting)
        case .onHold, .connecting, .ended:
            NativeCallAudio.stopTone()
            NativeCallAudio.isRingbackActive = false
        }
    }

    private(set) var participants: [NativeCallParticipant] = [] {
        didSet {
            guard participants != oldValue else { return }
            delegate?.nativeCallSession(self, didChangeParticipants: participants)
        }
    }

    private(set) var videoTiles: [NativeCallVideoTile] = [] {
        didSet {
            guard videoTiles != oldValue else { return }
            delegate?.nativeCallSession(self, didChangeVideoTiles: videoTiles)
        }
    }

    /// Starts nil so the first derivation — which always arrives before any
    /// agent could have changed anything — does not ring the doorbell.
    private var agentStateDocuments: [String: String]? {
        didSet {
            guard let agentStateDocuments, oldValue != nil, agentStateDocuments != oldValue else { return }
            delegate?.nativeCallSessionDidChangeAgentState(self)
        }
    }

    /// Unlike the documents above, this publishes from the FIRST derivation:
    /// an agent already translating when we join has to reach the block, and
    /// there is no doorbell to debounce here. One value so a claim change
    /// and a speaking change cannot race each other into the delegate out
    /// of order.
    private(set) var agents = NativeCallAgents() {
        didSet {
            guard agents != oldValue else { return }
            delegate?.nativeCallSession(self, didChangeAgents: agents)
        }
    }
    
    /// Known from the start, before anybody has answered, so that the screen comes up as what it is.
    private(set) var party = NativeCallParty() {
        didSet {
            guard party != oldValue else { return }
            delegate?.nativeCallSession(self, didChangeParty: party)
        }
    }

    private var hasActiveVideo: Bool? {
        didSet {
            guard let hasActiveVideo, hasActiveVideo != oldValue else { return }
            delegate?.nativeCallSession(self,
                                        didChangeActiveVideo: hasActiveVideo,
                                        isSpeakerEnabled: NativeCallAudio.isSpeakerEnabled(for: audioOwner))
        }
    }

    /// G10 — the transport's own quality verdict for our link, narrated by
    /// the screen so degradation never reads as a broken call.
    private(set) var connectionQuality: NativeCallConnectionQuality = .unknown {
        didSet {
            guard connectionQuality != oldValue else { return }
            delegate?.nativeCallSession(self, didChangeConnectionQuality: connectionQuality)
        }
    }

    /// Brief 0063 Slice 4: personal listening. The choice lives only in
    /// this session object — client-side, per-call, never persisted.
    private(set) var listening = SpiralCallListening.original {
        didSet {
            guard listening != oldValue else { return }
            delegate?.nativeCallSession(self, didChangeListening: listening)
        }
    }

    /// The user picked what to hear. An input like any other — the
    /// derivation applies it to media subscriptions immediately.
    func setListeningChoice(_ choice: NativeCallListeningChoice) {
        updateInputs { $0.listeningChoice = choice }
    }

    /// Who a group's stage shows (question 383): their camera is asked for at the top layer, the strip's at the
    /// lowest.
    ///
    /// Only the video layers follow: the plan is re-derived and applied, but the roster isn't re-published, so the
    /// screen that staged someone never gets a participants callback in the middle of its own update.
    func setStagedUser(_ userID: String?) {
        if case .ended = state { return }
        guard inputs.stagedUserID != userID else { return }
        inputs.stagedUserID = userID
        applySubscriptionPlanIfChanged(NativeCallStateDerivation.derive(inputs, look: look).subscriptionPlan)
    }

    /// THE single choke point for state: every event handler mutates the
    /// inputs here and nowhere else, and every mutation re-derives the
    /// roster, the listening state and the subscription plan. There are
    /// no per-source triggers left to forget.
    private func updateInputs(_ mutate: (inout NativeCallDerivationInputs) -> Void) {
        // A dead session's late transport events (LiveKit keeps delivering
        // for a beat after the disconnect) must not walk subscriptions or
        // flip the process-wide audio mode under the call that replaced it.
        if case .ended = state { return }
        var pending = inputs
        // The transport keeps its own mutable state; snapshot it on EVERY
        // input write so a membership or key event never derives against
        // yesterday's media picture (the transport connects concurrently
        // with the MatrixRTC join and has no event for "already there").
        // The link is read before and after the people: a reconnect empties
        // them on another thread, and an emptied roster beside a link read
        // as up says that everybody left.
        pending.link = transport.link
        pending.transportParticipants = transport.remoteParticipants
        pending.transportTracks = transport.remoteTracks
        if pending.link == .up {
            pending.link = transport.link
        }
        pending.isLocalSpeaking = transport.isLocalSpeaking
        pending.localConnectionQuality = transport.localConnectionQuality
        pending.isMicrophoneEnabled = transport.isMicrophoneEnabled
        pending.isCameraEnabled = transport.isCameraEnabled
        pending.transportLocalIdentity = transport.localIdentity
        mutate(&pending)
        pending.departedIdentities = NativeCallStateDerivation.departedIdentities(previous: inputs, inputs: pending)
        // Rust's folds look at every change, and at the time they name: what they answer may move with the clock alone.
        // Most writes carry nothing new (every transport event writes), so they cost a comparison.
        let now = clock.now
        let isLookDue = nextLook.time.map { $0 <= now } ?? !hasLooked
        guard pending != inputs || isLookDue else { return }
        hasLooked = true
        let (look, next) = folds.look(at: pending, now: now)
        nextLook.set(next) { [weak self] in self?.updateInputs { _ in } }
        guard pending != inputs || look != self.look else { return }
        self.look = look
        // Rooms of any size are native (ADR-0079 D3); crossing the ring
        // limit mid-call changes nothing, but the grid past it is only
        // eyeballed, so the crossing is worth a trace.
        if pending.memberships.count > NativeCallConfiguration.ringMemberLimit,
           inputs.memberships.count <= NativeCallConfiguration.ringMemberLimit {
            MXLog.info("MatrixRTC membership count crossed the ring limit: \(pending.memberships.count)")
        }
        // AGENT-PLATFORM (1.0.5): every change of our camera, and a camera on while nobody can see the call, is
        // looked at again (`scheduleCameraStep`).
        let isCameraStepDue = !isCameraStepRunning
            && (pending.isCameraEnabled != inputs.isCameraEnabled || (!isCallSeen && pending.isCameraEnabled))
        inputs = pending
        if isCameraStepDue { scheduleCameraStep() }

        let derived = NativeCallStateDerivation.derive(inputs, look: look)
        party = NativeCallParty(agents: look.party.agents, areOwn: look.party.areOwn)
        listening = derived.listening
        participants = derived.participants
        videoTiles = derived.videoTiles
        agentStateDocuments = derived.agentStateDocuments
        agents = derived.agents
        connectionQuality = derived.connectionQuality
        applySubscriptionPlanIfChanged(derived.subscriptionPlan)
        applyParty()
        applyVideoState(derived)
    }

    private func applyVideoState(_ derived: NativeCallDerivedState) {
        // A call parked behind another (Brief 0068 Slice 2) keeps deriving
        // on its transport events; it must not flip the process-wide audio
        // mode under the active call. The resume re-applies ours.
        guard isInitialMediaReady, !inputs.holdSilencesMedia else { return }
        NativeCallAudio.setVideoEnabled(derived.hasActiveVideo, owner: audioOwner)
        hasActiveVideo = derived.hasActiveVideo
    }

    /// The telephone's part of a call: MatrixRTC has a conference's, where nobody's leave ends the session for anyone else.
    ///
    /// Whom the call is with, whether they have answered and whether they are gone is Rust's, one for both apps
    /// (`spiral_call_party`): an assistant beside a person, or one's own beside somebody else's, answers no ring and holds no
    /// call open, a lost link hides people for a while and nobody left, and a call nobody answered is over by nothing but its
    /// ring. What follows from the answer is the call's: its state, its timers and its end.
    private func applyParty() {
        guard !isStopping else { return }
        if look.party.isOver {
            MXLog.info("Everybody this call was with is gone, ending it")
            Task { [weak self] in await self?.stopForNobodyThere() }
            return
        }
        if look.party.isAnswered, case .ringing = unheldState {
            unansweredRingTask = nil
            unheldState = .connected
        }
        updatePeerWait()
    }

    /// A one-to-one call's other side hung up; a group's others left. An agent alone holds no conference open (`18 · Call
    /// states`).
    private func stopForNobodyThere() async {
        await stop(reason: configuration.scope == .group ? .everyoneLeft : .remoteEnded)
    }

    /// Who is in the chat of a call with nobody but assistants, whenever that changes.
    func setChat(_ chat: SpiralAssistantChat) {
        guard configuration.chat != nil else { return }
        updateInputs { $0.chat = chat }
    }

    /// The platform's list of the person's own agents, read during the call: it settles whose an agent is, after the answer too.
    func setOwnAgents(_ ownAgents: SpiralOwnAgents) {
        updateInputs { $0.ownAgents = ownAgents }
    }

    /// Transport state isn't pushed — it is RE-READ inside every input
    /// write (see `updateInputs`), so no external event can observe a
    /// stale media snapshot. This explicit refresh exists for transport
    /// events, whose only payload IS that snapshot.
    private func refreshTransportInputs() {
        updateInputs { _ in }
    }

    /// Applies the plan, serialising against itself.
    ///
    /// Media subscriptions are DESIRED state, applied asynchronously: the
    /// transport walks every publication of every participant. The previous
    /// version recorded the plan as applied BEFORE the walk and cancelled the
    /// in-flight walk whenever a new plan arrived — so a cancelled walk left
    /// some publications in the old state while `appliedSubscriptionPlan`
    /// claimed the new one, and the guard above then skipped the correction
    /// forever. That is an audible failure mode: an unsubscribe that never
    /// happened keeps playing media the listener asked to mute.
    ///
    /// Now: the newest plan is remembered, one worker applies plans in order,
    /// and a plan counts as applied only once the transport has accepted it.
    private func applySubscriptionPlanIfChanged(_ plan: NativeCallSubscriptionPlan) {
        guard plan != desiredSubscriptionPlan else { return }
        // The gains are the timing now (Brief 0066 rev. 2): a document
        // change with no track change must reach the microphones at once,
        // not after the worker's backoff sleep. The walk below re-applies
        // them as the self-heal for tracks that land later.
        if plan.trackGains != desiredSubscriptionPlan?.trackGains {
            transport.setTrackGains(plan.trackGains)
        }
        desiredSubscriptionPlan = plan

        guard trackSubscriptionTask == nil else { return }
        trackSubscriptionTask = Task { [weak self] in
            var retryDelay = Duration.seconds(1)
            // Drain: a plan that arrives while we are applying replaces the
            // target rather than starting a second, racing walk.
            while let self, !Task.isCancelled,
                  let next = desiredSubscriptionPlan, next != appliedSubscriptionPlan {
                logSubscriptionPlan(next)
                let applied = await transport.setSubscriptions(authorizedIdentities: next.authorizedIdentities,
                                                               stagedVideoIdentities: next.stagedVideoIdentities) { track in
                    next.isTrackExcluded(track)
                }
                // The gains ride every walk, applied or not: they are
                // idempotent and self-heal per track object, and gating
                // them on `applied` let a video-quality refusal (which
                // routinely fails for a beat) hold a covered microphone at
                // unity under the translation for the whole backoff.
                transport.setTrackGains(next.trackGains)
                if applied {
                    appliedSubscriptionPlan = next
                    retryDelay = .seconds(1)
                } else {
                    // A publication refused its new state. Recording the plan
                    // as applied anyway would silence the retry forever —
                    // and a failed UNsubscribe keeps playing media the policy
                    // revoked. Back off (bounded, so a wedged transport
                    // cannot spin) and walk again.
                    try? await Task.sleep(for: retryDelay)
                    retryDelay = min(retryDelay * 2, .seconds(8))
                }
            }
            self?.trackSubscriptionTask = nil
        }
    }

    /// The one line that explains silence on a device: what the plan lets
    /// through and what it refuses, per publication.
    private func logSubscriptionPlan(_ plan: NativeCallSubscriptionPlan) {
        for track in inputs.transportTracks {
            MXLog.verbose(plan.logLine(for: track))
        }
        let authorized = inputs.transportTracks.filter { plan.authorizedIdentities.contains($0.identity) }
        let unauthorized = inputs.transportTracks.count - authorized.count
        let excluded = authorized.count { plan.isTrackExcluded($0) }
        let subscribed = authorized.count - excluded
        MXLog.info("Applying call media plan: channel \(plan.channel ?? "original"), \(subscribed) allowed, \(unauthorized) unauthorized, \(excluded) excluded")
    }

    /// The transport when it can draw video. Handed to the ONE leaf view
    /// that renders tiles; nothing else in the screen sees it.
    var videoRenderer: NativeCallVideoRendering? {
        transport as? NativeCallVideoRendering
    }

    /// How loud each voice is, for whatever draws one; read at display rate. Nil when the transport reads no levels: a
    /// preview's drawings rest.
    var voiceLevelReader: NativeCallVoiceLevelReading? {
        transport is NativeCallVoiceLevelReading ? self : nil
    }

    init(rtcSession: MatrixRTCSessionProtocol,
         isRoomEncrypted: Bool,
         notifyRoom: Bool,
         isAnswer: Bool = false,
         configuration: NativeCallConfiguration,
         ownAgents: SpiralOwnAgents = .notRead,
         transport: NativeCallTransportProtocol? = nil,
         microphoneAccess: NativeCallMicrophoneAccess = .system,
         cameraAccess: NativeCallCameraAccess = .system,
         unansweredRingDuration: Duration = .seconds(30),
         reconnectTimeoutDuration: Duration = .seconds(30),
         joinCeiling: Duration = .seconds(40),
         startReadTimeout: Duration = .seconds(15),
         credentialsTimeout: Duration = .seconds(10),
         transportConnectTimeout: Duration = .seconds(15),
         mediaPublishTimeout: Duration = .seconds(10),
         leaveTimeout: Duration = .seconds(4),
         transportDisconnectTimeout: Duration = .seconds(2),
         peerWaitDuration: Duration = .seconds(10),
         languageRetryDelay: Duration = .seconds(2),
         cameraCaptureCheckDelay: Duration = .seconds(1),
         cameraPauseRetryDelay: Duration = .milliseconds(500),
         cameraTurn: @escaping @MainActor () async -> Void = { await Task.yield() },
         endToneDuration: Duration? = nil,
         clock: SpiralCallClock = .real,
         isAppActive: @escaping @MainActor () -> Bool = { true }) {
        self.rtcSession = rtcSession
        self.isRoomEncrypted = isRoomEncrypted
        self.notifyRoom = notifyRoom
        self.isAnswer = isAnswer
        self.configuration = configuration
        self.transport = transport ?? LiveKitCallTransport(encryptMedia: isRoomEncrypted)
        (self.microphoneAccess, self.cameraAccess) = (microphoneAccess, cameraAccess)
        inputs.ownIdentity = rtcSession.ownIdentity
        inputs.isRoomEncrypted = isRoomEncrypted
        inputs.chat = configuration.chat
        inputs.ownAgents = ownAgents
        // A join may turn out to begin a call instead (`settleWhetherTheJoinRings`).
        inputs.isJoined = notifyRoom ? false : isAnswer ? true : nil
        self.unansweredRingDuration = unansweredRingDuration
        self.reconnectTimeoutDuration = reconnectTimeoutDuration
        self.joinCeiling = joinCeiling
        self.startReadTimeout = startReadTimeout
        self.credentialsTimeout = credentialsTimeout
        self.transportConnectTimeout = transportConnectTimeout
        self.mediaPublishTimeout = mediaPublishTimeout
        self.leaveTimeout = leaveTimeout
        self.transportDisconnectTimeout = transportDisconnectTimeout
        self.peerWaitDuration = peerWaitDuration
        self.languageRetryDelay = languageRetryDelay
        self.cameraCaptureCheckDelay = cameraCaptureCheckDelay
        self.cameraPauseRetryDelay = cameraPauseRetryDelay
        self.cameraTurn = cameraTurn
        self.endToneDuration = endToneDuration
        (self.clock, nextLook) = (clock, SpiralCallNextLook(clock: clock))
        self.isAppActive = isAppActive

        super.init()

        // Whom the call is with, for its screen's first frame. The call's own memories begin with its first look.
        var folds = folds
        let opening = folds.look(at: inputs, now: clock.now).look.party
        party = NativeCallParty(agents: opening.agents, areOwn: opening.areOwn)

        observeTransportEvents()
        observeProtocolUpdates()
        observeAudioInterruptions()
        observeTermination()

        // Who is an agent needs no feed: its membership or SFU identity says
        // it (`NativeCallConfiguration.isAgent`), and the room's member hints
        // aren't trusted for it (defect 4, adjacent). Nor does the live
        // translation truth — it rides the agent's `spiral.agent.state`
        // participant attributes inside the transport snapshot.
    }

    /// Join the MatrixRTC session and connect the media transport.
    ///
    /// The media engine stays parked until CallKit activates the audio session;
    /// starting it earlier is what breaks audio on a locked device.
    ///
    /// Every external step is bounded. Teardown was bounded first, but
    /// `failStart` is only reachable once these have returned — so a wedged
    /// join left the screen on "connecting" with no alert, no dismissal and no
    /// way out, which is the same dead end from the other side.
    func start() async {
        // It suspends, so it goes before the guards below.
        await settleWhetherTheJoinRings()
        if inputs.isJoined == nil { updateInputs { $0.isJoined = !notifyRoom } }
        // Before the join rings anybody: nobody answers a caller still reading iOS's question, and the no-answer
        // limit doesn't run meanwhile. The answer is read with the media; a join that rings nobody asks there.
        if notifyRoom { _ = await microphoneAccess.isAllowed() }
        // The call can be over before this even runs — a CallKit end action
        // while the screen was still being built. Claiming the audio then takes
        // a hold that no teardown is left to give back, and the process-wide
        // state never returns to the SDK.
        if case .ended = state { return }
        guard !isStopping else { return }

        // CallKit activates the category configured at fulfil time, so the video
        // mode and the speaker default go in with the claim. AGENT-PLATFORM (407):
        // an assistant starts on the speaker too, one's own or not.
        audioOwner = NativeCallAudio.prepareForCallKit(media: configuration.media, scope: configuration.scope)

        let joined = await joinsWithinCeiling()
        // A hang-up during the join left Rust's join with nothing to publish: the reason on screen is the hang-up's.
        if startWasAbandoned {
            await abortAbandonedStart()
            return
        }
        switch joined {
        case .joined:
            break
        case .failed(let error):
            await failStart(NativeCallFailure(joinError: error, notifyRoom: notifyRoom))
            return
        case .pastCeiling:
            await failStart(NativeCallFailure(joinError: .joinConnection, notifyRoom: notifyRoom))
            return
        }
        // A language changed while the join was out isn't on the membership yet (ADR-0094 A.1).
        Task { await republishLanguageIfNeeded() }

        if notifyRoom {
            let notificationEventID = await ringNotificationIDWithinTimeout()
            if startWasAbandoned {
                await abortAbandonedStart()
                return
            }
            if let notificationEventID {
                delegate?.nativeCallSession(self, didSendRingNotification: notificationEventID)
            }
        }

        // The ring begins as soon as the room has been notified, before the
        // media transport is up. Entering `ringing` only after `connect` left a
        // window in which a fast callee — the voice agent answers in about two
        // seconds — joined while the state was still `connecting`, so the
        // answer callback found nothing to promote and the call rang until it
        // timed out. An outgoing ring is not a conversation yet, so `ringing`
        // holds until a remote actually appears.
        if notifyRoom, configuration.scope.isOneToOne {
            unheldState = .ringing
            startUnansweredRingTimeout()
        }

        guard let credentials = await transportCredentialsWithinTimeout() else {
            await failStart(.serverUnreachable)
            return
        }
        if startWasAbandoned {
            await abortAbandonedStart()
            return
        }

        do {
            try await bringUpMedia(with: credentials)
        } catch {
            MXLog.error("Failed connecting the native call transport: \(error)")
            await failStart(.couldNotConnect)
            return
        }
        if startWasAbandoned {
            await abortAbandonedStart()
            return
        }

        isInitialMediaReady = true

        // A hold that began during the connect could tell nobody (nothing was
        // connected); the microphone this join just published must go quiet
        // and the room must hear it now (Brief 0068).
        if case .onHold = state {
            tellPeersAboutHold(true)
        }

        if !notifyRoom || configuration.scope == .group {
            unheldState = .connected
        }

        // Someone may already be in the room by the time we finish connecting,
        // and LiveKit only reports arrivals from that point on — the funnel
        // re-reads the roster and answers the ring.
        refreshTransportInputs()
        // The camera's own word may have come before the media counted as ready: no change is left for the look above.
        applyVideoState(NativeCallStateDerivation.derive(inputs, look: look))
        // A group call joined, not answered, waits for others for good, as
        // one it starts does (question 94).
        if !notifyRoom, isAnswer || configuration.scope.isOneToOne {
            waitsForPeer = true
            updatePeerWait()
        }
        await updateMediaIntent()
        startAudioIfCallKitStaysSilent()
    }

    /// Connect the transport and publish the media this call starts with, each
    /// step bounded so a wedged SFU or capture device fails the call instead of
    /// suspending the start forever.
    private func bringUpMedia(with credentials: MatrixRTCTransportCredentials) async throws {
        // A connect that resumes into an ended call (hang-up or its own
        // timeout) disconnects itself inside `connectTransport` and throws;
        // the microphone is never requested on it (audit C1: the old code
        // published a hot mic into a room whose Matrix membership was
        // already left).
        try await connectTransportRetryingAClosedRoom(with: credentials)
        isConnected = true
        // The first look over the link decides about who left while the call was connecting: ended here, before anything of
        // this device is published.
        refreshTransportInputs()
        try await goOnUnlessOver()
        // Outside the publish timeout: iOS's question stays up as long as the person thinks.
        joinedMuted = await !microphoneAccess.isAllowed()
        try await goOnUnlessOver()

        try await startMicrophone()
        try await goOnUnlessOver()

        await startCamera()
    }

    /// Between two steps of the media. A look that finds everybody gone ends the call in a task of its own (`applyParty`): until
    /// that has begun the call reads as going on, so the look itself is asked too.
    private func goOnUnlessOver() async throws {
        if startWasAbandoned {
            await abortAbandonedStart()
            throw CancellationError()
        }
        if look.party.isOver {
            await stopForNobodyThere()
            throw CancellationError()
        }
    }

    /// Bug B3: with LiveKit's auto-create off, a call started as an empty room's
    /// departure timeout fires gets a token (lk-jwt `reused`) for a room that closes
    /// before the join. A fresh `/sfu/get` recreates it, so the connect gets ONE more
    /// try; the membership and the ring went out before this and are not repeated.
    private func connectTransportRetryingAClosedRoom(with credentials: MatrixRTCTransportCredentials) async throws {
        let isAbandoned: @MainActor () -> Bool = { [weak self] in self?.startWasAbandoned ?? true }
        do {
            try await connectTransport(with: credentials, abandonedIf: isAbandoned)
        } catch NativeCallTransportError.roomNotFound(let detail) {
            if startWasAbandoned { throw CancellationError() }
            MXLog.warning("The call's SFU room closed before the join (\(detail)); joining once more with a fresh token")
            guard let freshCredentials = await transportCredentialsWithinTimeout() else { throw NativeCallTransportError.roomNotFound(detail) }
            if startWasAbandoned { throw CancellationError() }
            try await connectTransport(with: freshCredentials, abandonedIf: isAbandoned)
        }
    }

    /// True when the call ended underneath a suspended start step — a CallKit
    /// end action, a hang-up, the unanswered-ring timeout. `bounded()` does
    /// not cancel abandoned work on purpose, so every await in `start()` can
    /// resume into a session that is already over; each one re-checks this
    /// before acting on what it fetched (audit C1, the wave-5 call audit).
    private var startWasAbandoned: Bool {
        if case .ended = state { return true }
        return isStopping
    }

    /// Over, or about to be: a look has found everybody gone, and the task that ends the call may not have begun.
    var isOver: Bool {
        startWasAbandoned || look.party.isOver
    }

    /// Late-resume teardown for an abandoned `start()`.
    ///
    /// `stop()` already ran — but it ran while `isConnected` was still false
    /// and skipped the transport teardown, so whatever the resumed start has
    /// connected since is this path's to put back. Without it the old code
    /// published a hot microphone (and camera) into a room whose Matrix
    /// membership was already left, overwrote the terminal `.ended` with
    /// `.connected`, and the delegate then minted a fresh CallKit call for a
    /// dead session.
    private func abortAbandonedStart() async {
        MXLog.info("Native call start resumed after the call ended; discarding the late work")
        if isConnected {
            await disconnectTransportWithinTimeout()
            isConnected = false
        }
        releaseAudio()
    }

    /// Single teardown for every way `start` can fail.
    ///
    /// `prepareForCallKit` disables LiveKit's automatic audio configuration
    /// PROCESS-WIDE, so a start that returns without releasing it leaves every
    /// later call — native or Element Call — silent. The transport must also be
    /// disconnected: `setMicrophone` can throw after `connect` succeeded, and a
    /// room left connected is a ghost membership on the SFU.
    private func failStart(_ failure: NativeCallFailure) async {
        // A bounded start step can still be running when the user hangs up, so
        // its failure now lands after the call has already ended. The reason on
        // screen belongs to whoever ended it first, and the teardown below has
        // already run.
        if case .ended = state { return }
        guard !isStopping else { return }

        // Audit wave 8 — this is a second full teardown path, and it has to
        // join the latch `stop()` uses rather than merely read it. It takes
        // seconds (a bounded leave, then a bounded disconnect) and leaves
        // `state` non-terminal throughout, so a hang-up or the SDK's own
        // `Ended` landing in that window passed both of `stop()`'s guards and
        // ran the whole teardown again — a second end tone, a second leave,
        // and a race between two terminal reasons. The dismissal delay
        // differs per reason, so the less informative one usually won and the
        // user lost the sentence explaining why the call failed.
        isStopping = true
        defer { isStopping = false }

        unansweredRingTask = nil
        if isConnected {
            await disconnectTransportWithinTimeout()
            isConnected = false
        }
        await leaveWithinTimeout()
        releaseAudio()
        state = .ended(reason: .failed(failure))
        nextLook.cancel()
    }

    /// Bounds one external START step.
    ///
    /// Same contract as `completes(within:)` — the abandoned work is NOT
    /// cancelled, what matters is that this returns — except that these steps
    /// carry a value or throw. A timeout surfaces as an ordinary error so it
    /// Stop publishing the microphone and camera without leaving anything.
    /// Each call is bounded by a fraction of the publish timeout: this runs
    /// on the hang-up path, where the user is already gone.
    private func silenceLocalMedia() async {
        let budget = Duration.seconds(1)
        if transport.isMicrophoneEnabled {
            try? await bounded(by: budget) { @MainActor [weak self] in
                try await self?.transport.setMicrophone(enabled: false)
            }
        }
        // AGENT-PLATFORM (1.0.5): also when the camera reads off, so one still being built doesn't publish from a
        // call that is ending (the transport's off reaches a build in flight at once).
        try? await bounded(by: budget) { @MainActor [weak self] in
            try await self?.transport.setCamera(enabled: false)
        }
    }

    /// Connect the transport, bounded — and make the connect OWN its late
    /// completion. `bounded()` does not cancel the work it gives up on, so a
    /// connect that succeeds after its deadline used to leave a live,
    /// unowned SFU connection: the caller had already failed the call with
    /// `isConnected == false` and skipped the transport teardown, and the
    /// abandonment checks after `bounded()` never ran because `bounded()`
    /// threw. The check therefore lives INSIDE the work: whether the call is
    /// over by the time the connect resumes (hang-up or timeout — both leave
    /// `startWasAbandoned` true, and the rejoin ends the call the same way),
    /// the connection is put back here and the throw tells a still-live
    /// caller nothing was connected (audit 2026-09-05).
    private func connectTransport(with credentials: MatrixRTCTransportCredentials,
                                  abandonedIf isAbandoned: @escaping @MainActor () -> Bool) async throws {
        // Both sides of the race run on the main actor, so exactly one of
        // them ends up owning a connection that landed after the deadline:
        // the closure, if the caller has already given up when it resumes;
        // the caller, if the closure got there first but its result was
        // dropped by the expired runner.
        let race = LateConnectRace()
        subscribedTrackCount = 0 // AGENT-PLATFORM (1.0.4 low defect #32): the log counts per connection.
        do {
            try await bounded(by: transportConnectTimeout) { @MainActor [weak self] in
                guard let self else { return }
                try await transport.connect(url: credentials.url.absoluteString,
                                            token: credentials.token)
                race.connected = true
                if race.callerGaveUp || isAbandoned() {
                    // Claimed before the first await so the caller's catch,
                    // should it run while this disconnect is in flight, does
                    // not disconnect a second time.
                    race.putBackByClosure = true
                    MXLog.info("Transport connected after the call moved on; disconnecting the late connection")
                    await disconnectTransportWithinTimeout()
                    throw CancellationError()
                }
            }
        } catch {
            race.callerGaveUp = true
            if race.connected, !race.putBackByClosure, error is ExpiringTaskRunnerError {
                MXLog.info("Transport connected as its deadline expired; disconnecting the unowned connection")
                await disconnectTransportWithinTimeout()
            }
            throw error
        }
    }

    /// Shared between a bounded connect and its caller; see `connectTransport`.
    @MainActor
    private final class LateConnectRace {
        var callerGaveUp = false
        var connected = false
        var putBackByClosure = false
    }

    /// lands in the step's own failure branch and the user gets the normal
    /// "could not connect" outcome rather than a screen wedged on "connecting".
    private func bounded<T: Sendable>(by timeout: Duration,
                                      _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await ExpiringTaskRunner<T>(work).run(timeout: timeout)
    }

    /// The audio is process-wide and shared with whatever call overlaps this
    /// one, so letting go is all this session may do — the register decides
    /// whether that was the last hold and the teardown runs.
    private func releaseAudio() {
        guard let audioOwner else { return }
        self.audioOwner = nil
        NativeCallAudio.releaseAfterCallKit(owner: audioOwner)
    }

    /// Leave the MatrixRTC session, giving up if it wedges.
    private func leaveWithinTimeout() async {
        isMembershipPublished = false
        publishedLanguage = nil
        languageRetryTask = nil
        languageRetryAttempt = 0
        // Audit wave 8 — a leave that FAILS lands here too. This used to go
        // through `completes`, which reports false only on a TIMEOUT, so a
        // fast failure read as success and the warning below could not fire
        // for it. Peers cannot tell the two apart, so neither should we.
        let landed: Bool
        do {
            landed = try await bounded(by: leaveTimeout) { @MainActor [weak self] () -> Bool in
                guard let self else { return true }
                guard case .success = await rtcSession.leave() else { return false }
                return true
            }
        } catch {
            landed = false
        }

        if landed {
            return
        }

        // Loud on purpose: nobody else will report this. The membership now
        // stands until it expires, so every peer keeps seeing this device in a
        // call it has already left — and a group call whose last human left
        // will not end for the agents still sitting in it. There is no retry
        // to offer: the SDK takes its state before the network call, so it is
        // already `Idle` and a second leave would do nothing at all.
        MXLog.error("The MatrixRTC leave did not land; ending the call with the membership still standing")
    }

    /// Release the media transport, giving up if it wedges.
    private func disconnectTransportWithinTimeout() async {
        let disconnected = await completes(within: transportDisconnectTimeout) { @MainActor [weak self] in
            guard let self else { return }
            await transport.disconnect()
        }

        if disconnected {
            return
        }

        MXLog.error("The call transport did not disconnect within \(transportDisconnectTimeout); ending the call without it")
    }

    /// Bounds one external teardown step.
    ///
    /// The abandoned work is deliberately NOT cancelled: a leave that lands
    /// late still spares peers the membership expiry, and cancelling a Rust
    /// SDK call mid-flight only adds a second way to fail. What must not
    /// happen is this function not returning — an unbounded `await` here left
    /// `isStopping` true and the state short of `.ended` forever, so the
    /// screen never dismissed, CallKit kept the call and no further call could
    /// be started.
    private func completes(within timeout: Duration, _ work: @escaping @Sendable () async -> Void) async -> Bool {
        do {
            try await ExpiringTaskRunner<Void>(work).run(timeout: timeout)
            return true
        } catch {
            return false
        }
    }

    /// Leave the call and release the media transport.
    func stop(reason: NativeCallEndReason = .userHungUp) async {
        // Already ended, or ending: teardown awaits the end tone and two
        // round-trips, so without this latch a hang-up racing the unanswered
        // timer (or the transport's own disconnect callback) runs teardown
        // twice and the end reason on screen is whichever finished last.
        if case .ended = state { return }
        guard !isStopping else { return }
        isStopping = true

        // The timeout bodies call `stop` themselves, and `@CancellableTask`
        // cancels on assignment — clearing the handle we are running inside
        // would cancel THIS task, cutting the end tone short and running the
        // Matrix leave under cancellation.
        cancelTimers(except: reason)
        trackSubscriptionTask?.cancel()
        trackSubscriptionTask = nil
        cameraCaptureCheckTask = nil

        // Audit 2026-09-05: the user's hang-up is the moment they stop being
        // heard and seen — not ~650 ms of end tone plus a bounded Matrix
        // leave later, which is how long the microphone used to keep
        // publishing after the screen had already gone. Best-effort and
        // short-bounded: a wedged transport must not delay the hang-up, and
        // the disconnect below is the backstop.
        NativeCallAudio.stopTone()
        if isConnected {
            await silenceLocalMedia()
        }
        // The engine goes first, and only if it is ours: a call held behind
        // another (`holdSilencesMedia`) is ending while the other call is
        // on that engine.
        if !inputs.holdSilencesMedia {
            NativeCallAudio.parkEngineForHangUp()
        }

        // The audible confirmation has to play while the session is still
        // alive; the short wait lets the cue land before teardown. The busy
        // cadence needs a couple of cycles to be recognisable.
        if let endTone = reason.endTone {
            NativeCallAudio.playTone(endTone)
            try? await Task.sleep(for: endToneDuration ?? .milliseconds(endTone == .busy ? 1800 : 650))
        }

        // Leave the Matrix session first: it is what other participants and the
        // agent observe, and it must happen even if the transport is wedged.
        await leaveWithinTimeout()

        if isConnected {
            await disconnectTransportWithinTimeout()
            isConnected = false
        }

        // `.ended` first: its tone update writes `isRingbackActive`, whose
        // observer re-arms the engine while another holder keeps the
        // session active (call waiting) — that has to happen before, not
        // after, this call's share of the audio is given back.
        state = .ended(reason: reason)
        nextLook.cancel()
        releaseAudio()
        isStopping = false
    }

    /// Clears the lifecycle timers without cancelling the one whose body is
    /// calling us: `@CancellableTask` cancels on assignment, so a timeout
    /// that tears the call down would otherwise cancel itself mid-teardown.
    private func cancelTimers(except reason: NativeCallEndReason) {
        if reason != .unanswered {
            unansweredRingTask = nil
        }
        if reason != .connectionLost {
            reconnectTimeoutTask = nil
        }
        // Its stop runs on a task of its own, so it never cancels itself.
        peerWaitTask = nil
    }

    /// The callee refused the ring (MSC4310 decline).
    func remoteDeclined() async {
        guard configuration.scope == .direct else { return }
        guard case .ringing = unheldState else { return }
        await stop(reason: .declined)
    }

    /// Audit wave 8 — bounded like every other external step, which this one
    /// was not despite sitting in `start()`.
    ///
    /// The Rust side takes a mutex that the membership refresh loop and the
    /// self-heal republish both hold across a homeserver PUT, so a slow or
    /// retrying publish blocks this call for as long as it lasts. In `start()`
    /// that stranded the line after it — the audio fail-open — so a call whose
    /// CallKit activation never arrived stayed connected, timing, and silent,
    /// with no second trigger.
    private func updateMediaIntent() async {
        guard !startWasAbandoned else { return }
        // AGENT-PLATFORM (1.0.5): a camera paused while the call can't be seen is still a video call's.
        // So is one that a hold turned off.
        // One that iOS doesn't allow (yet) is neither: the camera is off for everybody.
        let isCameraKept = isCameraAllowed && (inputs.isCameraPausedUnseen || mediaBeforeHold?.camera == true)
        let media: NativeCallMedia = transport.isCameraEnabled || isCameraKept ? .video : .audio
        do {
            let updated = try await bounded(by: mediaPublishTimeout) { @MainActor [weak self] () -> Bool in
                guard let self, !startWasAbandoned else { return false }
                guard case .success = await rtcSession.setMedia(media) else { return false }
                return true
            }
            if !updated {
                MXLog.error("The camera changed but the MatrixRTC membership intent did not")
            }
        } catch {
            MXLog.error("Timed out updating the MatrixRTC membership intent")
        }
    }

    /// Flip the capture device. Failing is not worth an alert — the picture
    /// simply stays as it was.
    ///
    /// Serialized on purpose. The capturer flips its own `position` and THEN
    /// restarts the capture session; two overlapping switches read each
    /// other's half-applied position and tear the session down mid-start,
    /// which surfaces as LiveKit `deviceNotFound` ("No camera video capture
    /// devices available") and leaves the picture stuck on the old lens. That
    /// is not an edge case here: five separate affordances send
    /// `.switchCamera`, each spawning its own `Task`, so an impatient
    /// double-tap overlaps by construction. Found on a device, 2026-09-02.
    ///
    /// A tap during a switch is dropped rather than queued: the hardware
    /// cannot flip faster than one switch at a time, so honouring the second
    /// tap would only return the lens to where it started.
    func switchCamera() async {
        guard !startWasAbandoned else { return }
        guard !isSwitchingCamera else {
            MXLog.info("Ignoring a camera switch while one is still in flight")
            return
        }
        isSwitchingCamera = true
        defer { isSwitchingCamera = false }

        do {
            try await transport.switchCamera()
        } catch {
            MXLog.error("Failed switching the camera: \(error)")
        }
    }

    /// Returns whether the engine accepted the change. A refused mute must
    /// reach the caller: CallKit fulfils its action on the result, and the
    /// control must never claim a microphone is off while it publishes.
    @discardableResult
    func setMicrophoneEnabled(_ enabled: Bool) async -> Bool {
        // A call that is ending (or over) has silenced its microphone as the
        // first thing the hang-up did. A mute asked of it now is already
        // true, and saying otherwise is what crackled after every call:
        // CallKit re-issues a FAILED `CXSetMutedCallAction` every audio
        // frame, ~60 times a second, and each retry reached the transport
        // and toggled the running voice-processing unit (device log
        // 2026-09-07: 741 refusals across three hang-ups). An unmute of a
        // dead call is refused, honestly — nothing is publishing.
        guard !startWasAbandoned else { return !enabled }
        if enabled {
            guard await microphoneAccess.isAllowed(), !startWasAbandoned else { return false }
        }
        if isMicrophoneLeftToTheStart(enabled) { return true }
        let ask = microphoneAsk.begin(enabled)
        defer { microphoneAsk.end(ask) }
        do {
            if enabled {
                try await turnMicrophoneOn(ask)
            } else {
                // A mute of a held call stays through the resume.
                mediaBeforeHold?.microphone = false
                try await transport.setMicrophone(enabled: false)
            }
            guard !startWasAbandoned else { return false }
            if enabled { joinedMuted = false }
            refreshTransportInputs()
            return true
        } catch {
            MXLog.error("Failed changing the microphone state: \(error)")
            // Refused, and the person is told so: a hold that has begun meanwhile doesn't give it either.
            if enabled, microphoneAsk.isNewest(ask) { mediaBeforeHold?.microphone = false }
            // The snapshot still holds the truth the engine reports.
            refreshTransportInputs()
            return false
        }
    }

    // MARK: - Private

    /// CallKit owns the audio session, but it does not always hand it over.
    /// Rather than leave a connected call silent, give it a short grace period
    /// and then start the engine ourselves.
    private func startAudioIfCallKitStaysSilent() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))

            guard let self else { return }

            switch state {
            case .connected, .ringing:
                NativeCallAudio.activateWithoutCallKitIfNeeded()
            default:
                break
            }
        }
    }

    /// Best-effort teardown when the process is about to die: fire the
    /// Matrix leave and the transport disconnect in the seconds iOS grants.
    /// The SDK's staged delayed-leave and the membership expiry remain the
    /// backstop — this just spares peers the wait when iOS lets us.
    private func observeTermination() {
        NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)
            .sink { [weak self] _ in
                guard let self, !isStopping else { return }
                Task { await self.stop(reason: .userHungUp) }
            }
            .store(in: &cancellables)
    }

    /// G10 — a GSM call (or Siri) taking the audio session puts this call
    /// on hold; it resumes when the interruption ends. The session, not the
    /// screen, owns the state: the transport keeps its connection, only the
    /// audio is gone, and "silence with a live timer" is the exact shape
    /// users read as a broken call.
    private func observeAudioInterruptions() {
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self,
                      let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }

                switch type {
                case .began:
                    // Audit A5-5 — a call being joined or recovered can be
                    // interrupted too, and losing the audio route matters
                    // MORE there: the join is about to publish a microphone
                    // it no longer owns.
                    guard state.canBeHeld else { return }
                    MXLog.info("The audio session was interrupted; the call is on hold")
                    stateBeforeHold = state
                    state = .onHold
                    tellPeersAboutHold(true)
                case .ended:
                    // A hold CallKit placed (another Spiral call is active,
                    // Brief 0068 Slice 2) is CallKit's to lift: a Siri or
                    // alarm interruption ending must not resume it under
                    // the active call — un-muted to the peers, silent to us.
                    guard case .onHold = state, !isHeldByCallKit else { return }
                    let resumed = stateBeforeHold ?? .connected
                    stateBeforeHold = nil
                    MXLog.info("The audio interruption ended; resuming the call as \(resumed)")
                    // Restore what was interrupted, not an assumption. A call
                    // held while connecting must go back to connecting, or
                    // the UI reports a call as live while its join is still
                    // in flight.
                    state = resumed
                    tellPeersAboutHold(false)
                    refreshTransportInputs()
                    // CallKit normally re-activates the session itself; when
                    // it stays silent (the fail-open path, Siri handing back)
                    // the call must not resume into a dead session.
                    startAudioIfCallKitStaysSilent()
                @unknown default:
                    break
                }
            }
            .store(in: &cancellables)

        // Audit wave 8 — nobody in the app observed this, and it is the one
        // audio event nothing can recover from in place: a media-services
        // reset invalidates the category, the active flag, every route
        // override and the engine's units. `isSessionActive` kept reading
        // true, so the fail-open refused to run, and the call sat connected,
        // timing and silent until the user gave up. Rare, but its cost was
        // "the call is broken and lies about it".
        //
        // Ending honestly is the recovery: teardown rebuilds nothing, and
        // the user can immediately redial into a fresh audio world.
        NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if case .ended = state { return }
                MXLog.error("Media services were reset; the audio world this call was built on is gone — ending it")
                Task { [weak self] in
                    await self?.stop(reason: .failed(.audioReset))
                }
            }
            .store(in: &cancellables)
    }

    private func observeProtocolUpdates() {
        rtcSession.updates
            .sink { [weak self] update in
                guard let self else { return }

                switch update {
                case .participantsChanged(let participants):
                    updateInputs { $0.memberships = participants }
                    // A republish that failed goes again with the next change of the memberships.
                    if isMembershipPublished, language != publishedLanguage {
                        Task { await self.republishLanguageIfNeeded() }
                    }
                case .ownEncryptionKeyChanged(let key):
                    // Key first, index second: senders must never tag a frame
                    // with a slot the key is not in yet.
                    apply(key, for: rtcSession.ownIdentity)
                    transport.setSenderKeyIndex(key.index)
                case .encryptionKeyReceived(let key):
                    apply(key, for: key.participantIdentity)
                case .ended:
                    // AGENT-PLATFORM (1.0.4, the ring bound): this `Ended` is this call's own. Each session holds its
                    // own Rust handle (`JoinedRoomProxy.matrixRtcSession`), joins once (`joinsWithinCeiling`), and
                    // Swift never drops a join's future, so another attempt's `Ended` never reaches this subscriber.
                    // The ceiling's leave ends a join Rust had finished while `failStart` holds `isStopping`, and
                    // `stop()` ignores it then. Two `Ended`s are never told apart by timing.
                    Task { await self.stop(reason: .remoteEnded) }
                }
            }
            .store(in: &cancellables)
    }

    /// Follow-up L1a: a call this device answers, or joins in a DM, is one
    /// somebody else is in. A caller who hung up before this device saw them
    /// is nobody who left (`applyParty`), and the call stayed up and empty
    /// until the user hung up. Nobody in the call for a whole
    /// `peerWaitDuration` ends it; anybody there, or perhaps still arriving,
    /// pauses the wait, and it starts over when they go.
    ///
    /// A reconnect empties the transport's roster, so the wait sits it out
    /// and looks again once the transport is back.
    private func updatePeerWait() {
        guard waitsForPeer, !isStopping else { return }
        guard !look.party.mayBeHere, unheldState != .reconnecting else {
            peerWaitTask = nil
            return
        }
        guard peerWaitTask == nil else { return }
        peerWaitTask = Task { [weak self, peerWaitDuration] in
            try? await Task.sleep(for: peerWaitDuration)

            guard let self, !Task.isCancelled, !look.party.mayBeHere else { return }
            switch unheldState {
            case .connected:
                MXLog.info("Nobody is in the call this device joined; ending it")
                Task { [weak self] in await self?.stopForNobodyThere() }
            case .reconnecting:
                // A reconnect this wait missed: it starts again after it.
                peerWaitTask = nil
            default:
                break
            }
        }
    }

    private func startUnansweredRingTimeout() {
        unansweredRingTask = Task { [weak self, unansweredRingDuration] in
            try? await Task.sleep(for: unansweredRingDuration)

            guard let self, !Task.isCancelled, case .ringing = unheldState else { return }

            MXLog.info("The outgoing call was not answered, ending it")
            await stop(reason: .unanswered)
        }
    }

    private func startReconnectTimeout() {
        reconnectTimeoutTask = Task { [weak self, reconnectTimeoutDuration] in
            try? await Task.sleep(for: reconnectTimeoutDuration)

            guard let self, !Task.isCancelled, case .reconnecting = unheldState else { return }

            MXLog.info("The transport could not reconnect, ending the call")
            await stop(reason: .connectionLost)
        }
    }

    private func apply(_ key: MatrixRTCEncryptionKey, for identity: String) {
        guard isRoomEncrypted else {
            MXLog.warning("Received a media key for an unencrypted call, ignoring it")
            return
        }

        transport.setEncryptionKey(key.key, index: key.index, identity: identity)
        // The key flips this participant out of waitingForKeys and can
        // authorize their subscriptions — one input write covers both.
        updateInputs { _ = $0.identitiesWithKeys.insert(identity) }

        // Never whose key: an identity is an MXID and a device.
        MXLog.info("Applied a media key at index \(key.index); \(inputs.identitiesWithKeys.count) participants have keys")
    }

    /// One credentialed rejoin after a HARD transport drop (token expiry,
    /// server restart): LiveKit's own resume already failed by the time
    /// `didDisconnect` fires, so this is the last try before the call ends
    /// — fresh credentials, fresh connection, previous media intent
    /// restored. Once per call: a link that keeps collapsing is a lost
    /// connection, not a retry loop.
    private func attemptRejoinOrStop() async {
        guard !isStopping, !didAttemptRejoin, isConnected,
              state == .connected || state == .reconnecting || state == .onHold else {
            await stop(reason: .failed(.disconnected))
            return
        }
        didAttemptRejoin = true
        unheldState = .reconnecting
        refreshTransportInputs()
        startReconnectTimeout()
        updatePeerWait()

        guard let credentials = await transportCredentialsWithinTimeout() else {
            await stop(reason: .connectionLost)
            return
        }
        do {
            // Bounded like the corresponding start() steps (audit C10): the
            // rejoin used to await the transport raw, so a wedged SFU held the
            // call in `.reconnecting` until the 30 s timer killed it — and a
            // connect that succeeded AFTER that kill republished the
            // microphone into a connection nothing owned.
            try await connectTransport(with: credentials) { [weak self] in
                guard let self else { return true }
                if !isStopping, case .reconnecting = unheldState { return false }
                return true
            }
            // As at the start, the first look over the new link comes before anything of this device goes out.
            refreshTransportInputs()
            if await rejoinWasAbandoned() { return }

            // AGENT-PLATFORM (1.0.5): read now, not at the drop: a mute or a hold since then wins.
            if transport.isMicrophoneEnabled { try await restoreMicrophoneForTheRejoin() }
            if await rejoinWasAbandoned() { return }

            // Promoted BEFORE the camera restore: the camera is best-effort
            // (same posture as start), and a wedged capture device must not
            // hold a transport-healthy call in `.reconnecting` until the
            // timer ends it with `.connectionLost` (audit C10).
            reconnectTimeoutTask = nil
            unheldState = .connected
            refreshTransportInputs()
            updatePeerWait()
            MXLog.info("Rejoined the call transport after a hard disconnect")

            await restoreMutedMicrophone() // AGENT-PLATFORM (1.0.5): the old connection took it down
            if transport.isCameraEnabled, !isOver {
                await restoreCameraAfterRejoin()
            }
        } catch {
            MXLog.error("Rejoining the call transport failed: \(error)")
            await stop(reason: .connectionLost)
        }
    }

    /// True when the call moved on — the reconnect timer fired `stop()`, or
    /// the user hung up — while a rejoin step was suspended. The `stop()` that
    /// ran saw a torn transport and had nothing to disconnect, so the
    /// connection THIS resume has made since is a live leak (a republished
    /// microphone on the SFU with no call attached) and is put back here
    /// before the rejoin gives up (audit C10).
    private func rejoinWasAbandoned() async -> Bool {
        // A look that finds everybody gone ends the call in a task of its own, which may not have begun (`goOnUnlessOver`).
        if look.party.isOver, !startWasAbandoned {
            await stopForNobodyThere()
            return true
        }
        if !isStopping, case .reconnecting = unheldState { return false }
        MXLog.info("Rejoin resumed after the call moved on; disconnecting the late transport")
        await disconnectTransportWithinTimeout()
        isConnected = false
        return true
    }

    /// CallKit's hold action (a second call, the system UI's hold button).
    /// The transport keeps its connection; only the audio engine is parked
    /// — the same shape a GSM interruption produces.
    func setOnHold(_ isHeld: Bool) {
        if isHeld {
            // Already held by an audio interruption (the GSM call's
            // `.began` can land before CallKit's hold action): CallKit's
            // hold still has to be recorded, or the interruption's `.ended`
            // resumes the call under the other one — microphone open to
            // the peers, silent to the user — and CallKit's later resume is
            // a no-op (pre-merge review 2026-09-07).
            if case .onHold = state {
                MXLog.info("CallKit put the already-interrupted call on hold")
                isHeldByCallKit = true
                updateInputs { $0.holdSilencesMedia = true }
                return
            }
            // Same widening as the interruption path (audit A5-5). Answering
            // a second call while the first is reconnecting is the ordinary
            // way to reach this: the reconnect window is up to 30 s, and
            // dropping the hold left the first call's microphone publishing
            // to the SFU while iOS and the user both believed it was held.
            guard state.canBeHeld else { return }
            MXLog.info("CallKit put the call on hold")
            stateBeforeHold = state
            state = .onHold
            isHeldByCallKit = true
            // CallKit's hold means another call has the audio engine (Brief
            // 0068 Slice 2): this call's media must not play at all.
            updateInputs { $0.holdSilencesMedia = true }
            tellPeersAboutHold(true)
        } else {
            guard case .onHold = state else { return }
            let resumed = stateBeforeHold ?? .connected
            stateBeforeHold = nil
            isHeldByCallKit = false
            MXLog.info("CallKit resumed the held call as \(resumed)")
            state = resumed
            // The other call may have left the process-wide audio in ITS
            // mode (a video call held behind an audio one resumed in
            // `.voiceChat` on the earpiece); put ours back, and our own
            // speaker with it (AGENT-PLATFORM (407)).
            NativeCallAudio.resume(owner: audioOwner, isVideoEnabled: hasActiveVideo ?? (configuration.media == .video))
            updateInputs { $0.holdSilencesMedia = false }
            tellPeersAboutHold(false)
            refreshTransportInputs()
            startAudioIfCallKitStaysSilent()
        }
    }

    // MARK: - Hold, visible to the peer (Brief 0068 Slice 1)

    /// What the microphone, camera and speaker were doing when the hold
    /// began, so the resume restores the user's intent rather than "on".
    /// The speaker is part of it because muting the camera drops the video
    /// stage, and turning it back on re-selects the speaker (`NativeCallAudio.
    /// setVideoEnabled`) — a user on the earpiece would come back on speaker.
    private var mediaBeforeHold: MediaIntent?
    /// The call is off hold, and the resume that gives `mediaBeforeHold` back hasn't begun.
    private var isResumeDue = false
    /// Brief 0068 Slice 2: this hold is CallKit's (call waiting), so only
    /// CallKit's resume lifts it — not the end of an unrelated audio
    /// interruption.
    private var isHeldByCallKit = false

    private struct MediaIntent {
        var microphone: Bool
        var camera: Bool
        /// This call's own route, a default kept as a default (AGENT-PLATFORM (407)). Nil for a camera the person turned on since:
        /// it picks the speaker itself, as at any other time.
        var speaker: NativeCallSpeakerRegister.State?
    }

    /// Serialises the hold/resume transport work so a resume landing while
    /// the hold's mutes are still in flight cannot interleave with them.
    /// The camera's pause while the call can't be seen queues here too (1.0.5).
    private var holdTask: Task<Void, Never>?

    // AGENT-PLATFORM (1.0.5): the camera follows whether the call can be seen (the extension below; the pause
    // itself is `inputs.isCameraPausedUnseen`).
    /// What the call's screen reports about it (`NativeCallVisibility`). Until told, its full screen is in front.
    private var visibility = NativeCallVisibility(isFullScreen: true, isWindowShowing: false)
    /// iOS interrupted our camera's capture (a lock, another app taking the camera, access refused on the way out):
    /// the window outside the app doesn't count as seen until the app comes back in front or iOS says the phone was
    /// unlocked (or that the capture runs again, before it was paused). Kept from inside the app too: an interruption can
    /// land before the app says it left.
    private var isCameraInterruptedOutside = false
    /// The phone is locked (its protected data went away): nothing is seen until it unlocks.
    private var isDeviceLocked = false
    /// Checks that a camera on outside the app is really capturing.
    @CancellableTask private var cameraCaptureCheckTask: Task<Void, Never>?
    /// A camera step waits on the queue; another request until it starts adds nothing.
    private var isCameraStepQueued = false
    /// A camera step runs: its own writes (the pause's mark, its tries) don't queue another one.
    private var isCameraStepRunning = false
    /// The person's offs: one that stops a resume isn't a camera that failed to come back.
    private var cameraOffRequests = 0
    /// The camera went dark as the call went out of sight (`goDarkIfUnseen`), and the off behind it hasn't been sent.
    private var isCameraOffDue = false
    /// Whatever waits, the last one counts, over a resume that has begun too.
    private var microphoneAsk = MediaAsk()
    private var cameraAsk = MediaAsk()
    /// The camera that is asked for is one the person has just turned on, not one that comes back.
    private var isCameraNew = false
    private var cameraQuestion = CameraQuestion()

    /// A hold used to be a local fact: the audio engine parked, the
    /// transport kept, and the peer heard silence under a live microphone
    /// icon — the interpreter agent likewise. Now the publications are
    /// muted (the fallback every client already renders) and the room is
    /// told, so the peer's screen says "On hold" and the agent stops
    /// interpreting what is not being said. Off the hold, the exact intent
    /// comes back: a microphone muted before the hold stays muted.
    ///
    /// AGENT-PLATFORM (1.0.5): nothing is sent any more from the moment the hold begins (`goSilentAndDark`), as behind a
    /// second Spiral call nobody stops the audio and the capture for us. The publications and the word to the peers follow in
    /// their order, however long what is before them takes.
    ///
    /// Every transport step is bounded: LiveKit parks a data publish on a
    /// torn signalling channel with nothing to wake it after `stop()`, and
    /// an unbounded await there kept this session alive for ever.
    private func tellPeersAboutHold(_ held: Bool) {
        isResumeDue = !held
        let turnedOff = held ? goSilentAndDark() : nil
        updateInputs { $0.isLocalOnHold = held }
        let previous = holdTask
        holdTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            if !held { isResumeDue = false }
            // The controls said what the resume would give; from here on they say what the engine does.
            defer { if !held, !startWasAbandoned { delegate?.nativeCallSession(self, didChangeParticipants: participants) } }
            guard isConnected, !startWasAbandoned else { return }
            if held {
                // A resume that was before this one has given it all back.
                takeMediaOver()
                try? await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                    await turnedOff?.mute?.value
                    // Given up on, this goes on when the mute lands: a call that is resumed by then keeps its microphone.
                    guard let self, state == .onHold, transport.isMicrophoneEnabled else { return }
                    try await transport.setMicrophone(enabled: false)
                }
                if turnedOff?.isCamera == true || transport.isCameraEnabled || startIntent.cameraStep == .starting {
                    try? await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                        try await self?.turnCameraOff()
                    }
                }
                try? await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                    await self?.transport.announceHold(true)
                }
            } else if state != .onHold { // Held again before this turn, the next resume gives it all.
                // Media first, then the word: a user must not sit muted
                // while a data publish waits out a reconnect.
                await giveMediaBack()
                guard !isOver, state != .onHold else { return }
                try? await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                    await self?.transport.announceHold(false)
                }
                await restoreMutedMicrophone() // AGENT-PLATFORM (1.0.5): a reconnect under the hold took it down
            }
            guard !startWasAbandoned else { return }
            refreshTransportInputs()
        }
    }

    /// The microphone stops at its track, off the network, and the camera goes dark, ahead of everything that waits. Read before
    /// that is what the resume gives. What is still coming on is asked off too, whatever the engine says of it.
    private func goSilentAndDark() -> (mute: Task<Void, Never>?, isCamera: Bool)? {
        guard isConnected, !startWasAbandoned else { return nil }
        takeMediaOver()
        let isMicrophone = transport.isMicrophoneEnabled || microphoneAsk.isOn == true
        let isCamera = goDark()
        let mute = isMicrophone ? Task { [transport] in _ = try? await transport.setMicrophone(enabled: false) } : nil
        return (mute, isCamera)
    }

    /// The camera goes dark now, one that is still coming on too, ahead of everything that waits: a hold's and a pause's first
    /// step. False when there is none.
    private func goDark() -> Bool {
        guard transport.isCameraEnabled || cameraAsk.isOn == true || startIntent.cameraStep == .starting || isCameraOffDue else { return false }
        transport.stopCameraStart()
        return true
    }

    /// Transport events mirror the previous LiveKit delegate wiring: the
    /// session decides, the transport only reports.
    private func observeTransportEvents() {
        transport.events
            .sink { [weak self] event in
                guard let self else { return }

                switch event {
                case .didDisconnect(let error):
                    guard case .ended = state else {
                        if let error {
                            MXLog.error("The native call transport disconnected: \(error)")
                            Task { await self.attemptRejoinOrStop() }
                        } else {
                            Task { await self.stop(reason: .remoteEnded) }
                        }
                        return
                    }
                case .isReconnecting:
                    // The link before the roster it empties (Rust's `spiral_call_roster`), whatever state the call is in.
                    refreshTransportInputs()
                    guard !isStopping, case .connected = unheldState else { return }
                    unheldState = .reconnecting
                    startReconnectTimeout()
                    updatePeerWait()
                case .didReconnect:
                    // Only a reconnecting call can be promoted back: a late
                    // reconnect must not resurrect an ended call, and it must
                    // never answer a ringing one on the peer's behalf.
                    guard !isStopping, case .reconnecting = unheldState else { return }
                    reconnectTimeoutTask = nil
                    unheldState = .connected
                    refreshTransportInputs()
                    updatePeerWait()
                    scheduleCameraStep() // AGENT-PLATFORM (1.0.5): a pause that failed is tried again
                    Task { await self.restoreMutedMicrophone() } // and so is a microphone the last reconnect lost
                case .microphoneLost:
                    microphoneWasLost()
                case .participantDidConnect:
                    // Media presence answers the ring too — it can beat the
                    // membership sync — and the funnel derives that.
                    refreshTransportInputs()
                case .participantDidDisconnect:
                    refreshTransportInputs()
                case .participantsUpdated:
                    refreshTransportInputs()
                case .didSubscribeToTrack:
                    // Never whose track: an identity is an MXID and a device.
                    subscribedTrackCount += 1
                    MXLog.info("Subscribed to a media track (\(subscribedTrackCount) on this connection)")
                    // Hearing someone is the strongest answer signal, and the
                    // funnel derives it from the refreshed roster.
                    refreshTransportInputs()
                case .cameraInterruptionChanged(let isInterrupted):
                    cameraInterruptionChanged(isInterrupted: isInterrupted)
                case .encryptionHealthChanged(let identity, let isHealthy):
                    // Post-key decryption failure: the roster says "waiting
                    // for encryption" instead of presenting silent media as
                    // connected. Presentation-only — the subscription stays,
                    // so the next key (rotation, ratchet) heals it in place.
                    updateInputs { inputs in
                        if isHealthy {
                            inputs.identitiesWithEncryptionFailure.remove(identity)
                        } else {
                            inputs.identitiesWithEncryptionFailure.insert(identity)
                        }
                    }
                }
            }
            .store(in: &cancellables)
    }
}

// MARK: - The voices, for what draws them (AGENT-PLATFORM (1.0.5))

/// A voice that can't be heard moves nothing: nobody's while the call is on hold here, not a peer's who holds it, nor one
/// whose key is awaited or doesn't fit. The one rule for every ring and wave of the call. The levels are the transport's,
/// which learns of our own hold late; the call knows it at once.
extension NativeCallSession: NativeCallVoiceLevelReading {
    func voiceLevel(forUserID userID: String) -> Double {
        guard state != .onHold, !participants.contains(where: { $0.userID == userID && $0.isSilent }) else { return 0 }
        return (transport as? NativeCallVoiceLevelReading)?.voiceLevel(forUserID: userID) ?? 0
    }

    var loudestVoiceLevel: Double {
        guard state != .onHold else { return 0 }
        guard participants.contains(where: \.isSilent) else {
            return (transport as? NativeCallVoiceLevelReading)?.loudestVoiceLevel ?? 0
        }
        return participants.map { voiceLevel(forUserID: $0.userID) }.max() ?? 0
    }
}

private extension NativeCallParticipant {
    var isSilent: Bool {
        isOnHold || mediaState == .waitingForKeys
    }
}

// MARK: - A muted microphone after a new connection (AGENT-PLATFORM (1.0.5))

extension NativeCallSession {
    /// What the start will do with the microphone, for the control to say meanwhile; nil once it is the transport's.
    var microphoneOfTheStart: Bool? {
        guard !startWasAbandoned, let isOn = startIntent.microphone else { return nil }
        let permission = microphoneAccess.permission()
        return isOn && (permission == .authorized || permission == .notDetermined)
    }

    /// The same for the camera, until the start is done with it. One iOS doesn't allow (yet) reads off: a tap asks for it.
    var cameraOfTheStart: Bool? {
        cameraWishOfTheStart.map { $0 && isCameraAllowed }
    }

    private var cameraWishOfTheStart: Bool? {
        guard !startWasAbandoned, startIntent.cameraStep != .done else { return nil }
        return startIntent.camera ?? (configuration.media == .video)
    }

    /// What the resume of a held call gives, for the two controls to say meanwhile: the hold turned both off, not the person,
    /// who can change it. Nil once the resume is at it, and in a call that isn't held.
    var mediaOfTheResume: (microphone: Bool, camera: Bool)? {
        guard state == .onHold || isResumeDue else { return nil }
        return mediaBeforeHold.map { ($0.microphone, $0.camera && isCameraAllowed) }
    }

    /// What a hold that begins now would have to give back: what was asked for last, and only without that what the engine says.
    private var mediaNow: MediaIntent {
        MediaIntent(microphone: microphoneAsk.isOn ?? transport.isMicrophoneEnabled,
                    camera: isCameraWished,
                    speaker: isCameraNew && !transport.isCameraEnabled ? nil : NativeCallAudio.speakerState(for: audioOwner))
    }

    private var isCameraWished: Bool {
        cameraAsk.isOn ?? (transport.isCameraEnabled || inputs.isCameraPausedUnseen || cameraQuestion.isWaitedFor || cameraWishOfTheStart == true)
    }

    /// A change that comes before the start has published a microphone, CallKit's own mute among them, is the start's to
    /// carry out. The transport has nothing to mute yet, and the start used to publish a live one after it.
    private func isMicrophoneLeftToTheStart(_ enabled: Bool) -> Bool {
        guard startIntent.microphone != nil else { return false }
        startIntent.microphone = enabled
        return true
    }

    /// The same for the camera.
    private func isCameraLeftToTheStart(_ enabled: Bool) -> Bool {
        guard !startWasAbandoned, startIntent.cameraStep == .waiting else { return false }
        startIntent.camera = enabled
        if !enabled { mediaBeforeHold?.camera = false }
        return true
    }

    /// The hold, or whatever comes to its turn in a held call before it, reads what was on, once. A camera paused while the call
    /// couldn't be seen is still the person's camera; the hold takes it over and gives it back.
    private func takeMediaOver() {
        guard mediaBeforeHold == nil else { return }
        mediaBeforeHold = mediaNow
        updateInputs { $0.isCameraPausedUnseen = false }
    }

    /// The one way a microphone comes on once the call has started: a tap's and a resume's. It reads the call when it comes to it:
    /// held (again), it is the next resume's to give, for a held person isn't heard; over, nothing is.
    private func turnMicrophoneOn(_ ask: Int) async throws {
        guard microphoneAsk.isNewest(ask), !isOver else { return }
        if state == .onHold { takeMediaOver() }
        // Also while a resume is due, should the call be held again before its turn.
        mediaBeforeHold?.microphone = true
        guard state != .onHold else { return }
        try await transport.setMicrophone(enabled: true)
        // Over or held meanwhile, and it has landed all the same.
        guard startWasAbandoned || state == .onHold else { return }
        try await transport.setMicrophone(enabled: false)
    }

    /// The resume turns on what the hold turned off, and what was asked for since, the way the person's own taps do.
    private func giveMediaBack() async {
        guard let intent = mediaBeforeHold else { return }
        let offRequests = cameraOffRequests
        mediaBeforeHold = nil
        // Both from here on: a hold that begins while the microphone is on its way takes the camera over too.
        let cameraTurn = intent.camera ? cameraAsk.begin(true) : nil
        if intent.microphone {
            let ask = microphoneAsk.begin(true)
            try? await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                defer { self?.microphoneAsk.end(ask) }
                try await self?.turnMicrophoneOn(ask)
            }
        }
        if let cameraTurn {
            await giveCameraBack(offRequests: offRequests)
            cameraAsk.end(cameraTurn)
        }
        // After the camera: re-enabling it selects the speaker as a
        // default; the route this call had wins over it. A default
        // that gave way to a car at the resume stays given way.
        mediaBeforeHold?.speaker = intent.speaker
        if let speaker = intent.speaker {
            NativeCallAudio.restoreSpeaker(speaker, owner: audioOwner)
        }
    }

    private func giveCameraBack(offRequests: Int) async {
        guard startIntent.cameraStep != .waiting else {
            MXLog.info("The call is still connecting: its start turns the camera on")
            return
        }
        let isOn = await changeCamera(true, offRequests: offRequests)
        if isOver || offRequests != cameraOffRequests {
            MXLog.info("The call ended or the camera was turned off during the resume; it stays off")
        } else if mediaBeforeHold != nil {
            MXLog.info("Held again during the resume; the next one turns the camera on")
        } else if !isOn {
            delegate?.nativeCallSessionDidDowngradeToAudio(self)
        }
    }

    /// A call held while it is still connecting starts nothing that others could hear or see: what it would have started
    /// comes with the resume, like what a hold turned off.
    private func leaveToTheResume(_ change: (inout MediaIntent) -> Void) {
        var intent = mediaBeforeHold ?? MediaIntent(microphone: false, camera: false, speaker: NativeCallAudio.speakerState(for: audioOwner))
        change(&intent)
        mediaBeforeHold = intent
    }

    private func startMicrophone() async throws {
        if joinedMuted {
            MXLog.info("Joining with the microphone off: it isn't allowed")
            startIntent.microphone = nil
            return
        }
        // Publishing is requested here but only produces audio once the engine
        // is allowed to run, i.e. after CallKit activation.
        do {
            try await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                // A call that ended meanwhile, or is about to (`goOnUnlessOver`), publishes nothing.
                guard let self, !startWasAbandoned, !look.party.isOver else { return }
                // Read and given up in the turn that hands the microphone to the transport: a change lands before or after.
                let isOn = startIntent.microphone != false
                startIntent.microphone = nil
                startIntent.isMicrophoneStartedMuted = !isOn || state == .onHold
                if state == .onHold { leaveToTheResume { $0.microphone = isOn } }
                if startIntent.isMicrophoneStartedMuted {
                    MXLog.info("Joining with the microphone muted")
                    try await transport.startMutedMicrophone()
                } else {
                    // The engine says off until it has made one.
                    let ask = microphoneAsk.begin(true)
                    defer { microphoneAsk.end(ask) }
                    try await transport.setMicrophone(enabled: true)
                }
            }
        } catch {
            guard startIntent.isMicrophoneStartedMuted else { throw error }
            // Nobody who wants to be heard is unheard: the call goes on, and an unmute publishes one.
            MXLog.warning("Couldn't publish the muted microphone: \(error)")
        }
    }

    /// A video call starts with the camera on — that is what starting a video call means — unless the person has turned
    /// it off while the call was connecting, or on, in an audio call.
    ///
    /// A failure here is NOT fatal: the call continues as audio — better than dropping a connected call over a busy
    /// camera — but it is SAID (audit T3: this used to be a silent downgrade, and the "control offering to retry" this
    /// comment once promised did not exist; the delegate's alert now points at the camera button, which is the retry).
    private func startCamera() async {
        do {
            try await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                // In the turn that hands the camera to the transport, as the microphone.
                guard let self, cameraWishOfTheStart == true, !look.party.isOver else { return }
                guard state != .onHold else {
                    return leaveToTheResume {
                        $0.camera = true
                        if startIntent.camera == true { $0.speaker = nil }
                    }
                }
                guard mayCameraComeOn() else { return }
                // Out of sight before the call connected, the camera waits until the call is seen (`NativeCallVisibility`).
                guard isCallSeen else { return updateInputs { $0.isCameraPausedUnseen = true } }
                startIntent.cameraStep = .starting
                try await turnCameraOn()
            }
            startIntent.cameraStep = .done
        } catch {
            let isStillWished = startIntent.cameraStep != .done
            startIntent.cameraStep = .done
            MXLog.error("Could not start the camera; continuing with audio: \(error)")
            giveUpOnCamera(after: error)
            // Out of sight it is only paused, and tried again when the call is seen.
            if isStillWished, mediaBeforeHold == nil, inputs.isCameraPausedUnseen || pauseIfOutOfSight() { return }
            delegate?.nativeCallSessionDidDowngradeToAudio(self)
        }
    }

    /// A call that can't be heard isn't rejoined. But a mute during this publish silences the first sound it waits for, and
    /// can so fail it: then the call goes on, muted, and `restoreMutedMicrophone` tries again.
    private func restoreMicrophoneForTheRejoin() async throws {
        do {
            try await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                guard let self, !isOver else { return }
                try await transport.restoreMicrophone()
            }
        } catch {
            guard !transport.isMicrophoneEnabled else { throw error }
            MXLog.warning("The microphone was muted during the rejoin, and its publish failed: \(error)")
        }
    }

    private func microphoneWasLost() {
        refreshTransportInputs()
        Task { await restoreMutedMicrophone() }
    }

    /// An assistant counts the people in a call by their microphone, a muted one too, so one without a track stops the
    /// recording and the translation for everybody. A hold and an ended call win: the resume asks again. Never iOS's
    /// question: the microphone was allowed when it was published.
    private func restoreMutedMicrophone() async {
        guard !startWasAbandoned, isConnected, state == .connected || state == .ringing,
              microphoneAccess.permission() == .authorized else { return }
        do {
            try await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                try await self?.transport.restoreMicrophone()
            }
        } catch {
            MXLog.warning("Couldn't publish the muted microphone again: \(error)")
        }
    }
}

// MARK: - The camera follows whether the call can be seen (AGENT-PLATFORM (1.0.5))

extension NativeCallSession {
    /// Whether the person can see this call. Outside the app the window counts only while our camera can run there
    /// (`NativeCallVisibility.canCameraRunOutside`), read from the transport when it matters.
    private var isCallSeen: Bool {
        guard !isDeviceLocked else { return false }
        var visibility = visibility
        if !visibility.isAppActive, visibility.isWindowShowing {
            visibility.canCameraRunOutside = !isCameraInterruptedOutside && transport.canCameraRunOutsideApp
        }
        return visibility.isSeen
    }

    /// Where the call is, for the log: why its camera pauses, or doesn't.
    private var sight: String {
        [visibility.isAppActive ? "in the app" : "outside the app",
         visibility.isFullScreen ? "full screen" : "minimised",
         visibility.isWindowShowing ? "window up" : "no window",
         visibility.isBehindAppLock ? "behind the app's lock" : nil,
         isDeviceLocked ? "locked" : nil,
         isCameraInterruptedOutside ? "capture interrupted" : nil,
         !visibility.isAppActive && visibility.isWindowShowing && !transport.canCameraRunOutsideApp ? "no camera outside the app" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// The call's screen or floating window came into view or went out of it, or the app came in front or left.
    func setVisibility(_ visibility: NativeCallVisibility) {
        // Not only on a change: seen again after a resume that failed outside the app, the camera is tried again.
        let isComingBack = visibility.isAppActive && !self.visibility.isAppActive
        let isChanged = visibility != self.visibility
        self.visibility = visibility
        defer { if isChanged { MXLog.info("The call is \(isCallSeen ? "seen" : "out of sight"): \(sight)") } }
        if isComingBack {
            // In front again: the phone is unlocked, whether or not its unlock was heard.
            isCameraInterruptedOutside = false
            isDeviceLocked = false
        }
        scheduleCameraStep()
    }

    /// The phone is about to lock (`protectedDataWillBecomeUnavailable`): nothing is seen, even if AVKit still
    /// counts its window as showing. A second signal beside the capture's interruption.
    func deviceWillLock() {
        isDeviceLocked = true
        scheduleCameraStep()
    }

    /// The phone was unlocked: a camera the lock held back in the window is tried once more. Interrupted again, it
    /// pauses again until the next unlock or the app's return.
    func deviceDidUnlock() {
        let wasHeldBack = isDeviceLocked || isCameraInterruptedOutside
        isDeviceLocked = false
        isCameraInterruptedOutside = false
        guard wasHeldBack else { return }
        MXLog.info("The phone was unlocked; trying the camera in the window again")
        scheduleCameraStep()
    }

    /// An interruption counts for the window outside the app; inside it the call's own screens decide, so it changes
    /// nothing there until the app leaves.
    ///
    /// Outside the app the paused camera is never tried by itself: a phone locked without a passcode says nothing of its
    /// lock, and each try would send a moment of a pocket. So a window pulled back from the screen's edge, or another app
    /// giving the camera back, waits for the app's return too.
    private func cameraInterruptionChanged(isInterrupted: Bool) {
        if isInterrupted {
            isCameraInterruptedOutside = true
        } else {
            // The pause stops an interrupted capture, which may then say it ended: only a camera still on is running
            // again, so a paused one stays paused instead of flipping on and off.
            guard transport.isCameraEnabled else { return }
            isCameraInterruptedOutside = false
        }
        scheduleCameraStep()
    }

    /// A camera on outside the app must really be capturing: iOS may stop it without saying so in time, and the peer
    /// would see a frozen frame. Not capturing, it counts as interrupted and is paused.
    private func scheduleCaptureCheckOutside() {
        guard !visibility.isAppActive, transport.isCameraEnabled, isCallSeen else { return }
        cameraCaptureCheckTask = Task { [weak self, cameraCaptureCheckDelay] in
            try? await Task.sleep(for: cameraCaptureCheckDelay)
            guard !Task.isCancelled, let self else { return }
            guard isConnected, !isStopping, !startWasAbandoned, !visibility.isAppActive,
                  transport.isCameraEnabled, !transport.isCameraCapturing else { return }
            MXLog.warning("The camera is on outside the app but not capturing; pausing it")
            cameraInterruptionChanged(isInterrupted: true)
        }
    }

    /// Publish or mute the camera. Same contract as the microphone: the
    /// engine's own state is what reaches the UI, so a refused change (no
    /// permission, device busy) cannot leave the control lying.
    ///
    /// On, it asks for the permission first if nobody was asked yet, ahead of the queue: a person may read the question for as
    /// long as they like, and a hold doesn't wait for them.
    ///
    /// AGENT-PLATFORM (1.0.5): on the camera's queue, so the person's own change and a pause never interleave; it
    /// replaces whatever the pause remembered, and a camera they turn off is never turned back on by a resume.
    @discardableResult
    func setCameraEnabled(_ enabled: Bool) async -> Bool {
        if enabled, !isCameraAllowed {
            let offRequests = cameraOffRequests
            guard await isCameraAllowedOnceAsked() else { return false }
            guard offRequests == cameraOffRequests else { return true }
        }
        if !enabled { cameraQuestion.isWaitedFor = false }
        if isCameraLeftToTheStart(enabled) { return true }
        // The queue may be waiting for the camera's own start: not one more frame goes out meanwhile.
        if !enabled {
            startIntent.cameraStep = .done
            cameraOffRequests += 1
            transport.stopCameraStart()
            isCameraOffDue = false // This change sends its own.
            // Nor may a resume that is queued before this change, after a pause or a hold, turn it on again.
            updateInputs { $0.isCameraPausedUnseen = false }
            mediaBeforeHold?.camera = false
        }
        let offRequests = cameraOffRequests
        isCameraNew = enabled && (isCameraNew || !isCameraWished)
        let ask = cameraAsk.begin(enabled)
        let previous = holdTask
        let change = Task { @MainActor [weak self] () -> Bool in
            await previous?.value
            guard let self else { return false }
            let succeeded = await changeCamera(enabled, offRequests: offRequests)
            if cameraAsk.isNewest(ask) {
                isCameraNew = false
                // Refused, and the person is told so: a hold that has begun meanwhile doesn't give it either.
                if enabled, !succeeded { mediaBeforeHold?.camera = false }
            }
            cameraAsk.end(ask)
            return succeeded
        }
        holdTask = Task { _ = await change.value }
        return await change.value
    }

    /// An on that was asked for before the person's last off, or before a hold or a pause, does nothing any more.
    private func setCamera(_ enabled: Bool, offRequests: Int) async throws {
        guard enabled else { return try await turnCameraOff() }
        let mayComeOn = { [self] in offRequests == cameraOffRequests && !isOver && state != .onHold && !isPausedOutOfSight }
        // Seen again while the camera is still going dark: its off lands first, not over this on.
        while isCameraOffDue, mayComeOn() {
            try? await turnCameraOff()
        }
        guard mayComeOn() else { return }
        try await turnCameraOn()
        // Hung up, held or out of sight while the camera came on: nothing may send from such a call.
        if startWasAbandoned || state == .onHold || isPausedOutOfSight { try await turnCameraOff() }
    }

    /// Nowhere else is our camera handed to the transport, and never before iOS allows it: what goes out until then is black.
    private func turnCameraOn() async throws {
        guard isCameraAllowed else { throw NativeCallTransportError.cameraUnavailable("the camera isn't allowed") }
        try await transport.setCamera(enabled: true)
    }

    private func turnCameraOff() async throws {
        isCameraOffDue = false
        try await transport.setCamera(enabled: false)
    }

    private var isPausedOutOfSight: Bool {
        inputs.isCameraPausedUnseen && !isCallSeen
    }

    /// The one way a camera comes on once the call has started, but for one that was only paused: a tap's and a resume's.
    private func changeCamera(_ enabled: Bool, offRequests: Int) async -> Bool {
        guard !isOver else { return false }
        // Turned off since: that change comes next on the queue.
        if enabled, offRequests != cameraOffRequests { return true }
        if enabled, state == .onHold {
            // A held person isn't seen, as they aren't heard: the resume gives it. The hold's own step may still be behind this
            // one on the queue.
            takeMediaOver()
            if mediaBeforeHold?.camera == false {
                mediaBeforeHold?.camera = true
                mediaBeforeHold?.speaker = nil
            }
            return true
        }
        if enabled, !mayCameraComeOn() {
            // Back from a hold that began before anybody was asked. Nothing has failed; the camera is just off.
            await updateMediaIntent()
            return true
        }
        // Back from a hold the call can't be seen in, the camera stays paused until it is.
        updateInputs { [isCallSeen] in $0.isCameraPausedUnseen = enabled && !isCallSeen }
        if inputs.isCameraPausedUnseen {
            await updateMediaIntent()
            return true
        }
        if !enabled {
            // Nothing is left for an interruption to hold back, nor for a hold to give back.
            isCameraInterruptedOutside = false
            mediaBeforeHold?.camera = false
        }
        let succeeded: Bool
        do {
            // Bounded like every step on this queue: a stalled camera must not hold a hold behind it.
            try await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                try await self?.setCamera(enabled, offRequests: offRequests)
            }
            succeeded = true
        } catch {
            MXLog.error("Failed changing the camera state: \(error)")
            if enabled { giveUpOnCamera(after: error) }
            // Out of sight it is only paused, and tried again when the call is seen.
            succeeded = enabled && offRequests == cameraOffRequests && mediaBeforeHold == nil && pauseIfOutOfSight()
        }
        guard !startWasAbandoned else { return false }
        refreshTransportInputs()
        await updateMediaIntent()
        return succeeded
    }

    /// Looks at the camera again on the hold's queue: after a change of visibility, after every change of our
    /// camera (a start, a rejoin, the person's own change or a late, abandoned one landing), and whenever the camera
    /// is on while nobody can see the call (a pause that failed is tried again). The step reads the state when its
    /// turn comes, one main-actor turn later, not the state that queued it: the order the screen and the window
    /// report in decides nothing, and a quick out-and-back changes nothing.
    ///
    /// The picture doesn't wait for that turn: whatever is before it, a call that still can't be seen one main-actor turn later
    /// goes dark then (`goDarkIfUnseen`), and the step sends the off behind it.
    private func scheduleCameraStep() {
        Task { [weak self, cameraTurn] in
            await cameraTurn()
            self?.goDarkIfUnseen()
        }
        guard !isCameraStepQueued else { return }
        isCameraStepQueued = true
        let previous = holdTask
        holdTask = Task { @MainActor [weak self, cameraTurn] in
            await previous?.value
            await cameraTurn()
            guard let self else { return }
            isCameraStepQueued = false
            isCameraStepRunning = true
            await runCameraStep()
            isCameraStepRunning = false
            scheduleCaptureCheckOutside()
        }
    }

    /// As a hold does (`goSilentAndDark`), the camera alone. What was wished then comes back when the call is seen: a camera that
    /// is being turned off stays off, and its own change sends the off. A held call is dark already, and its resume looks itself;
    /// so is a paused one, where nothing comes on. A camera iOS doesn't allow has nothing to pause, though it may be wished for (a
    /// resume begins with the wish): paused, it would fail to come back at the unlock, and be spoken of.
    private func goDarkIfUnseen() {
        guard isCameraAllowed, isConnected, !startWasAbandoned, !isCallSeen, !inputs.isLocalOnHold, !inputs.isCameraPausedUnseen else { return }
        let isWished = isCameraWished
        guard goDark(), isWished else { return }
        MXLog.info("The camera goes dark: \(sight)")
        isCameraOffDue = true
        updateInputs { $0.isCameraPausedUnseen = true }
    }

    private func runCameraStep() async {
        guard isConnected, !startWasAbandoned else { return }
        // Two turns asked for together end in any order: had the dark come after this look, nobody would send its off.
        goDarkIfUnseen()
        askForCameraIfDue()
        let step = NativeCallCameraVisibilityStep.next(isSeen: isCallSeen,
                                                       isHeld: inputs.isLocalOnHold,
                                                       isCameraOn: transport.isCameraEnabled || isCameraOffDue,
                                                       isPaused: inputs.isCameraPausedUnseen)
        switch step {
        case .none:
            return
        case .pause:
            MXLog.info("The call can't be seen; pausing the camera: \(sight)")
            updateInputs { $0.isCameraPausedUnseen = true }
            await pauseCameraWhileUnseen()
        case .resume:
            MXLog.info("The call is seen again; resuming the camera")
            let ask = cameraAsk.begin(true)
            updateInputs { $0.isCameraPausedUnseen = false }
            let offRequests = cameraOffRequests
            var failure: Error?
            do {
                try await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                    try await self?.setCamera(true, offRequests: offRequests)
                }
            } catch {
                MXLog.error("Could not resume the camera; continuing with audio: \(error)")
                failure = error
            }
            cameraAsk.end(ask)
            // Over, or their change comes next on the queue, or a hold's, whose resume gives it, or it is paused again, and the
            // step behind this one looks at that.
            guard !startWasAbandoned, offRequests == cameraOffRequests, mediaBeforeHold == nil, !inputs.isCameraPausedUnseen else { return }
            if !transport.isCameraEnabled, !pauseIfOutOfSight() {
                if let failure { giveUpOnCamera(after: failure) }
                // The intent stayed video through the pause; it is said, as a camera that fails at the start is.
                await updateMediaIntent()
                delegate?.nativeCallSessionDidDowngradeToAudio(self)
            }
        }
        guard !startWasAbandoned else { return }
        refreshTransportInputs()
    }

    /// A camera that didn't come on because the call went out of sight meanwhile (iOS refuses the capture outside the app): still
    /// paused, and tried again when the call is seen.
    private func pauseIfOutOfSight() -> Bool {
        guard !isCallSeen || !isAppActive() else { return false }
        updateInputs { $0.isCameraPausedUnseen = true }
        if !visibility.isAppActive {
            // In the window a camera that failed to come back is held back as an interrupted one is.
            isCameraInterruptedOutside = true
        }
        return true
    }

    /// The camera that ran before a hard disconnect comes back with the rejoin; while nobody can see the call it
    /// stays paused instead.
    private func restoreCameraAfterRejoin() async {
        guard isCallSeen else {
            updateInputs { $0.isCameraPausedUnseen = true }
            // The transport is back: a camera whose pause failed before is paused now.
            scheduleCameraStep()
            return
        }
        do {
            try await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                guard let self else { return }
                try await setCamera(true, offRequests: cameraOffRequests)
            }
        } catch {
            MXLog.error("Could not bring the camera back with the rejoin: \(error)")
            giveUpOnCamera(after: error)
        }
    }

    /// Wherever the person has been told that the call goes on without video, the camera doesn't come on by itself. A start
    /// that ran out of time isn't cancelled by that, and on a slow link it would land later: turned off at once, and the
    /// next on starts it again.
    private func giveUpOnCamera(after error: Error) {
        guard error is ExpiringTaskRunnerError else { return }
        transport.stopCameraStart()
        // A camera that was only being unmuted is a publication, which takes an off of its own.
        Task { try? await transport.setCamera(enabled: false) }
    }

    private static let cameraPauseAttempts = 3

    /// A pause whose turn-off failed would leave the camera sending from a call nobody sees: it tries again, a few
    /// times, as long as the call is still out of sight, not held, and the camera still the pause's to turn off.
    private func pauseCameraWhileUnseen() async {
        for attempt in 1...Self.cameraPauseAttempts {
            guard !isCallSeen, !inputs.isLocalOnHold, inputs.isCameraPausedUnseen,
                  transport.isCameraEnabled || isCameraOffDue, isConnected, !startWasAbandoned else { return }
            do {
                try await bounded(by: mediaPublishTimeout) { @MainActor [weak self] in
                    try await self?.turnCameraOff()
                }
                return
            } catch {
                MXLog.error("Pausing the camera failed (attempt \(attempt)): \(error)")
            }
            if attempt < Self.cameraPauseAttempts {
                try? await Task.sleep(for: cameraPauseRetryDelay)
            }
        }
    }
}

// MARK: - iOS's permission for the camera (AGENT-PLATFORM (1.0.5))

/// A call never waits for this permission. A camera that comes on by itself (a video call's start, a resume) and was never asked
/// for stays off until the person has answered iOS's question, which comes once the call is in front of them. A refusal, there or
/// in an earlier call, is all there is to say: the camera isn't asked for or spoken of again until its button is tapped.
extension NativeCallSession {
    private var isCameraAllowed: Bool {
        cameraAccess.permission() == .authorized
    }

    private var cameraPermissionStep: NativeCallCameraStep {
        NativeCallCameraStep(permission: cameraAccess.permission(), isAppActive: cameraAccess.isAppActive(), isCallSeen: isCallSeen)
    }

    /// Asked before a camera comes on by itself. Without the permission it doesn't, and the question is brought up if there is one.
    private func mayCameraComeOn() -> Bool {
        guard !isCameraAllowed else { return true }
        MXLog.info("The camera isn't allowed (yet); the call goes on without it")
        cameraQuestion.isWaitedFor = cameraAccess.permission() == .notDetermined
        askForCameraIfDue()
        return false
    }

    /// The question of a camera that was to come on by itself, once the call is in front. The answer is this call's alone. «Allow»
    /// does what a tap on the button does, wherever the call has got to by then, and a camera that then fails is said.
    private func askForCameraIfDue() {
        guard cameraQuestion.isWaitedFor, cameraQuestion.answer == nil, !isOver, state != .onHold, cameraPermissionStep == .ask else { return }
        cameraQuestion.isWaitedFor = false
        Task {
            guard await !setCameraEnabled(true), isCameraAllowed, !isOver else { return }
            delegate?.nativeCallSessionDidDowngradeToAudio(self)
        }
    }

    /// Whether the camera may be turned on now, asking if nobody was asked yet. Returns once iOS's question is closed; one
    /// question at a time, whoever wished for the camera.
    private func isCameraAllowedOnceAsked() async -> Bool {
        guard !isOver else { return false }
        switch cameraPermissionStep {
        case .goOn:
            return true
        case .stayOff:
            return false
        case .askLater:
            cameraQuestion.isWaitedFor = true
            return false
        case .ask:
            // Wished for while the question is up: a hold that begins under it gives the camera back.
            cameraQuestion.isWaitedFor = true
            let question = cameraQuestion.answer ?? Task { [cameraAccess] in await cameraAccess.request() }
            cameraQuestion.answer = question
            let isAllowed = await question.value
            cameraQuestion.answer = nil
            cameraQuestion.isWaitedFor = false
            return isAllowed
        }
    }
}

// MARK: - My language on the membership (Brief 0085, ADR-0094 A.1)

extension NativeCallSession {
    /// "My language" changed (ADR-0094 A.1, row 9): kept for the join, or republished with the membership once joined.
    /// A language the membership already carries sends nothing. False when the republish failed; it is retried.
    @discardableResult
    func setLanguage(_ language: String) async -> Bool {
        self.language = language
        return await republishLanguageIfNeeded()
    }

    /// Sends the wanted language while the membership carries another, one republish at a time: a change made while
    /// one is out goes when it returns. A failure is retried with a short backoff while in the call, and on the next
    /// change of the memberships.
    @discardableResult
    private func republishLanguageIfNeeded() async -> Bool {
        guard isMembershipPublished, !isRepublishingLanguage else { return true }
        isRepublishingLanguage = true
        defer { isRepublishingLanguage = false }
        while isMembershipPublished, let language, language != publishedLanguage {
            guard case .success = await rtcSession.updateLanguage(language) else {
                MXLog.warning("The membership's language wasn't republished; retrying")
                scheduleLanguageRetry()
                return false
            }
            if isMembershipPublished {
                publishedLanguage = language
            }
            languageRetryAttempt = 0
        }
        return true
    }

    private static let languageRetryLimit = 5

    private func scheduleLanguageRetry() {
        guard languageRetryAttempt < Self.languageRetryLimit else {
            MXLog.error("The membership's language still isn't republished; waiting for the next memberships change")
            return
        }
        let delay = languageRetryDelay * (1 << languageRetryAttempt)
        languageRetryAttempt += 1
        languageRetryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.republishLanguageIfNeeded()
        }
    }
}

// MARK: - The bounded steps of the start

extension NativeCallSession {
    /// What became of the join.
    enum JoinOutcome {
        case joined
        case failed(MatrixRTCSessionError)
        /// The SDK said nothing within the ceiling.
        case pastCeiling
    }

    /// Join the MatrixRTC session, giving up if the SDK wedges past the ceiling.
    ///
    /// A join given up on keeps running in Rust (Swift never drops its future); the leave `failStart` sends next
    /// makes it return without joining. Its late answer then changes nothing here: only a join the start still
    /// waits for marks the membership published.
    private func joinsWithinCeiling() async -> JoinOutcome {
        joinAttempt += 1
        let attempt = joinAttempt
        do {
            return try await bounded(by: joinCeiling) { @MainActor [weak self] () -> JoinOutcome in
                guard let self else { return .failed(.roomInvalid) }
                let sentLanguage = language
                // The join that rings says which call it is. One that rings nobody speaks of this device alone, whose camera
                // is off while iOS doesn't allow it (yet).
                let media = notifyRoom || isCameraAllowed ? configuration.media : .audio
                let result = await rtcSession.join(encryptMedia: isRoomEncrypted,
                                                   notification: notifyRoom ? configuration.freshCallNotification : nil,
                                                   media: media,
                                                   language: sentLanguage)
                if case .failure(let error) = result { return .failed(error) }
                guard attempt == joinAttempt, !startWasAbandoned else {
                    MXLog.info("A MatrixRTC join answered after the start gave up on it; ignoring it")
                    return .pastCeiling
                }
                isMembershipPublished = true
                publishedLanguage = sentLanguage
                return .joined
            }
        } catch {
            // The late answer above must not count, whenever it comes.
            joinAttempt += 1
            MXLog.error("The MatrixRTC join did not answer within \(joinCeiling); failing the call instead of waiting")
            return .pastCeiling
        }
    }

    /// The `m.rtc.notification` the join sent, on the join's own bound: it
    /// reports what that step did, and a wedge here strands the start exactly
    /// as the join itself would. Losing it only costs the decline listener.
    private func ringNotificationIDWithinTimeout() async -> String? {
        do {
            return try await bounded(by: startReadTimeout) { @MainActor [weak self] () -> String? in
                guard let self else { return nil }
                return await rtcSession.rtcNotificationEventID()
            }
        } catch {
            MXLog.error("The ring notification identifier did not arrive within \(startReadTimeout); declines will not be observed")
            return nil
        }
    }

    /// Fetch the SFU credentials, giving up if the authorization service wedges.
    private func transportCredentialsWithinTimeout() async -> MatrixRTCTransportCredentials? {
        do {
            return try await bounded(by: credentialsTimeout) { @MainActor [weak self] () -> MatrixRTCTransportCredentials? in
                guard let self, case let .success(credentials) = await rtcSession.transportCredentials() else { return nil }
                return credentials
            }
        } catch {
            MXLog.error("The call server did not authorize this session within \(credentialsTimeout)")
            return nil
        }
    }
}

// MARK: - Ring or join (AGENT-PLATFORM 1.0.5)

private extension NativeCallSession {
    /// The flow decided on the room info it had: a call-back right after a hang-up finds the room still showing a call
    /// that is only this device's own membership, until its leave syncs back. The call's members say who is there now,
    /// under the same rule (`spiralCallStartRings`). An answer never rings.
    func settleWhetherTheJoinRings() async {
        guard !notifyRoom, !isAnswer, !startWasAbandoned, await isNobodyElseInTheRoomCall() else { return }
        MXLog.info("Nobody else is in the room's call; starting a fresh call")
        notifyRoom = true
    }

    /// A read that fails or wedges says no, and the flow's join stands, which did read somebody there — including the
    /// SDK's refusal while a call member's room membership can't be told yet (bug S2): an unknown member may be the one
    /// already in the call.
    func isNobodyElseInTheRoomCall() async -> Bool {
        let memberships = try? await bounded(by: startReadTimeout) { @MainActor [weak self] () -> [MatrixRTCParticipant]? in
            guard let self, case let .success(memberships) = await rtcSession.memberships() else { return nil }
            return memberships
        }
        guard let memberships else { return false }
        return spiralCallStartRings(isAnswer: isAnswer,
                                    participantUserIds: memberships.map(\.userID),
                                    ownUserId: spiralCallUserOfIdentity(identity: rtcSession.ownIdentity))
    }
}
