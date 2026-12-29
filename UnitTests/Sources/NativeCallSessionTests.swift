//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import AVFoundation
import Combine
import Foundation
import LiveKit
import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0063)

/// Abandoned-resume coverage for `NativeCallSession` (audit C1/C10,
/// the wave-5 call audit): `bounded()` deliberately does not cancel the
/// work it abandons, so every await in `start()` and in the rejoin can
/// resume into a call that is already over. These tests pin what such a
/// late resume is allowed to do: nothing the user can hear or see.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct NativeCallSessionTests {
    /// C1 — the P1 of the audit. The user hangs up while the transport
    /// connect is suspended. The late resume used to publish a hot
    /// microphone into the room whose Matrix membership was already left,
    /// overwrite the terminal `.ended` with `.connected`, and hand the
    /// delegate a state that minted a fresh CallKit call. Now: the state
    /// stays ended, the microphone is never requested, and the freshly
    /// made connection is put back.
    @Test
    func hangUpDuringConnectDoesNotResurrectTheCall() async throws {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        let delegate = DelegateSpy()
        session.delegate = delegate

        let startTask = Task { await session.start() }
        try await waitUntil { transport.connectUrlTokenCallsCount == 1 }

        // The hang-up lands while start() is suspended inside connect. It
        // sees `isConnected == false` and rightly skips the transport
        // teardown — there is nothing connected yet.
        await session.stop()
        #expect(session.state == .ended(reason: .userHungUp))

        // The abandoned connect resumes into the dead call.
        gate.open()
        await startTask.value

        #expect(session.state == .ended(reason: .userHungUp),
                "a late start resume must never overwrite the terminal state")
        #expect(transport.setMicrophoneEnabledCallsCount == 0,
                "the microphone must never be requested on a call the user already ended")
        #expect(transport.disconnectCallsCount == 1,
                "the connection the late resume made is its own to put back")
        #expect(!delegate.states.contains(.connected),
                "the delegate must never learn `.connected` for a dead call — that is what minted the ghost CallKit call")
    }

    /// C1, earlier await: the hang-up lands while the join is suspended.
    /// Nothing was connected, so the only correct outcome is silence — no
    /// credentials fetch, no connect, no state change.
    @Test
    func hangUpDuringJoinStopsTheStartCold() async throws {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        let gate = Gate()
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            await gate.wait()
            return .success(())
        }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)

        let startTask = Task { await session.start() }
        try await waitUntil { rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 1 }

        await session.stop()
        gate.open()
        await startTask.value

        #expect(session.state == .ended(reason: .userHungUp))
        #expect(transport.connectUrlTokenCallsCount == 0,
                "an abandoned start must not open a transport at all")
    }

    /// C10 — the rejoin twin. A hard disconnect puts the call into
    /// `.reconnecting`; the reconnect attempt's connect wedges; the user
    /// hangs up. The late connect resume used to leave a live, unowned
    /// connection behind (`guard case .reconnecting` returned without
    /// disconnecting). Now it puts the connection back.
    @Test
    func hangUpDuringRejoinDisconnectsTheLateTransport() async throws {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()

        // A fully successful start first — instant mocks all the way.
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        #expect(session.state == .connected)

        // The transport drops with an error → the session attempts ONE
        // rejoin, whose connect wedges on the gate.
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.connectUrlTokenCallsCount == 2 }
        #expect(session.state == .reconnecting)

        // The user gives up and hangs up while the rejoin is suspended.
        await session.stop()
        let disconnectsAtHangUp = transport.disconnectCallsCount

        gate.open()
        try await waitUntil { transport.disconnectCallsCount > disconnectsAtHangUp }

        #expect(session.state == .ended(reason: .userHungUp),
                "a late rejoin resume must never resurrect the call")
        #expect(transport.disconnectCallsCount > disconnectsAtHangUp,
                "the connection the late rejoin made must be put back, not leaked")
    }

    /// Audit wave 8 — a media-services reset invalidates the category, the
    /// active flag and the engine's units, and nothing observed it: the call
    /// sat connected, timing and silent, while `isSessionActive` kept the
    /// fail-open from ever running. Ending honestly IS the recovery — the
    /// user redials into a fresh audio world.
    @Test
    func aMediaServicesResetEndsTheCallInsteadOfLeavingItSilent() async throws {
        let rtcSession = makeRTCSession()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: makeTransport(),
                                        endToneDuration: .zero)

        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification,
                                        object: nil)

        try await waitUntil {
            if case .ended(reason: .failed) = session.state { return true }
            return false
        }
        #expect(rtcSession.leaveCallsCount == 1,
                "the membership must be withdrawn — a silent zombie on peers' rosters is the exact symptom this ends")
    }

    /// Device day 2026-09-02. Tapping the camera-flip button a few times in
    /// a row broke the camera: LiveKit answered `deviceNotFound` ("No camera
    /// video capture devices available") and the picture stayed on the old
    /// lens for the rest of the call.
    ///
    /// The capturer flips its own `position` and THEN restarts the capture
    /// session, so two overlapping switches read each other's half-applied
    /// position and tear the session down mid-start. Nothing serialized them:
    /// five affordances send `.switchCamera` and each spawns its own `Task`.
    ///
    /// This pins the latch — and pins that it RELEASES, because a latch that
    /// wedges would disable the camera button for the rest of the call, which
    /// is the same bug wearing a different hat.
    @Test
    func anOverlappingCameraSwitchIsDroppedAndTheLatchReleases() async throws {
        let transport = makeTransport()
        let gate = Gate()
        transport.switchCameraClosure = { await gate.wait() }

        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .video, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)

        let first = Task { await session.switchCamera() }
        try await waitUntil { transport.switchCameraCallsCount == 1 }

        // The impatient second tap, while the capturer is still restarting.
        // Spawned rather than awaited so that a MISSING latch fails this
        // test in milliseconds instead of deadlocking on the closed gate.
        let second = Task { await session.switchCamera() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.switchCameraCallsCount == 1,
                "an overlapping switch must never reach the capturer — concurrent restarts are what broke it")

        gate.open()
        await first.value
        await second.value
        #expect(transport.switchCameraCallsCount == 1)

        // A deliberate switch after the first one finished must work.
        await session.switchCamera()
        #expect(transport.switchCameraCallsCount == 2,
                "the latch must release — a stuck latch disables the camera for the whole call")
    }

    @Test
    func hangUpDuringMicrophonePublishNeverStartsTheCamera() async throws {
        let transport = makeTransport()
        let gate = Gate()
        transport.setMicrophoneEnabledClosure = { _ in await gate.wait() }
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .video, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        let startTask = Task { await session.start() }
        try await waitUntil { transport.setMicrophoneEnabledCallsCount == 1 }
        await session.stop()
        gate.open()
        await startTask.value

        // The hang-up's own camera off (which reaches a camera still being built) is the only camera call.
        #expect(transport.setCameraEnabledReceivedInvocations == [false],
                "a microphone publish completing after hang-up must not turn on the camera")
        #expect(session.state == .ended(reason: .userHungUp))
    }

    @Test
    func finishingAJoinWhileHeldPreservesTheHold() async throws {
        let transport = makeTransport()
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        let task = Task { await session.start() }
        try await waitUntil { transport.connectUrlTokenCallsCount == 1 }
        session.setOnHold(true)
        gate.open()
        await task.value

        #expect(session.state == .onHold, "finishing a join must not override CallKit's hold")
        session.setOnHold(false)
        #expect(session.state == .connected, "resume must use the state reached during the hold")
        await session.stop()
    }

    @Test
    func reconnectingWhileHeldUpdatesTheStateToResume() async {
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        events.send(.isReconnecting)
        session.setOnHold(true)
        events.send(.didReconnect)
        #expect(session.state == .onHold)
        session.setOnHold(false)
        #expect(session.state == .connected, "a reconnect received on hold must not be discarded")
        await session.stop()
    }

    @Test
    func aReconnectStartingOnHoldStillHasADeadline() async throws {
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        reconnectTimeoutDuration: .milliseconds(20),
                                        endToneDuration: .zero)
        await session.start()
        session.setOnHold(true)
        events.send(.isReconnecting)

        try await waitUntil { session.state == .ended(reason: .connectionLost) }
        session.setOnHold(false)
        #expect(session.state == .ended(reason: .connectionLost))
    }

    @Test
    func anEndedCallRefusesDelayedMediaActions() async {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .video, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.stop()

        #expect(await !session.setCameraEnabled(true))
        #expect(await !session.setMicrophoneEnabled(true))
        await session.switchCamera()
        #expect(transport.setCameraEnabledCallsCount == 0)
        #expect(transport.setMicrophoneEnabledCallsCount == 0)
        #expect(transport.switchCameraCallsCount == 0)
        #expect(rtcSession.setMediaCallsCount == 0)
    }

    @Test
    func anOutgoingCallHeldDuringJoinStillAcceptsThePeersDecline() async throws {
        let rtcSession = makeRTCSession()
        let gate = Gate()
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            await gate.wait()
            return .success(())
        }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: makeTransport(),
                                        endToneDuration: .zero)
        let task = Task { await session.start() }
        try await waitUntil { rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 1 }
        session.setOnHold(true)
        gate.open()
        await task.value

        #expect(session.state == .onHold)
        await session.remoteDeclined()
        #expect(session.state == .ended(reason: .declined))
        await session.stop()
    }

    // MARK: - Calling one's own assistant (operator report 2026-09-11)

    private let assistantIdentity = "@assistant-alice:matrix.org:AGENT"

    /// The assistant answers the way the runtime does on prod: its
    /// `m.call.member` lands (the MatrixRTC update), then its media arrives
    /// on the transport a second later.
    private func assistantAnswers(rtc: PassthroughSubject<MatrixRTCSessionUpdate, Never>,
                                  transport: NativeCallTransportMock,
                                  events: PassthroughSubject<NativeCallTransportEvent, Never>,
                                  hasAgentKind: Bool = true) {
        rtc.send(.participantsChanged([.init(userID: "@assistant-alice:matrix.org",
                                             deviceID: "AGENT",
                                             identity: assistantIdentity)]))
        transport.remoteParticipants = [.init(identity: assistantIdentity,
                                              isSpeaking: false,
                                              isAudioEnabled: true,
                                              isAgent: hasAgentKind)]
        events.send(.participantsUpdated)
    }

    /// The DM's other member is the agent. It answers within seconds — its
    /// membership, then its SFU presence — and that must promote the ring to
    /// a conversation, exactly as a human peer's presence does. It rang
    /// until the no-answer timeout on the phone, because presence had been
    /// made human-only to stop a TRANSLATING agent from answering on a
    /// human's behalf.
    @Test
    func theAssistantAnsweringItsOwnDMPromotesTheRing() async throws {
        let rtcSession = makeRTCSession()
        let rtcUpdates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        rtcSession.underlyingUpdates = rtcUpdates.eraseToAnyPublisher()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .assistant),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        #expect(session.state == .ringing)

        assistantAnswers(rtc: rtcUpdates, transport: transport, events: events)
        try await waitUntil { session.state == .connected }

        #expect(session.state == .connected)
        await session.stop()
    }

    /// Walk 2026-10-11: the DM with one's own assistant carries no member
    /// hints since backend `02043c5e`. Routed off that room, the agent's
    /// authorized media must still answer the ring — it rang out at 30 s.
    /// Review 2026-10-11: even when its participant arrives with a standard
    /// kind and no `spiral.agent.state` document yet — the namespace says.
    @Test
    func theAssistantAnswersItsOwnDMThatHasNoMemberHints() async throws {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.isDirect = true
        roomInfo.isDM = true
        roomInfo.isSpace = false
        roomInfo.joinedMembersCount = 2
        roomInfo.activeServiceMembersCount = 0
        roomInfo.serviceMembers = []
        roomInfo.heroes = [RoomHero(userId: "@assistant-alice:matrix.org", displayName: nil, avatarUrl: nil, status: nil, call: nil)]
        roomInfo.joinRule = .invite
        let configuration = NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: [], ownUserID: "@alice:matrix.org")
        #expect(configuration.scope == .assistant)

        let rtcSession = makeRTCSession()
        let rtcUpdates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        rtcSession.underlyingUpdates = rtcUpdates.eraseToAnyPublisher()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: configuration,
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        #expect(session.state == .ringing)

        assistantAnswers(rtc: rtcUpdates, transport: transport, events: events, hasAgentKind: false)
        try await waitUntil { session.state == .connected }

        #expect(session.state == .connected)
        #expect(session.participants.first { $0.userID == "@assistant-alice:matrix.org" }?.role == .agent)
        await session.stop()
    }

    /// The control: a DM with a HUMAN whose agent attaches for translation.
    /// The agent joins two seconds in; the ring must go on until the human
    /// answers — the rule this fix must not undo.
    @Test
    func aTranslatingAgentDoesNotAnswerAHumansDM() async throws {
        let rtcSession = makeRTCSession()
        let rtcUpdates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        rtcSession.underlyingUpdates = rtcUpdates.eraseToAnyPublisher()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        #expect(session.state == .ringing)

        assistantAnswers(rtc: rtcUpdates, transport: transport, events: events)
        try await Task.sleep(for: .milliseconds(100))

        #expect(session.state == .ringing, "an attached agent must not answer for the human")
        #expect(!session.agents.isAnswered, "and is shown waiting until they do")
        await session.stop()
    }

    /// And when the assistant leaves its own DM call, the call ends — the
    /// user must not sit in an empty room with the ringback long gone.
    @Test
    func theAssistantLeavingItsOwnDMEndsTheCall() async throws {
        let rtcSession = makeRTCSession()
        let rtcUpdates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        rtcSession.underlyingUpdates = rtcUpdates.eraseToAnyPublisher()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .assistant),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        assistantAnswers(rtc: rtcUpdates, transport: transport, events: events)
        try await waitUntil { session.state == .connected }

        rtcUpdates.send(.participantsChanged([]))
        transport.remoteParticipants = []
        events.send(.participantsUpdated)
        try await waitUntil { session.state == .ended(reason: .remoteEnded) }

        #expect(session.state == .ended(reason: .remoteEnded))
    }

    // MARK: - Audit 2026-09-05 (Brief 0067 follow-up)

    /// Hang-up used to leave the microphone publishing through the end tone
    /// and the bounded Matrix leave — up to ~4.6 s of hot mic after the
    /// screen had gone. The first thing a hang-up does now is stop local
    /// media; the leave and the disconnect come after.
    @Test
    func hangUpMutesLocalMediaBeforeLeavingTheRoom() async throws {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        #expect(session.state == .connected)
        transport.underlyingIsMicrophoneEnabled = true

        // Gate the Matrix leave so we can observe the order of operations.
        let leaveGate = Gate()
        rtcSession.leaveClosure = { await leaveGate.wait(); return .success(()) }
        let stopTask = Task { await session.stop() }
        try await waitUntil { rtcSession.leaveCallsCount == 1 }

        #expect(transport.setMicrophoneEnabledReceivedInvocations.last == false,
                "the microphone must be off before the Matrix leave starts, not after the transport disconnect")
        #expect(transport.disconnectCallsCount == 0, "the disconnect still comes after the leave")

        leaveGate.open()
        await stopTask.value
        #expect(session.state == .ended(reason: .userHungUp))
        #expect(transport.disconnectCallsCount == 1)
    }

    /// Operator, 2026-09-07, on the phone: crackling after every ANSWERED
    /// call, never after a ring hung up mid-ringback. The device log had
    /// 741 "The call microphone refused a CallKit mute change" lines in
    /// three hang-ups, 16 ms apart: CallKit re-issues a FAILED mute action
    /// every audio frame, and each retry toggled the live engine. A mute
    /// during teardown is already true and must say so.
    @Test
    func aMuteAskedOfAnEndingCallIsAlreadyTrueAndAnUnmuteIsRefused() async throws {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()

        let leaveGate = Gate()
        rtcSession.leaveClosure = { await leaveGate.wait(); return .success(()) }
        let stopTask = Task { await session.stop() }
        try await waitUntil { rtcSession.leaveCallsCount == 1 }
        let microphoneCalls = transport.setMicrophoneEnabledCallsCount

        #expect(await session.setMicrophoneEnabled(false), "the microphone is already silent")
        #expect(await !(session.setMicrophoneEnabled(true)), "nothing may start publishing again")
        #expect(transport.setMicrophoneEnabledCallsCount == microphoneCalls,
                "neither answer may touch the transport under teardown")

        leaveGate.open()
        await stopTask.value
        #expect(await session.setMicrophoneEnabled(false))
    }

    /// Operator, 2026-09-07: "the end tones, then crackling after the call".
    /// The engine was parked only after the transport had pulled its tracks
    /// out from under the running voice-processing unit — and the end cue
    /// played through that unit, which ducks it. The engine is parked at the
    /// hang-up point now: before the cue, before the leave, before the
    /// disconnect.
    @Test
    func hangUpParksTheEngineBeforeTheEndCueAndTheTransportTeardown() async throws {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        NativeCallAudio.callKitDidActivate()
        #expect(NativeCallAudio.isEngineAvailable)

        let leaveGate = Gate()
        rtcSession.leaveClosure = { await leaveGate.wait(); return .success(()) }
        let stopTask = Task { await session.stop() }
        try await waitUntil { rtcSession.leaveCallsCount == 1 }
        #expect(!NativeCallAudio.isEngineAvailable,
                "the engine must be parked before the Matrix leave, i.e. before the transport is torn down")
        #expect(transport.disconnectCallsCount == 0)

        leaveGate.open()
        await stopTask.value
        #expect(session.state == .ended(reason: .userHungUp))
    }

    /// The GSM call's audio interruption can land before CallKit's hold
    /// action. CallKit's hold must still be recorded, or the interruption's
    /// end resumes the call under the other one — microphone open to the
    /// peers, silent to the user.
    @Test
    func aCallKitHoldOnAnAlreadyInterruptedCallStillLatches() async throws {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        #expect(session.state == .connected)

        // The interruption holds the call first, then CallKit says hold.
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification,
                                        object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try await waitUntil { session.state == .onHold }
        session.setOnHold(true)

        // The interruption ends while CallKit still holds: no resume.
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification,
                                        object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.state == .onHold, "CallKit's hold outlives the interruption")
        #expect(transport.announceHoldReceivedInvocations == [true], "no resume was announced to the peers")

        session.setOnHold(false)
        #expect(session.state == .connected)
        await session.stop()
    }

    /// A call held behind another (call waiting) is ending while the OTHER
    /// call is on the engine: its hang-up must leave the engine alone.
    @Test
    func aHeldCallHangingUpLeavesTheEngineToTheActiveCall() async {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        session.setOnHold(true)
        // The call in front holds the audio too (its session's claim and
        // CallKit's), so this session's own release is not the last one.
        let callInFront = NativeCallAudio.configureForCallKitActivation()
        NativeCallAudio.callKitDidActivate()
        #expect(NativeCallAudio.isEngineAvailable)

        await session.stop()
        #expect(NativeCallAudio.isEngineAvailable,
                "the engine belongs to the call in front; the held one's teardown must not park it")
        NativeCallAudio.releaseAfterCallKit(owner: callInFront)
    }

    /// The timeout-winning twin of `hangUpDuringConnectDoesNotResurrectTheCall`:
    /// `bounded()` gives up on the connect, `failStart` runs with
    /// `isConnected == false` and skips the transport teardown — and the
    /// connect then SUCCEEDS with nobody owning it. The work that can finish
    /// late owns its own cleanup now.
    @Test
    func connectFinishingAfterItsTimeoutIsDisconnected() async throws {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        transportConnectTimeout: .milliseconds(100),
                                        endToneDuration: .zero)
        await session.start()
        guard case .ended(.failed) = session.state else {
            Issue.record("the timed-out connect must fail the start, got \(session.state)")
            return
        }
        #expect(transport.disconnectCallsCount == 0, "nothing was connected when the start failed")

        gate.open()
        try await waitUntil { transport.disconnectCallsCount == 1 }
        #expect(transport.setMicrophoneEnabledCallsCount == 0,
                "a connection nobody owns must never publish the microphone")
        if case .ended(.failed) = session.state {} else {
            Issue.record("the late connect must not overwrite the terminal state")
        }
    }

    /// Same hole on the rejoin path: the reconnect's bounded connect times
    /// out, `stop(.connectionLost)` tears down the torn transport, then the
    /// connect completes into a session that already ended.
    @Test
    func rejoinConnectFinishingAfterItsTimeoutIsDisconnected() async throws {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.connectUrlTokenClosure = { _, _ in }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        transportConnectTimeout: .milliseconds(100),
                                        endToneDuration: .zero)
        await session.start()
        #expect(session.state == .connected)

        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.connectUrlTokenCallsCount == 2 }
        try await waitUntil { session.state == .ended(reason: .connectionLost) }
        let disconnectsAtTimeout = transport.disconnectCallsCount

        gate.open()
        try await waitUntil { transport.disconnectCallsCount > disconnectsAtTimeout }
        #expect(session.state == .ended(reason: .connectionLost))
        #expect(transport.setMicrophoneEnabledReceivedInvocations.filter { $0 }.count == 1,
                "the late rejoin must not republish the microphone (one publish: the original start)")
        #expect(transport.restoreMicrophoneCallsCount == 0)
    }

    // MARK: - Hold visible to the peer (Brief 0068 Slice 1)

    /// A hold mutes the publications and tells the room; the resume tells
    /// the room and restores the exact intent — a microphone the user had
    /// muted BEFORE the hold must not come back on.
    @Test
    func aHoldMutesAndAnnouncesAndTheResumeRestoresTheIntent() async throws {
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in }
        transport.setMicrophoneEnabledClosure = { enabled in transport.underlyingIsMicrophoneEnabled = enabled }
        transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        #expect(session.state == .connected)
        #expect(transport.isMicrophoneEnabled)

        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(!transport.isMicrophoneEnabled, "held: the microphone publication is muted underneath")

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        try await waitUntil { transport.isMicrophoneEnabled }

        // Muted before the hold → still muted after the resume.
        await session.setMicrophoneEnabled(false)
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations.count == 3 }
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.count == 4 }
        // start: on; hold 1: off; resume 1: on; user: off; hold 2 + resume 2: nothing.
        #expect(transport.setMicrophoneEnabledReceivedInvocations == [true, false, true, false],
                "the resume restores the user's intent, not \"on\"")
        #expect(!transport.isMicrophoneEnabled)
        await session.stop()
    }

    /// The other way into a hold — a GSM call taking the audio session —
    /// must tell the peers too, and our own row says "On hold", not
    /// "muted", for the duration.
    @Test
    func anAudioInterruptionAnnouncesTheHoldAndMarksTheLocalRow() async throws {
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in }
        transport.setMicrophoneEnabledClosure = { enabled in transport.underlyingIsMicrophoneEnabled = enabled }
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        #expect(session.state == .connected)

        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification,
                                        object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(session.state == .onHold)
        #expect(session.participants.first(where: \.isLocal)?.isOnHold == true,
                "our own row reads \"On hold\", never a mute the user did not make")

        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification,
                                        object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        try await waitUntil { transport.isMicrophoneEnabled }
        #expect(session.participants.first(where: \.isLocal)?.isOnHold == false)
        await session.stop()
    }

    /// A hold that begins while the connect is still in flight has nobody
    /// to tell; the join that then publishes a microphone into the held
    /// call must mute it and announce — the peer never saw a live mic.
    @Test
    func aJoinFinishingUnderAHoldMutesAndAnnounces() async throws {
        let transport = makeTransport()
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        transport.setMicrophoneEnabledClosure = { enabled in transport.underlyingIsMicrophoneEnabled = enabled }
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        let task = Task { await session.start() }
        try await waitUntil { transport.connectUrlTokenCallsCount == 1 }
        session.setOnHold(true)
        #expect(transport.announceHoldCallsCount == 0, "nothing connected: nothing to announce yet")

        gate.open()
        await task.value
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(session.state == .onHold)
        #expect(!transport.isMicrophoneEnabled, "the just-published microphone is muted under the hold")
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        await session.stop()
    }

    // MARK: - Harness

    private func makeRTCSession() -> MatrixRTCSessionMock {
        let rtcSession = MatrixRTCSessionMock()
        rtcSession.underlyingOwnIdentity = "@alice:matrix.org:DEVICE"
        rtcSession.underlyingUpdates = Empty().eraseToAnyPublisher()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .success(())
        rtcSession.setMediaReturnValue = .success(())
        rtcSession.rtcNotificationEventIDReturnValue = "$ring:matrix.org"
        rtcSession.transportCredentialsReturnValue = URL(string: "wss://rtc.example.org")
            .map { .success(.init(url: $0, token: "token", identity: "@alice:matrix.org:DEVICE")) }
        rtcSession.leaveReturnValue = .success(())
        rtcSession.membershipsReturnValue = .success([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")])
        return rtcSession
    }

    private func makeTransport(_ transport: NativeCallTransportMock = NativeCallTransportMock()) -> NativeCallTransportMock {
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.remoteParticipants = []
        transport.remoteTracks = []
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.underlyingCanCameraRunOutsideApp = false
        transport.underlyingIsCameraCapturing = true
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }
        return transport
    }

    /// Spin until `condition` holds. The deadline is a hang guard, so a regression fails the test instead of wedging
    /// the suite, not a budget: a loaded Mac doesn't reach it by being slow.
    private func waitUntil(sourceLocation: SourceLocation = #_sourceLocation, _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("condition not reached in 30 s", sourceLocation: sourceLocation)
                return
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}

// MARK: - A call joined after its caller left (follow-up L1a)

extension NativeCallSessionTests {
    private static let bob = MatrixRTCParticipant(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")

    /// An answer joins without ringing. When the caller hung up after the
    /// answer's screen came up, nobody was ever there to leave, so the call
    /// sat connected and empty until the user hung up.
    @Test
    func anAnswerWhoseCallerIsGoneEnds() async throws {
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: makeTransport(),
                                        peerWaitDuration: .milliseconds(100),
                                        endToneDuration: .zero)

        await session.start()
        #expect(session.state == .connected)

        try await waitUntil { session.state == .ended(reason: .remoteEnded) }
    }

    /// The group twin: everyone the answer was joining has gone.
    @Test
    func aGroupAnswerWithNobodyLeftEnds() async throws {
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: makeTransport(),
                                        peerWaitDuration: .milliseconds(100),
                                        endToneDuration: .zero)

        await session.start()

        try await waitUntil { session.state == .ended(reason: .everyoneLeft) }
    }

    /// A caller whose membership reaches us only after the media is up (a
    /// slow sync) is there: the wait must not end that answer. Their later
    /// hang-up ends it the usual way.
    @Test
    func aPeerSeenWithinTheWaitKeepsTheAnswer() async throws {
        let rtcSession = makeRTCSession()
        let rtcUpdates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        rtcSession.underlyingUpdates = rtcUpdates.eraseToAnyPublisher()
        let transport = makeTransport()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        peerWaitDuration: .milliseconds(300),
                                        endToneDuration: .zero)
        await session.start()

        rtcUpdates.send(.participantsChanged([Self.bob]))
        try await Task.sleep(for: .milliseconds(450))
        #expect(!hasBegunEnding(transport), "the caller is there")
        #expect(session.state == .connected)

        rtcUpdates.send(.participantsChanged([]))
        try await waitUntil { session.state == .ended(reason: .remoteEnded) }
    }

    /// A call this device starts waits for others as long as it rings (a
    /// DM) or for good (a group): nobody being there yet is not an end.
    @Test
    func aFreshGroupCallDoesNotWaitForAPeer() async throws {
        let transport = makeTransport()
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        peerWaitDuration: .milliseconds(50),
                                        endToneDuration: .zero)
        await session.start()
        try await Task.sleep(for: .milliseconds(350))

        #expect(!hasBegunEnding(transport))
        #expect(session.state == .connected)
        await session.stop()
    }
}

// MARK: - The peer wait counts anybody on the SFU (review of L1a)

extension NativeCallSessionTests {
    private static let mutedBobOnTheSFU = NativeCallTransportParticipant(identity: bob.identity, isSpeaking: false, isAudioEnabled: false)

    /// A stop has begun: the first thing it does to a connected call is mute
    /// it. Read rather than the state, which stays live through the end tone.
    private func hasBegunEnding(_ transport: NativeCallTransportMock) -> Bool {
        transport.setMicrophoneEnabledReceivedInvocations.contains(false)
    }

    /// The drawings read the voices through the session, and a call on hold has none to hear: ours held rests all of them,
    /// theirs held rests that person's.
    @Test
    func aHeldCallsVoicesReadAsSilence() async throws {
        let transport = TalkingTransport()
        _ = makeTransport(transport)
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.setMicrophoneEnabledClosure = { _ in }
        transport.announceHoldClosure = { _ in }
        func people(bobHolds: Bool) -> [NativeCallTransportParticipant] {
            [.init(identity: "@bob:matrix.org:BOB", isSpeaking: true, isAudioEnabled: true, isOnHold: bobHolds),
             .init(identity: "@carol:matrix.org:CAROL", isSpeaking: true, isAudioEnabled: true)]
        }
        transport.remoteParticipants = people(bobHolds: false)
        transport.levels = ["@alice:matrix.org": 0.05, "@bob:matrix.org": 0.2, "@carol:matrix.org": 0.1]
        let rtcSession = makeRTCSession()
        let rtcUpdates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        rtcSession.underlyingUpdates = rtcUpdates.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        rtcUpdates.send(.participantsChanged(["bob", "carol"].map {
            .init(userID: "@\($0):matrix.org", deviceID: $0.uppercased(), identity: "@\($0):matrix.org:\($0.uppercased())")
        }))
        try await waitUntil { session.participants.count == 3 }
        let reader = try #require(session.voiceLevelReader)
        #expect(reader.voiceLevel(forUserID: "@bob:matrix.org") == 0.2)
        #expect(reader.loudestVoiceLevel == 0.2)

        transport.remoteParticipants = people(bobHolds: true)
        events.send(.participantsUpdated)
        try await waitUntil { session.participants.first { $0.userID == "@bob:matrix.org" }?.isOnHold == true }
        #expect(reader.voiceLevel(forUserID: "@bob:matrix.org") == 0)
        #expect(reader.voiceLevel(forUserID: "@carol:matrix.org") == 0.1, "the others go on")
        #expect(reader.loudestVoiceLevel == 0.1)

        session.setOnHold(true)
        #expect(session.state == .onHold)
        for person in ["@alice:matrix.org", "@bob:matrix.org", "@carol:matrix.org"] {
            #expect(reader.voiceLevel(forUserID: person) == 0)
        }
        #expect(reader.loudestVoiceLevel == 0)

        session.setOnHold(false)
        #expect(reader.voiceLevel(forUserID: "@carol:matrix.org") == 0.1, "back with the call, not with its microphone")
        transport.remoteParticipants = people(bobHolds: false)
        events.send(.participantsUpdated)
        try await waitUntil { reader.loudestVoiceLevel == 0.2 }
        await session.stop()
    }

    /// Somebody whose key is awaited, or doesn't fit, sends what nobody can hear: no ring moves for them on any screen.
    @Test
    func aVoiceNobodyCanDecryptMovesNothing() async throws {
        let transport = TalkingTransport()
        _ = makeTransport(transport)
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.connectUrlTokenClosure = { _, _ in }
        let bob = "@bob:matrix.org", identity = "@bob:matrix.org:BOB"
        transport.remoteParticipants = [.init(identity: identity, isSpeaking: true, isAudioEnabled: true)]
        transport.levels = [bob: 0.2]
        let rtcSession = makeRTCSession()
        let rtcUpdates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        rtcSession.underlyingUpdates = rtcUpdates.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: true,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        rtcUpdates.send(.participantsChanged([.init(userID: bob, deviceID: "BOB", identity: identity)]))
        func state() -> NativeCallParticipant.MediaState? {
            session.participants.first { $0.userID == bob }?.mediaState
        }
        let reader = try #require(session.voiceLevelReader)
        try await waitUntil { state() == .waitingForKeys }
        #expect(reader.voiceLevel(forUserID: bob) == 0)
        #expect(reader.loudestVoiceLevel == 0)

        rtcUpdates.send(.encryptionKeyReceived(.init(participantIdentity: identity, index: 0, key: Data([1]))))
        try await waitUntil { state() == .connected }
        #expect(reader.voiceLevel(forUserID: bob) == 0.2)

        events.send(.encryptionHealthChanged(identity: identity, isHealthy: false))
        try await waitUntil { state() == .waitingForKeys }
        #expect(reader.voiceLevel(forUserID: bob) == 0, "the key doesn't fit")
        #expect(reader.loudestVoiceLevel == 0)
        await session.stop()
    }

    /// A preview's transport reads no level: no reader, so the drawings show their picture at rest.
    @Test
    func aTransportWithoutLevelsGivesNoReader() {
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: makeTransport())
        #expect(session.voiceLevelReader == nil)
    }

    private final class TalkingTransport: NativeCallTransportMock, NativeCallVoiceLevelReading, @unchecked Sendable {
        var levels: [String: Double] = [:]

        func voiceLevel(forUserID userID: String) -> Double {
            levels[userID] ?? 0
        }

        var loudestVoiceLevel: Double {
            levels.values.max() ?? 0
        }
    }

    /// A caller on the SFU whose membership has not synced (a cold launch
    /// from a VoIP push) and who is muted with the camera off is in the
    /// call. The leave rules' presence counts such a participant only with
    /// live media, so the wait ended the answer as `.remoteEnded`.
    @Test
    func aMutedCallerOnlyOnTheSFUKeepsTheAnswer() async throws {
        let transport = makeTransport()
        transport.remoteParticipants = [Self.mutedBobOnTheSFU]
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        peerWaitDuration: .milliseconds(50),
                                        endToneDuration: .zero)
        await session.start()
        try await Task.sleep(for: .milliseconds(350))

        #expect(!hasBegunEnding(transport))
        #expect(session.state == .connected)
        await session.stop()
    }

    /// The leave rules never saw that caller, so when they go before their
    /// membership arrives, the wait starts over and ends the call.
    @Test
    func aCallerOnlyOnTheSFUWhoLeavesEndsTheCallAfterTheWait() async throws {
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.remoteParticipants = [Self.mutedBobOnTheSFU]
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        peerWaitDuration: .milliseconds(50),
                                        endToneDuration: .zero)
        await session.start()
        try await Task.sleep(for: .milliseconds(350))
        #expect(!hasBegunEnding(transport), "precondition: the caller keeps the call")

        transport.remoteParticipants = []
        events.send(.participantsUpdated)

        try await waitUntil { session.state == .ended(reason: .remoteEnded) }
    }
}

// MARK: - The peer wait and a reconnect (review of L1a)

extension NativeCallSessionTests {
    /// A full reconnect empties LiveKit's roster. A caller only on the SFU
    /// was then nobody, and the restarted wait ended the answer while the
    /// reconnect still had its budget. The wait sits out a reconnect and
    /// looks again once the transport is back.
    @Test
    func aReconnectDoesNotEndAnAnswerWhoseCallerIsOnlyOnTheSFU() async throws {
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.remoteParticipants = [Self.mutedBobOnTheSFU]
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        peerWaitDuration: .milliseconds(100),
                                        endToneDuration: .zero)
        await session.start()

        events.send(.isReconnecting)
        transport.remoteParticipants = []
        events.send(.participantsUpdated)
        try await Task.sleep(for: .milliseconds(250))
        #expect(session.state == .reconnecting)
        #expect(!hasBegunEnding(transport), "the caller cannot be seen while the transport is down")

        transport.remoteParticipants = [Self.mutedBobOnTheSFU]
        events.send(.didReconnect)
        try await Task.sleep(for: .milliseconds(250))
        #expect(session.state == .connected)
        #expect(!hasBegunEnding(transport), "the caller is back")

        transport.remoteParticipants = []
        events.send(.participantsUpdated)
        try await waitUntil { session.state == .ended(reason: .remoteEnded) }
    }
}

// MARK: - A muted microphone after a new connection (AGENT-PLATFORM (1.0.5))

extension NativeCallSessionTests {
    private func makeMutedCall(permission: AVAuthorizationStatus = .authorized,
                               request: @escaping () async -> Bool = { true }) async -> (NativeCallSession, NativeCallTransportMock, PassthroughSubject<NativeCallTransportEvent, Never>) {
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.connectUrlTokenClosure = { _, _ in }
        transport.underlyingIsMicrophoneEnabled = false
        transport.setMicrophoneEnabledClosure = { enabled in transport.underlyingIsMicrophoneEnabled = enabled }
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        microphoneAccess: .init(permission: { permission }, isAppActive: { true }, request: request),
                                        endToneDuration: .zero)
        await session.start()
        await session.setMicrophoneEnabled(false)
        return (session, transport, events)
    }

    @Test("A muted microphone a full reconnect took down is put back, and the call still reads muted")
    func mutedMicrophoneLost() async throws {
        let (session, transport, events) = await makeMutedCall()
        let asked = transport.setMicrophoneEnabledReceivedInvocations
        #expect(transport.restoreMicrophoneCallsCount == 0)

        events.send(.microphoneLost)
        try await waitUntil { transport.restoreMicrophoneCallsCount == 1 }

        #expect(session.participants.first(where: \.isLocal)?.isAudioEnabled == false)
        #expect(transport.setMicrophoneEnabledReceivedInvocations == asked, "nothing but the restoring touches it")
        await session.stop()
    }

    @Test("One that failed to come back is tried again after the next reconnect")
    func mutedMicrophoneAfterTheNextReconnect() async throws {
        let (session, transport, events) = await makeMutedCall()
        transport.restoreMicrophoneThrowableError = CancellationError()
        events.send(.microphoneLost)
        events.send(.isReconnecting)
        #expect(session.state == .reconnecting)

        let calls = transport.restoreMicrophoneCallsCount
        transport.restoreMicrophoneThrowableError = nil
        events.send(.didReconnect)
        try await waitUntil { transport.restoreMicrophoneCallsCount > calls }
        #expect(session.state == .connected)
        await session.stop()
    }

    @Test("A hold wins over the restoring, which waits for the resume")
    func mutedMicrophoneLostOnHold() async throws {
        let (session, transport, events) = await makeMutedCall()
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }

        events.send(.microphoneLost)
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.restoreMicrophoneCallsCount == 0, "another call has the audio")

        session.setOnHold(false)
        try await waitUntil { transport.restoreMicrophoneCallsCount == 1 }
        #expect(!transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("An ended call puts nothing back")
    func mutedMicrophoneLostAtTheEnd() async throws {
        let (session, transport, events) = await makeMutedCall()
        await session.stop()

        events.send(.microphoneLost)
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.restoreMicrophoneCallsCount == 0)
    }

    @Test("Without iOS's permission nothing is put back and nobody is asked", arguments: [AVAuthorizationStatus.notDetermined, .denied])
    func mutedMicrophoneWithoutPermission(_ permission: AVAuthorizationStatus) async throws {
        var questions = 0
        let (session, transport, events) = await makeMutedCall(permission: permission, request: {
            questions += 1
            return false
        })
        let questionsAtTheStart = questions

        events.send(.microphoneLost)
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.restoreMicrophoneCallsCount == 0)
        #expect(questions == questionsAtTheStart)
        await session.stop()
    }

    @Test("A mute before the call has a microphone, CallKit's among them: it starts muted, and nothing live is published")
    func mutedBeforeTheMicrophone() async throws {
        let transport = makeTransport()
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        transport.underlyingIsMicrophoneEnabled = false
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        let start = Task { await session.start() }
        try await waitUntil { transport.connectUrlTokenCallsCount == 1 }

        #expect(await session.setMicrophoneEnabled(false))
        gate.open()
        await start.value

        #expect(session.state == .connected)
        #expect(transport.startMutedMicrophoneCallsCount == 1)
        #expect(transport.setMicrophoneEnabledCallsCount == 0)

        #expect(await session.setMicrophoneEnabled(true))
        #expect(transport.setMicrophoneEnabledReceivedInvocations == [true], "from now on the change is the transport's")
        await session.stop()
    }

    @Test("A mute before the call has even begun to start, as CallKit's from the lock screen, counts")
    func mutedBeforeTheStart() async {
        let transport = makeTransport()
        transport.underlyingIsMicrophoneEnabled = false
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)

        #expect(await session.setMicrophoneEnabled(false))
        await session.start()

        #expect(transport.startMutedMicrophoneCallsCount == 1)
        #expect(transport.setMicrophoneEnabledReceivedInvocations.allSatisfy { !$0 }, "nothing live is published")
        await session.stop()
    }

    /// Connecting until the gate opens.
    private func makeConnectingVideoCall(until gate: Gate, cameraTurns: CameraTurns? = nil) async throws -> (NativeCallSession, NativeCallTransportMock, Task<Void, Never>) {
        let (session, transport) = makeVideoSession(cameraTurns: cameraTurns)
        transport.underlyingIsMicrophoneEnabled = false
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        let start = Task { await session.start() }
        try await waitUntil { transport.connectUrlTokenCallsCount == 1 }
        return (session, transport, start)
    }

    @Test("A camera turned off while the call is connecting stays off")
    func cameraOffWhileConnecting() async throws {
        let gate = Gate()
        let (session, transport, start) = try await makeConnectingVideoCall(until: gate)

        #expect(await session.setCameraEnabled(false))
        gate.open()
        await start.value

        #expect(session.state == .connected)
        #expect(!transport.setCameraEnabledReceivedInvocations.contains(true))
        #expect(!transport.isCameraEnabled)

        #expect(await session.setCameraEnabled(true), "from now on the change is the transport's")
        #expect(transport.isCameraEnabled)
        await session.stop()
    }

    @Test("Turned off and on again while the call is connecting, the camera starts as ever")
    func cameraOffAndOnWhileConnecting() async throws {
        let gate = Gate()
        let (session, transport, start) = try await makeConnectingVideoCall(until: gate)

        #expect(await session.setCameraEnabled(false))
        #expect(await session.setCameraEnabled(true))
        gate.open()
        await start.value

        #expect(transport.setCameraEnabledReceivedInvocations.filter { $0 } == [true])
        #expect(transport.isCameraEnabled)
        await session.stop()
    }

    @Test("A hold while the call connects: nothing live goes out, and the resume gives what the start would have")
    func heldWhileConnecting() async throws {
        let gate = Gate()
        let (session, transport, start) = try await makeConnectingVideoCall(until: gate)

        session.setOnHold(true)
        gate.open()
        await start.value
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }

        #expect(session.state == .onHold)
        #expect(!transport.setMicrophoneEnabledReceivedInvocations.contains(true), "a held person isn't heard, not for a moment")
        #expect(transport.startMutedMicrophoneCallsCount == 1)
        #expect(!transport.setCameraEnabledReceivedInvocations.contains(true))

        session.setOnHold(false)
        try await waitUntil { transport.isMicrophoneEnabled && transport.isCameraEnabled }
        await session.stop()
    }

    @Test("Held and out of sight while the call connects: the camera is the resume's, and comes once the call is resumed and seen, in either order",
          arguments: [true, false], [false, true])
    func heldAndOutOfSightWhileConnecting(isSeenUnderTheHold: Bool, isHoldBehindTheStart: Bool) async throws {
        let gate = Gate()
        let turns = CameraTurns(heldBack: isHoldBehindTheStart ? 2 : nil)
        let (session, transport, start) = try await makeConnectingVideoCall(until: gate, cameraTurns: turns)
        session.setCallSeen(false)
        session.setOnHold(true)
        gate.open()
        await start.value
        turns.letGo()
        // The hold waits behind the camera's step: still there when the call has connected, it tells the peers beside the start,
        // the same word twice.
        try await waitUntil { transport.announceHoldReceivedInvocations == (isHoldBehindTheStart ? [true, true] : [true]) }
        #expect(session.mediaOfTheResume?.camera == true)

        if isSeenUnderTheHold { session.setCallSeen(true) } else { session.setOnHold(false) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.setCameraEnabledReceivedInvocations.contains(true), "still held, or still out of sight")

        if isSeenUnderTheHold { session.setOnHold(false) } else { session.setCallSeen(true) }
        try await waitUntil { transport.isMicrophoneEnabled && transport.isCameraEnabled }
        await session.stop()
    }

    @Test("Muted and held while the call connects: the resume leaves it muted")
    func mutedAndHeldWhileConnecting() async throws {
        let gate = Gate()
        let (session, transport, start) = try await makeConnectingVideoCall(until: gate)

        #expect(await session.setMicrophoneEnabled(false))
        session.setOnHold(true)
        gate.open()
        await start.value
        session.setOnHold(false)
        try await waitUntil { transport.isCameraEnabled }

        #expect(!transport.setMicrophoneEnabledReceivedInvocations.contains(true))
        await session.stop()
    }

    @Test("A hold between the connection and the microphone, while iOS asks for it, counts the same")
    func heldWhileIOSAsks() async throws {
        let transport = makeTransport()
        transport.underlyingIsMicrophoneEnabled = false
        transport.setMicrophoneEnabledClosure = { enabled in transport.underlyingIsMicrophoneEnabled = enabled }
        transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
        let gate = Gate()
        let order = CallOrder()
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .video, scope: .group),
                                        transport: transport,
                                        microphoneAccess: .init(permission: { .notDetermined }, isAppActive: { true }, request: {
                                            order.entries.append("asked")
                                            await gate.wait()
                                            return true
                                        }),
                                        endToneDuration: .zero)
        let start = Task { await session.start() }
        try await waitUntil { order.entries == ["asked"] }

        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        gate.open()
        await start.value
        #expect(!transport.setMicrophoneEnabledReceivedInvocations.contains(true))
        #expect(!transport.setCameraEnabledReceivedInvocations.contains(true))

        session.setOnHold(false)
        try await waitUntil { transport.isMicrophoneEnabled && transport.isCameraEnabled }
        await session.stop()
    }

    @Test("A mute while the call is held isn't undone by the resume")
    func mutedWhileHeld() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        #expect(transport.isMicrophoneEnabled)
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }

        #expect(await session.setMicrophoneEnabled(false))
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }

        #expect(!transport.isMicrophoneEnabled)
        #expect(transport.setMicrophoneEnabledReceivedInvocations.count { $0 } == 1, "only the call's own start")
        await session.stop()
    }

    @Test("A mute right behind a hold, before the hold has looked at the microphone, isn't undone either")
    func mutedRightBehindAHold() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()

        session.setOnHold(true)
        #expect(await session.setMicrophoneEnabled(false))
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }

        #expect(!transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("An unmute while the call is held publishes nothing live; the resume gives it")
    func unmutedWhileHeld() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        #expect(await session.setMicrophoneEnabled(false))
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }

        #expect(await session.setMicrophoneEnabled(true))
        #expect(!transport.isMicrophoneEnabled, "a held person isn't heard")

        session.setOnHold(false)
        try await waitUntil { transport.isMicrophoneEnabled }
        await session.stop()
    }

    @Test("A camera turned on while the call is held goes out with the resume, not before; turned off again, never",
          arguments: [true, false])
    func cameraTurnedOnWhileHeld(staysOn: Bool) async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        #expect(await session.setCameraEnabled(false))
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        let sent = transport.setCameraEnabledReceivedInvocations.count { $0 }

        #expect(await session.setCameraEnabled(true))
        #expect(!transport.isCameraEnabled, "a held person isn't seen")
        #expect(session.mediaOfTheResume?.camera == true, "and the button says what comes")
        if !staysOn { #expect(await session.setCameraEnabled(false)) }
        #expect(transport.setCameraEnabledReceivedInvocations.count { $0 } == sent)

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(transport.isCameraEnabled == staysOn)
        #expect(transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("A camera turned on just before a hold, still waiting its turn then, waits for the resume, which gives the microphone back too")
    func cameraOnOvertakenByAHold() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if !enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        let off = Task { await session.setCameraEnabled(false) }
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.last == false }
        let on = Task { await session.setCameraEnabled(true) }
        try await Task.sleep(for: .milliseconds(20)) // It is on the queue, behind the off.

        session.setOnHold(true)
        gate.open()
        _ = await (off.value, on.value)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(!transport.isCameraEnabled && !transport.isMicrophoneEnabled)
        #expect(transport.setCameraEnabledReceivedInvocations.count { $0 } == 1, "the call's own start")

        session.setOnHold(false)
        try await waitUntil { transport.isCameraEnabled && transport.isMicrophoneEnabled }
        await session.stop()
    }

    @Test("While held the microphone's button says what the resume gives, and changes it; what is live always reads on")
    func theButtonsOfAHeldCall() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        #expect(session.mediaOfTheResume == nil)
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(!transport.isMicrophoneEnabled)
        #expect(session.mediaOfTheResume?.microphone == true)

        #expect(await session.setMicrophoneEnabled(false))
        #expect(session.mediaOfTheResume?.microphone == false)
        #expect(await session.setMicrophoneEnabled(true))
        #expect(session.mediaOfTheResume?.microphone == true)
        #expect(await session.setMicrophoneEnabled(false))

        session.setOnHold(false)
        #expect(session.mediaOfTheResume?.microphone == false, "until the resume is at it")
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(session.mediaOfTheResume == nil)
        #expect(!transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("Held again before the resume had its turn: nothing goes out into the held call, and the next resume gives it all")
    func heldAgainBeforeTheResumesTurn() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        let gate = Gate()
        transport.announceHoldClosure = { _ in await gate.wait() }
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldCallsCount == 1 }
        session.setOnHold(false)
        session.setOnHold(true)

        gate.open()
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, true] }
        #expect(transport.setMicrophoneEnabledReceivedInvocations.count { $0 } == 1, "the call's own start")
        #expect(transport.setCameraEnabledReceivedInvocations.count { $0 } == 1)
        #expect(!transport.isMicrophoneEnabled && !transport.isCameraEnabled)
        #expect(session.mediaOfTheResume?.microphone == true && session.mediaOfTheResume?.camera == true)

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.last == false }
        #expect(transport.isMicrophoneEnabled && transport.isCameraEnabled)
        await session.stop()
    }

    @Test("Held again while the resume is at the microphone or at a slow camera: neither stays live, and the next resume gives both",
          arguments: [true, false])
    func heldAgainDuringTheResume(atTheMicrophone: Bool) async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        let gate = Gate()
        transport.setMicrophoneEnabledClosure = { enabled in
            if enabled, atTheMicrophone { await gate.wait() }
            transport.underlyingIsMicrophoneEnabled = enabled
        }
        transport.setCameraEnabledClosure = { enabled in
            if enabled, !atTheMicrophone { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        session.setOnHold(false)
        try await waitUntil {
            (atTheMicrophone ? transport.setMicrophoneEnabledReceivedInvocations : transport.setCameraEnabledReceivedInvocations).count { $0 } == 2
        }

        session.setOnHold(true)
        if !atTheMicrophone { try await waitUntil { !transport.isMicrophoneEnabled } } // It doesn't wait for the camera.
        gate.open()
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, true] }
        #expect(!transport.isMicrophoneEnabled && !transport.isCameraEnabled)
        #expect(transport.setCameraEnabledReceivedInvocations.count { $0 } == (atTheMicrophone ? 1 : 2))

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.last == false }
        #expect(transport.isMicrophoneEnabled && transport.isCameraEnabled)
        await session.stop()
    }

    @Test("A call that ends just as its microphone comes back from a hold: neither is live after it")
    func endedWhileTheResumeIsAtTheMicrophone() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        let gate = Gate()
        transport.setMicrophoneEnabledClosure = { enabled in
            if enabled { await gate.wait() }
            transport.underlyingIsMicrophoneEnabled = enabled
        }
        session.setOnHold(false)
        try await waitUntil { transport.setMicrophoneEnabledReceivedInvocations.count { $0 } == 2 }

        await session.stop()
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.isMicrophoneEnabled)
        #expect(!transport.isCameraEnabled)
        #expect(transport.setCameraEnabledReceivedInvocations.count { $0 } == 1, "the call's own start")
        #expect(transport.announceHoldReceivedInvocations == [true])
    }

    @Test("A call that ends while the resume is at the camera doesn't leave it on; one that ends while held turns on nothing")
    func endedDuringAHoldOrAtTheCamera() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        session.setOnHold(false)
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.count { $0 } == 2 }
        await session.stop()
        gate.open()
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.last == false }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.isCameraEnabled)

        let (held, heldTransport) = makeVideoSession()
        await held.start()
        held.setOnHold(true)
        try await waitUntil { heldTransport.announceHoldReceivedInvocations == [true] }
        await held.stop()
        held.setOnHold(false)
        #expect(await !held.setCameraEnabled(true))
        #expect(await !held.setMicrophoneEnabled(true))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!heldTransport.isMicrophoneEnabled && !heldTransport.isCameraEnabled)
    }

    @Test("Unmuted while the resume is due, and held again before its turn: the next resume gives it")
    func unmutedWhileTheResumeIsDue() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        #expect(await session.setMicrophoneEnabled(false))
        let gate = Gate()
        transport.announceHoldClosure = { _ in await gate.wait() }
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldCallsCount == 1 }
        session.setOnHold(false)
        #expect(await session.setMicrophoneEnabled(true))
        session.setOnHold(true)
        gate.open()
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, true] }
        #expect(!transport.isMicrophoneEnabled)

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.last == false }
        #expect(transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("A hold that looks at the microphone while an unmute is on its way finds it off: it isn't left live, and comes with the resume")
    func unmuteOvertakenByAHold() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        #expect(await session.setMicrophoneEnabled(false))
        let gate = Gate()
        transport.setMicrophoneEnabledClosure = { enabled in
            if enabled { await gate.wait() }
            transport.underlyingIsMicrophoneEnabled = enabled
        }
        let unmute = Task { await session.setMicrophoneEnabled(true) }
        try await waitUntil { transport.setMicrophoneEnabledReceivedInvocations.last == true }

        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        gate.open()
        _ = await unmute.value
        #expect(!transport.isMicrophoneEnabled)
        #expect(session.mediaOfTheResume?.microphone == true)

        session.setOnHold(false)
        try await waitUntil { transport.isMicrophoneEnabled }
        await session.stop()
    }

    @Test("Muted and at once unmuted while held: the last tap counts, though the mute lands after it")
    func unmutedBehindAMuteWhileHeld() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        let gate = Gate()
        transport.setMicrophoneEnabledClosure = { enabled in
            if !enabled { await gate.wait() }
            transport.underlyingIsMicrophoneEnabled = enabled
        }
        let calls = transport.setMicrophoneEnabledCallsCount
        let mute = Task { await session.setMicrophoneEnabled(false) }
        try await waitUntil { transport.setMicrophoneEnabledCallsCount == calls + 1 }
        #expect(await session.setMicrophoneEnabled(true))
        gate.open()
        _ = await mute.value

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.last == false }
        #expect(transport.isMicrophoneEnabled)
        await session.stop()
    }

    private func makeAudioSession(rtcSession: MatrixRTCSessionMock) -> (NativeCallSession, NativeCallTransportMock) {
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in }
        transport.setMicrophoneEnabledClosure = { enabled in transport.underlyingIsMicrophoneEnabled = enabled }
        transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
        return (NativeCallSession(rtcSession: rtcSession,
                                  isRoomEncrypted: false,
                                  notifyRoom: false,
                                  configuration: .init(media: .audio, scope: .group),
                                  transport: transport,
                                  endToneDuration: .zero), transport)
    }

    @Test("A camera first turned on while an audio call is held comes with all of a camera-on: a video call, on the loudspeaker",
          arguments: [true, false])
    func firstCameraOfAnAudioCallWhileHeld(isSeenAtTheResume: Bool) async throws {
        let rtcSession = makeRTCSession()
        let (session, transport) = makeAudioSession(rtcSession: rtcSession)
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        #expect(!NativeCallAudio.isSpeakerEnabled)
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(await session.setCameraEnabled(true))
        #expect(rtcSession.setMediaReceivedInvocations.last == .audio)
        session.setCallSeen(isSeenAtTheResume)

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.last == false }
        #expect(rtcSession.setMediaReceivedInvocations.last == .video)
        #expect(transport.isCameraEnabled == isSeenAtTheResume)
        if !isSeenAtTheResume {
            session.setCallSeen(true)
            try await waitUntil { transport.isCameraEnabled }
        }
        try await waitUntil { delegate.activeVideo.last == true }
        #expect(NativeCallAudio.isSpeakerEnabled)
        #expect(transport.isMicrophoneEnabled)
        #expect(delegate.downgrades == 0)
        await session.stop()
    }

    @Test("The earpiece picked in a video call stays through a hold, also when it is held again before the camera is back")
    func theRoutePickedBeforeAHoldStays() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        #expect(NativeCallAudio.isSpeakerEnabled)
        NativeCallAudio.setSpeakerEnabled(false)
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        session.setOnHold(false)
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.count { $0 } == 2 }
        session.setOnHold(true)
        gate.open()
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, true] }

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.last == false }
        #expect(transport.isCameraEnabled)
        #expect(!NativeCallAudio.isSpeakerEnabled)
        await session.stop()
    }

    @Test("A camera that doesn't come on with the resume says so, and the call says audio; out of sight, it waits instead",
          arguments: [true, false])
    func cameraFailingAtTheResume(isInFront: Bool) async throws {
        let rtcSession = makeRTCSession()
        let app = AppActivity()
        let (session, transport) = makeVideoSession(rtcSession: rtcSession) { app.isActive }
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        transport.setCameraEnabledClosure = { enabled in
            if enabled {
                app.isActive = isInFront
                throw CancellationError()
            }
            transport.underlyingIsCameraEnabled = enabled
        }

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.last == false }
        #expect(delegate.downgrades == (isInFront ? 1 : 0))
        #expect(rtcSession.setMediaReceivedInvocations.last == (isInFront ? .audio : .video))
        #expect(transport.isMicrophoneEnabled)

        if !isInFront {
            transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
            app.isActive = true
            session.setCallSeen(true)
            try await waitUntil { transport.isCameraEnabled }
        }
        await session.stop()
    }

    @Test("A camera the person turns on that fails as they leave isn't refused: nothing is said, and it comes when they are back",
          arguments: [true, false])
    func ownCameraFailingAsTheyLeave(isStillSeen: Bool) async throws {
        let rtcSession = makeRTCSession()
        let app = AppActivity()
        let (session, transport) = makeVideoSession(rtcSession: rtcSession) { app.isActive }
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        #expect(await session.setCameraEnabled(false))
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if enabled {
                await gate.wait()
                throw CancellationError()
            }
            transport.underlyingIsCameraEnabled = enabled
        }
        let stops = transport.stopCameraStartCallsCount
        let on = Task { await session.setCameraEnabled(true) }
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.last == true }

        app.isActive = false
        if !isStillSeen {
            session.setCallSeen(false)
            try await waitUntil { transport.stopCameraStartCallsCount > stops }
        } // else the app has left, and its screen hasn't been told yet.
        gate.open()
        #expect(await on.value, "the controls would say that the camera couldn't be turned on")
        #expect(delegate.downgrades == 0)
        #expect(rtcSession.setMediaReceivedInvocations.last == .video)

        transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
        app.isActive = true
        session.setCallSeen(true)
        try await waitUntil { transport.isCameraEnabled }
        await session.stop()
    }

    @Test("A camera turned off while the held call was still publishing its microphone stays off through the resume")
    func cameraOffInAHoldInsideTheStart() async throws {
        let (session, transport) = makeVideoSession()
        transport.underlyingIsMicrophoneEnabled = false
        let publish = Gate()
        transport.setMicrophoneEnabledClosure = { enabled in
            transport.underlyingIsMicrophoneEnabled = enabled // On while it is being published, as the keeper's.
            if enabled, transport.setMicrophoneEnabledCallsCount == 1 { await publish.wait() }
        }
        let start = Task { await session.start() }
        try await waitUntil { transport.setMicrophoneEnabledCallsCount == 1 }
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(await session.setCameraEnabled(false))
        publish.open()
        await start.value

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.last == false }
        #expect(!transport.isCameraEnabled)
        #expect(!transport.setCameraEnabledReceivedInvocations.contains(true))
        #expect(transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("An off counts when a hold and its resume have landed inside the start's publish of the microphone")
    func cameraOffAfterAResumeInsideTheStart() async throws {
        let (session, transport) = makeVideoSession()
        transport.underlyingIsMicrophoneEnabled = false
        let publish = Gate()
        transport.setMicrophoneEnabledClosure = { enabled in
            if enabled, transport.setMicrophoneEnabledCallsCount == 1 { await publish.wait() }
            transport.underlyingIsMicrophoneEnabled = enabled
        }
        let start = Task { await session.start() }
        try await waitUntil { transport.setMicrophoneEnabledCallsCount == 1 }

        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(await session.setCameraEnabled(false))
        publish.open()
        await start.value

        #expect(!transport.isCameraEnabled)
        #expect(!transport.setCameraEnabledReceivedInvocations.contains(true), "the resume left it to the start")
        await session.stop()
    }

    @Test("A hold while the call's camera is being started turns it off then, and the resume gives it back")
    func heldWhileTheCameraStarts() async throws {
        let (session, transport) = makeVideoSession()
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        let start = Task { await session.start() }
        try await waitUntil { transport.setCameraEnabledReceivedInvocations == [true] }

        session.setOnHold(true)
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.contains(false) || transport.announceHoldCallsCount == 1 }
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false], "before it has landed")
        gate.open()
        await start.value

        session.setOnHold(false)
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.last == true }
        await session.stop()
    }

    // MARK: Silent and dark from the moment a hold begins, whatever is before it

    @Test("Held while the person's own camera off is stalled: silent at once, and the resume doesn't turn on a camera they turned off")
    func heldBehindACameraOff() async throws {
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .seconds(60))
        await session.start()
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if !enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        let off = Task { await session.setCameraEnabled(false) }
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.last == false }

        session.setOnHold(true)
        try await waitUntil { !transport.isMicrophoneEnabled }
        #expect(transport.isCameraEnabled, "their off hasn't landed: the engine still says on")
        #expect(session.mediaOfTheResume?.microphone == true)
        #expect(session.mediaOfTheResume?.camera == false)
        #expect(transport.announceHoldCallsCount == 0, "the peers are told in the queue's order")

        gate.open()
        _ = await off.value
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(!transport.isCameraEnabled)
        #expect(transport.setCameraEnabledReceivedInvocations.count { $0 } == 1, "only the call's own start")
        #expect(transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("Held while a camera just turned on is slow to come: silent and dark at once, and it comes with the resume")
    func heldBehindACameraOn() async throws {
        let rtcSession = makeRTCSession()
        let (session, transport) = makeVideoSession(rtcSession: rtcSession, mediaPublishTimeout: .seconds(60))
        await session.start()
        #expect(await session.setCameraEnabled(false))
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        let on = Task { await session.setCameraEnabled(true) }
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.last == true }
        let stops = transport.stopCameraStartCallsCount

        session.setOnHold(true)
        #expect(transport.stopCameraStartCallsCount == stops + 1)
        try await waitUntil { !transport.isMicrophoneEnabled }
        #expect(session.mediaOfTheResume?.camera == true)

        // This engine lets it land all the same.
        gate.open()
        #expect(await on.value)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(!transport.isCameraEnabled && !transport.isMicrophoneEnabled)
        #expect(rtcSession.setMediaReceivedInvocations.last == .video, "a video call on hold is one still")

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(transport.isCameraEnabled && transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("Held while the camera comes back as the call is seen again: silent and dark at once, no word of audio only, and the resume gives it")
    func heldWhileTheCameraComesBackInSight() async throws {
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .seconds(60))
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            // An on that has to give way brings nothing.
            if enabled { return await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        let (calls, stops) = (transport.setCameraEnabledCallsCount, transport.stopCameraStartCallsCount)
        session.setCallSeen(true)
        try await waitUntil { transport.setCameraEnabledCallsCount == calls + 1 }

        session.setOnHold(true)
        #expect(transport.stopCameraStartCallsCount == stops + 1)
        try await waitUntil { !transport.isMicrophoneEnabled }
        #expect(session.mediaOfTheResume?.camera == true)
        gate.open()
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(delegate.downgrades == 0)

        transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(transport.isCameraEnabled && transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("Held and released again while the resume before it is at the microphone or at the camera: both are on in the end",
          arguments: [true, false])
    func heldAndReleasedDuringTheResume(atTheMicrophone: Bool) async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        let gate = Gate()
        // The one that is overtaken gives way.
        transport.setMicrophoneEnabledClosure = { enabled in
            if enabled, atTheMicrophone, transport.setMicrophoneEnabledReceivedInvocations.count(where: { $0 }) == 2 { return await gate.wait() }
            transport.underlyingIsMicrophoneEnabled = enabled
        }
        transport.setCameraEnabledClosure = { enabled in
            if enabled, !atTheMicrophone, transport.setCameraEnabledReceivedInvocations.count(where: { $0 }) == 2 { return await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        session.setOnHold(false)
        try await waitUntil {
            (atTheMicrophone ? transport.setMicrophoneEnabledReceivedInvocations : transport.setCameraEnabledReceivedInvocations).count { $0 } == 2
        }

        session.setOnHold(true)
        session.setOnHold(false)
        gate.open()
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false, true, false] }
        #expect(transport.isMicrophoneEnabled && transport.isCameraEnabled)
        await session.stop()
    }

    @Test("Held while the person's mute is on its way: the resume leaves them muted")
    func heldWhileAMuteIsOnItsWay() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        let gate = Gate()
        transport.setMicrophoneEnabledClosure = { enabled in
            if !enabled, transport.setMicrophoneEnabledCallsCount == 2 { await gate.wait() }
            transport.underlyingIsMicrophoneEnabled = enabled
        }
        let mute = Task { await session.setMicrophoneEnabled(false) }
        try await waitUntil { transport.setMicrophoneEnabledReceivedInvocations.last == false }

        session.setOnHold(true)
        #expect(session.mediaOfTheResume?.microphone != true)
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations.last == false }
        #expect(transport.setMicrophoneEnabledReceivedInvocations.count { $0 } == 1, "only the call's own start")
        gate.open()
        #expect(await mute.value)
        #expect(!transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("Held while the call's microphone is still being made, which the engine reads as off: it is muted all the same, and comes with the resume")
    func heldWhileTheMicrophoneIsMade() async throws {
        let (session, transport) = makeVideoSession()
        transport.underlyingIsMicrophoneEnabled = false
        let gate = Gate()
        transport.setMicrophoneEnabledClosure = { enabled in
            if enabled, transport.setMicrophoneEnabledCallsCount == 1 {
                await gate.wait()
                transport.underlyingIsMicrophoneEnabled = !transport.setMicrophoneEnabledReceivedInvocations.contains(false)
            } else {
                transport.underlyingIsMicrophoneEnabled = enabled
            }
        }
        let start = Task { await session.start() }
        try await waitUntil { transport.setMicrophoneEnabledCallsCount == 1 }

        session.setOnHold(true)
        try await waitUntil { transport.setMicrophoneEnabledReceivedInvocations == [true, false] }
        gate.open()
        await start.value
        #expect(!transport.isMicrophoneEnabled && !transport.isCameraEnabled)

        session.setOnHold(false)
        try await waitUntil { transport.isMicrophoneEnabled && transport.isCameraEnabled }
        await session.stop()
    }

    // MARK: A hold and a broken link

    /// What the person last asked for before the hold.
    enum LastAsk: CaseIterable {
        case cameraOn, cameraOff, muted

        var isHeard: Bool {
            self != .muted
        }

        var isSeen: Bool {
            self != .cameraOff
        }
    }

    enum RejoinStep {
        case connecting, microphone, camera
    }

    enum HoldAndBreak: CaseIterable {
        case reconnectThenHold, holdThenReconnect, holdThenHardDrop
    }

    private func ask(_ lastAsk: LastAsk, of session: NativeCallSession) async {
        if !lastAsk.isHeard { #expect(await session.setMicrophoneEnabled(false)) }
        if !lastAsk.isSeen { #expect(await session.setCameraEnabled(false)) }
    }

    /// As the real one: a camera that has to give way is dark at once, whatever its own change waits for.
    private func darkenAtOnce(_ transport: NativeCallTransportMock) {
        transport.stopCameraStartClosure = { transport.underlyingIsCameraEnabled = false }
    }

    private func ons(of transport: NativeCallTransportMock) -> [Int] {
        [transport.setMicrophoneEnabledReceivedInvocations.count { $0 },
         transport.setCameraEnabledReceivedInvocations.count { $0 },
         transport.restoreMicrophoneCallsCount]
    }

    @Test("Held at any step of a hard rejoin: nothing is live from there on, however late the step lands, and the resume gives what was asked for last",
          arguments: [(RejoinStep.connecting, LastAsk.cameraOn), (.connecting, .cameraOff), (.connecting, .muted),
                      (.microphone, .cameraOn), (.microphone, .cameraOff), (.microphone, .muted),
                      (.camera, .cameraOn), (.camera, .muted)])
    func heldAtAStepOfARejoin(step: RejoinStep, lastAsk: LastAsk) async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        await ask(lastAsk, of: session)
        let gate = Gate()
        var hasCameraLanded = false
        darkenAtOnce(transport)
        transport.connectUrlTokenClosure = { _, _ in if step == .connecting { await gate.wait() } }
        transport.restoreMicrophoneClosure = { if step == .microphone { await gate.wait() } }
        transport.setCameraEnabledClosure = { enabled in
            // This engine lets it land all the same.
            if enabled, step == .camera { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
            if enabled { hasCameraLanded = true }
        }
        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil {
            switch step {
            case .connecting: transport.connectUrlTokenCallsCount == 2
            case .microphone: transport.restoreMicrophoneCallsCount == 1
            case .camera: transport.setCameraEnabledReceivedInvocations.count { $0 } == 2
            }
        }

        session.setOnHold(true)
        #expect(!transport.isCameraEnabled, "dark in the same turn")
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(!transport.isMicrophoneEnabled && !transport.isCameraEnabled)
        let asked = ons(of: transport)

        gate.open()
        if step == .camera { try await waitUntil { hasCameraLanded && !transport.isCameraEnabled } }
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .onHold)
        #expect(!transport.isMicrophoneEnabled && !transport.isCameraEnabled)
        #expect(ons(of: transport) == asked, "the rejoin turns nothing on in a held call")
        #expect(session.mediaOfTheResume?.microphone == lastAsk.isHeard)
        #expect(session.mediaOfTheResume?.camera == lastAsk.isSeen)

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(session.state == .connected)
        #expect(transport.isMicrophoneEnabled == lastAsk.isHeard)
        #expect(transport.isCameraEnabled == lastAsk.isSeen)
        #expect(delegate.downgrades == 0)
        try await waitUntil { transport.restoreMicrophoneCallsCount > asked[2] } // A muted one lost with the old link is put back.
        await session.stop()
    }

    /// A call that is held while its link is down, or whose link breaks under the hold. Returns what brings the link back.
    private func holdAndBreak(_ order: HoldAndBreak,
                              _ session: NativeCallSession,
                              _ transport: NativeCallTransportMock,
                              _ events: PassthroughSubject<NativeCallTransportEvent, Never>) async throws -> () -> Void {
        let link = Gate()
        darkenAtOnce(transport)
        if order != .reconnectThenHold {
            session.setOnHold(true)
            try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        }
        if order == .holdThenHardDrop {
            transport.connectUrlTokenClosure = { _, _ in await link.wait() }
            events.send(.didDisconnect(error: "test: transport dropped"))
            try await waitUntil { transport.connectUrlTokenCallsCount == 2 }
            return { link.open() }
        }
        // A change reaches the tracks at once, and its word to the server waits for the link.
        transport.setMicrophoneEnabledClosure = { enabled in
            transport.underlyingIsMicrophoneEnabled = enabled
            await link.wait()
        }
        transport.setCameraEnabledClosure = { enabled in
            transport.underlyingIsCameraEnabled = enabled
            await link.wait()
        }
        transport.announceHoldClosure = { _ in await link.wait() }
        events.send(.isReconnecting)
        if order == .reconnectThenHold {
            #expect(session.state == .reconnecting)
            session.setOnHold(true)
            #expect(!transport.isCameraEnabled, "dark in the same turn")
            try await waitUntil { !transport.isMicrophoneEnabled }
        }
        return {
            link.open()
            events.send(.didReconnect)
        }
    }

    @Test("A held call whose link is down and comes back sends nothing meanwhile nor then, and the resume gives what was asked for last",
          arguments: HoldAndBreak.allCases, LastAsk.allCases)
    func heldAcrossABrokenLink(order: HoldAndBreak, lastAsk: LastAsk) async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        await session.start()
        await ask(lastAsk, of: session)
        let asked = ons(of: transport)
        let bringBack = try await holdAndBreak(order, session, transport, events)
        #expect(session.state == .onHold)
        #expect(!transport.isMicrophoneEnabled && !transport.isCameraEnabled)

        bringBack()
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .onHold)
        #expect(!transport.isMicrophoneEnabled && !transport.isCameraEnabled)
        #expect(ons(of: transport) == asked, "the link's return turns nothing on in a held call")

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(session.state == .connected)
        #expect(transport.isMicrophoneEnabled == lastAsk.isHeard)
        #expect(transport.isCameraEnabled == lastAsk.isSeen)
        await session.stop()
    }

    @Test("A held call resumed before its link is back has, once it is, what was asked for last",
          arguments: HoldAndBreak.allCases, LastAsk.allCases)
    func resumedBeforeTheLinkIsBack(order: HoldAndBreak, lastAsk: LastAsk) async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        await session.start()
        await ask(lastAsk, of: session)
        let bringBack = try await holdAndBreak(order, session, transport, events)

        session.setOnHold(false)
        #expect(session.state == .reconnecting)
        bringBack()
        try await waitUntil { session.state == .connected && transport.announceHoldReceivedInvocations == [true, false] }
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.isMicrophoneEnabled == lastAsk.isHeard)
        #expect(transport.isCameraEnabled == lastAsk.isSeen)
        await session.stop()
    }

    @Test("A hold's mute that lands long after the resume, with the link's return, doesn't silence the resumed call")
    func lateMuteOfAHold() async throws {
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .milliseconds(100))
        await session.start()
        let link = Gate()
        transport.setMicrophoneEnabledClosure = { enabled in
            transport.underlyingIsMicrophoneEnabled = enabled
            if !enabled { await link.wait() }
        }
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(transport.isMicrophoneEnabled)

        link.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.isMicrophoneEnabled)
        await session.stop()
    }

    // MARK: Two Spiral calls

    @Test("Two calls swapped and swapped back, also while the camera of one is slow to come: the held one sends nothing, and each has its own media again")
    func twoCallsSwapped() async throws {
        let (first, firstTransport) = makeVideoSession()
        let (second, secondTransport) = makeVideoSession()
        darkenAtOnce(firstTransport)
        darkenAtOnce(secondTransport)
        // The first is seen and muted, on the earpiece; the second is heard and has no camera, on the speaker.
        await first.start()
        #expect(await first.setMicrophoneEnabled(false))
        NativeCallAudio.setSpeakerEnabled(false)
        first.setOnHold(true)
        await second.start()
        #expect(await second.setCameraEnabled(false))
        NativeCallAudio.setSpeakerEnabled(true)
        try await waitUntil { firstTransport.announceHoldReceivedInvocations == [true] }
        #expect(!firstTransport.isMicrophoneEnabled && !firstTransport.isCameraEnabled)

        second.setOnHold(true)
        first.setOnHold(false)
        try await waitUntil { firstTransport.announceHoldReceivedInvocations == [true, false] && secondTransport.announceHoldReceivedInvocations == [true] }
        #expect(!firstTransport.isMicrophoneEnabled && firstTransport.isCameraEnabled)
        #expect(!secondTransport.isMicrophoneEnabled && !secondTransport.isCameraEnabled)
        #expect(!NativeCallAudio.isSpeakerEnabled)

        first.setOnHold(true)
        second.setOnHold(false)
        try await waitUntil { firstTransport.announceHoldReceivedInvocations.count == 3 && secondTransport.announceHoldReceivedInvocations == [true, false] }
        #expect(!firstTransport.isMicrophoneEnabled && !firstTransport.isCameraEnabled)
        #expect(secondTransport.isMicrophoneEnabled && !secondTransport.isCameraEnabled)
        #expect(NativeCallAudio.isSpeakerEnabled)

        // Back to the first, whose camera is slow, and to the second meanwhile: it doesn't wait for the first.
        let gate = Gate()
        firstTransport.setCameraEnabledClosure = { enabled in
            if enabled { await gate.wait() }
            firstTransport.underlyingIsCameraEnabled = enabled
        }
        let cameraOns = firstTransport.setCameraEnabledReceivedInvocations.count { $0 }
        second.setOnHold(true)
        first.setOnHold(false)
        try await waitUntil { firstTransport.setCameraEnabledReceivedInvocations.count { $0 } == cameraOns + 1 }
        first.setOnHold(true)
        second.setOnHold(false)
        try await waitUntil { secondTransport.announceHoldReceivedInvocations == [true, false, true, false] }
        #expect(secondTransport.isMicrophoneEnabled && !secondTransport.isCameraEnabled)
        gate.open()
        try await waitUntil { firstTransport.announceHoldReceivedInvocations == [true, false, true, true] }
        #expect(!firstTransport.isMicrophoneEnabled && !firstTransport.isCameraEnabled)
        #expect(NativeCallAudio.isSpeakerEnabled)

        // The second is hung up, and the first has what it had.
        await second.stop()
        first.setOnHold(false)
        try await waitUntil { firstTransport.announceHoldReceivedInvocations.last == false }
        #expect(!firstTransport.isMicrophoneEnabled && firstTransport.isCameraEnabled)
        #expect(!NativeCallAudio.isSpeakerEnabled)
        #expect(firstTransport.setMicrophoneEnabledReceivedInvocations.count { $0 } == 1, "only the call's own start")
        #expect(secondTransport.setCameraEnabledReceivedInvocations.count { $0 } == 1)
        await first.stop()
    }

    @Test("What the camera did while the call connected decides the video stage and the sound, however early its word came",
          arguments: [NativeCallMedia.audio, .video])
    func videoStateAfterAChangeWhileConnecting(_ media: NativeCallMedia) async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let transport = makeTransport()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        transport.setCameraEnabledClosure = { @MainActor enabled in
            transport.underlyingIsCameraEnabled = enabled
            events.send(.participantsUpdated)
        }
        let rtcSession = makeRTCSession()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: media, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        let delegate = DelegateSpy()
        session.delegate = delegate
        let start = Task { await session.start() }
        try await waitUntil { transport.connectUrlTokenCallsCount == 1 }

        // An audio call turned to video, a video call to audio.
        let isOn = media == .audio
        #expect(await session.setCameraEnabled(isOn))
        gate.open()
        await start.value

        #expect(delegate.activeVideo == [isOn])
        #expect(rtcSession.setMediaReceivedInvocations.last == (isOn ? .video : .audio))
        await session.stop()
    }

    @Test("A mute and an off that land in the turn before the start reaches the transport count")
    func changesRightBeforeTheHandOver() async throws {
        // The last thing the start looks at before it hands over is iOS's permission.
        let transport = makeTransport()
        transport.underlyingIsMicrophoneEnabled = false
        transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
        var changes: [Task<Bool, Never>] = []
        let calls = CallOrder()
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .video, scope: .group),
                                        transport: transport,
                                        microphoneAccess: .init(permission: { .notDetermined }, isAppActive: { true }, request: {
                                            calls.entries.append("asked")
                                            return true
                                        }),
                                        endToneDuration: .zero)
        let start = Task { await session.start() }
        try await waitUntil { calls.entries == ["asked"] }
        // Already past the question: these run between the start's next turns.
        changes.append(Task { await session.setMicrophoneEnabled(false) })
        changes.append(Task { await session.setCameraEnabled(false) })
        await start.value
        for change in changes {
            _ = await change.value
        }

        let isLiveBefore = transport.setMicrophoneEnabledReceivedInvocations == [true, false]
        #expect(transport.startMutedMicrophoneCallsCount == 1 || isLiveBefore, "the start's to carry out or the transport's, never lost")
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    @Test("Muted and unmuted before the call has a microphone: it starts as ever")
    func mutedAndUnmutedBeforeTheMicrophone() async throws {
        let transport = makeTransport()
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        microphoneAccess: .granted,
                                        endToneDuration: .zero)
        let start = Task { await session.start() }
        try await waitUntil { transport.connectUrlTokenCallsCount == 1 }

        #expect(await session.setMicrophoneEnabled(false))
        #expect(await session.setMicrophoneEnabled(true))
        gate.open()
        await start.value

        #expect(transport.startMutedMicrophoneCallsCount == 0)
        #expect(transport.setMicrophoneEnabledReceivedInvocations == [true])
        await session.stop()
    }

    @Test("What was on at a hard drop comes back with the rejoin, before the call reads connected")
    func rejoinPutsBackWhatWasOn() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        await session.start()
        let cameraSteps = transport.setCameraEnabledReceivedInvocations.count
        var stateAtTheMicrophone: NativeCallSessionState?
        transport.restoreMicrophoneClosure = { @MainActor in
            stateAtTheMicrophone = stateAtTheMicrophone ?? session.state
        }

        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.count > cameraSteps }

        #expect(stateAtTheMicrophone == .reconnecting)
        #expect(transport.setCameraEnabledReceivedInvocations.last == true)
        #expect(transport.isMicrophoneEnabled)
        await session.stop()
    }

    @Test("The first look over the rejoin's link finds everybody gone: the call ends, and nothing of this person goes out again")
    func rejoinWhoseFirstLookEndsTheCall() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let transport = makeTransport()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.connectUrlTokenClosure = { _, _ in }
        transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
        transport.setMicrophoneEnabledClosure = { enabled in transport.underlyingIsMicrophoneEnabled = enabled }
        transport.remoteParticipants = [.init(identity: "@bob:matrix.org:DEVICE", isSpeaking: false, isAudioEnabled: true)]
        let rtc = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = rtc.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .video, scope: .direct),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        #expect(transport.isCameraEnabled && transport.isMicrophoneEnabled)
        let ons = transport.setCameraEnabledReceivedInvocations.count { $0 }

        // Their membership has ended, and they are here as long as their microphone is on (Rust's `spiral_call_party`).
        rtc.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "DEVICE", identity: "@bob:matrix.org:DEVICE")]))
        try await waitUntil { session.agents.roster.speakers == ["@bob:matrix.org"] }
        rtc.send(.participantsChanged([]))
        try await waitUntil { session.agents.roster.speakers.isEmpty }
        #expect(session.state == .connected)

        // The new link comes up without them.
        transport.connectUrlTokenClosure = { _, _ in transport.remoteParticipants = [] }
        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { if case .ended = session.state { true } else { false } }

        #expect(session.state == .ended(reason: .remoteEnded))
        #expect(transport.connectUrlTokenCallsCount == 2)
        #expect(transport.restoreMicrophoneCallsCount == 0)
        #expect(transport.setCameraEnabledReceivedInvocations.count { $0 } == ons)
        #expect(!transport.isCameraEnabled && !transport.isMicrophoneEnabled)
    }

    @Test("Turned off while the rejoin connects: neither comes back")
    func turnedOffDuringARejoin() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        await session.start()
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.connectUrlTokenCallsCount == 2 }

        await session.setMicrophoneEnabled(false)
        await session.setCameraEnabled(false)
        gate.open()
        try await waitUntil { session.state == .connected }
        try await Task.sleep(for: .milliseconds(100))

        #expect(transport.setMicrophoneEnabledReceivedInvocations == [true, false])
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false])
        await session.stop()
    }

    @Test("A microphone muted during the rejoin's publish can't end the call, however that publish fails")
    func mutedDuringTheRejoinsPublish() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        await session.start()
        transport.restoreMicrophoneClosure = {
            transport.underlyingIsMicrophoneEnabled = false
            throw NativeCallTransportError.microphoneUnavailable("no first sound, twice")
        }

        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.restoreMicrophoneCallsCount == 2 }

        #expect(session.state == .connected, "it goes on, muted, and the restoring was tried once more")
        await session.stop()
    }

    @Test("Held during the rejoin: nothing goes out until the resume")
    func heldDuringARejoin() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        await session.start()
        let gate = Gate()
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.connectUrlTokenCallsCount == 2 }

        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.state == .onHold)
        #expect(transport.restoreMicrophoneCallsCount == 0)
        #expect(transport.setMicrophoneEnabledReceivedInvocations == [true, false])
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false])

        session.setOnHold(false)
        try await waitUntil { transport.isMicrophoneEnabled && transport.isCameraEnabled }
        await session.stop()
    }

    @Test("A rejoin after a hard drop puts a muted microphone back too")
    func mutedMicrophoneAfterARejoin() async throws {
        let (session, transport, events) = await makeMutedCall()

        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.restoreMicrophoneCallsCount == 1 }

        #expect(transport.connectUrlTokenCallsCount == 2)
        #expect(!transport.isMicrophoneEnabled)
        await session.stop()
    }
}

// MARK: - Whom the call is with (1.0.5, SDK spiral.14)

extension NativeCallSessionTests {
    private struct ConnectingAnswer {
        let session: NativeCallSession
        let transport: NativeCallTransportMock
        let rtc: PassthroughSubject<MatrixRTCSessionUpdate, Never>
        let start: Task<Void, Never>
    }

    /// An answered call still connecting: its caller's membership is there, and their media can't be seen yet.
    private func makeConnectingAnswer(until gate: Gate, microphoneAccess: NativeCallMicrophoneAccess = .granted) async throws -> ConnectingAnswer {
        let rtc = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = rtc.eraseToAnyPublisher()
        let transport = makeTransport()
        transport.underlyingLink = .connecting
        transport.underlyingIsMicrophoneEnabled = false
        transport.connectUrlTokenClosure = { _, _ in await gate.wait() }
        transport.setMicrophoneEnabledClosure = { enabled in transport.underlyingIsMicrophoneEnabled = enabled }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        microphoneAccess: microphoneAccess,
                                        peerWaitDuration: .seconds(60), // Not what ends it here.
                                        endToneDuration: .zero)
        let start = Task { await session.start() }
        try await waitUntil { transport.connectUrlTokenCallsCount == 1 }
        rtc.send(.participantsChanged([Self.bob]))
        return ConnectingAnswer(session: session, transport: transport, rtc: rtc, start: start)
    }

    /// The caller hung up while this phone was connecting. The first look over the link says so, and the call ends there:
    /// nothing of this person is ever published, and iOS doesn't ask them for the microphone.
    @Test
    func aCallerWhoHungUpWhileConnectingEndsTheCallBeforeTheMicrophone() async throws {
        let gate = Gate()
        var questions = 0
        let call = try await makeConnectingAnswer(until: gate, microphoneAccess: .init(permission: { .notDetermined }, isAppActive: { true }, request: {
            questions += 1
            return true
        }))
        let (session, transport) = (call.session, call.transport)

        call.rtc.send(.participantsChanged([]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .connecting, "a membership can go for a moment though its person is in the call")

        transport.underlyingLink = .up
        gate.open()
        await call.start.value
        #expect(session.state == .ended(reason: .remoteEnded))
        #expect(questions == 0)
        #expect(!transport.setMicrophoneEnabledReceivedInvocations.contains(true))
        #expect(transport.startMutedMicrophoneCallsCount == 0)
        #expect(transport.disconnectCallsCount == 1)
    }

    /// The caller hangs up between the start's last look and its microphone step, and the step runs before the task that ends the
    /// call has begun: what the look said counts already.
    @Test
    func aCallThatIsOverButNotYetEndingPublishesNoMicrophone() async throws {
        let gate = Gate()
        var hangUp: (() -> Void)?
        let call = try await makeConnectingAnswer(until: gate, microphoneAccess: .init(permission: {
            // Asked right before the step. The main actor is held until the step waits for it, so the step comes next and the
            // call's end after it.
            if let hangingUp = hangUp {
                hangUp = nil
                Task {
                    usleep(200_000)
                    hangingUp()
                }
            }
            return .authorized
        }, isAppActive: { true }, request: { true }))
        let (session, transport) = (call.session, call.transport)
        var stateAtHangUp: NativeCallSessionState?
        hangUp = {
            stateAtHangUp = session.state
            call.rtc.send(.participantsChanged([]))
        }

        transport.underlyingLink = .up
        gate.open()
        await call.start.value
        try await waitUntil { session.state == .ended(reason: .remoteEnded) }

        #expect(stateAtHangUp == .connecting, "the start was still under way")
        #expect(session.state == .ended(reason: .remoteEnded))
        #expect(!transport.setMicrophoneEnabledReceivedInvocations.contains(true))
        #expect(transport.startMutedMicrophoneCallsCount == 0)
    }

    /// The server took the caller's membership back and their phone published it again.
    @Test
    func aCallersMembershipThatBlinksWhileConnectingEndsNothing() async throws {
        let gate = Gate()
        let call = try await makeConnectingAnswer(until: gate)
        let (session, transport) = (call.session, call.transport)

        call.rtc.send(.participantsChanged([]))
        call.rtc.send(.participantsChanged([Self.bob]))
        transport.underlyingLink = .up
        gate.open()
        await call.start.value

        #expect(session.state == .connected)
        #expect(transport.setMicrophoneEnabledReceivedInvocations == [true])
        await session.stop()
    }

    /// The same to somebody muted in the middle of a call: the server took their membership back while their phone stalled, and their
    /// silent connection stands. They are waited for, until the time Rust names; hung up, their connection is gone too.
    @Test
    func aMutedPersonsMembershipThatBlinksInACallEndsNothing() async throws {
        let rtc = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = rtc.eraseToAnyPublisher()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        transport.remoteParticipants = [NativeCallTransportParticipant(identity: Self.bob.identity, isSpeaking: false, isAudioEnabled: false)]
        events.send(.participantsUpdated)
        rtc.send(.participantsChanged([Self.bob]))

        let before = SpiralCallClock.now
        rtc.send(.participantsChanged([]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .connected)
        #expect(!hasBegunEnding(transport))
        let nextLook = try #require(session.nextLook.time, "the call looks again when the wait is over")
        #expect((before + 8000...SpiralCallClock.now + 8000).contains(nextLook))

        rtc.send(.participantsChanged([Self.bob]))
        #expect(session.nextLook.time == nil)
        #expect(session.state == .connected)

        rtc.send(.participantsChanged([]))
        transport.remoteParticipants = []
        events.send(.participantsUpdated)
        try await waitUntil { session.state == .ended(reason: .remoteEnded) }
    }

    /// Whoever came and went, a call that nobody answered rings on: only its own time, a hang-up or a refusal ends it.
    @Test
    func aCallNobodyAnsweredRingsOnWhoeverCameAndWent() async throws {
        let rtc = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = rtc.eraseToAnyPublisher()
        let transport = makeTransport()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()

        rtc.send(.participantsChanged([Self.bob]))
        rtc.send(.participantsChanged([]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .ringing)
        #expect(!hasBegunEnding(transport))

        await session.remoteDeclined()
        #expect(session.state == .ended(reason: .declined))
    }

    /// The screen comes up as what it is, before any look; and whose the agent is follows the person's list once it is read.
    @Test
    func whomTheCallIsWithIsKnownFromTheStartAndFollowsTheList() {
        let role = "@agent-0f3c:matrix.org"
        func makeSession(_ agent: String, ownAgents: SpiralOwnAgents) -> NativeCallSession {
            NativeCallSession(rtcSession: makeRTCSession(),
                              isRoomEncrypted: false,
                              notifyRoom: true,
                              configuration: .init(media: .audio, scope: .assistant, chat: .init(joined: ["@alice:matrix.org", agent], hinted: [])),
                              ownAgents: ownAgents,
                              transport: makeTransport(),
                              endToneDuration: .zero)
        }
        #expect(makeSession("@assistant-alice:matrix.org", ownAgents: .notRead).party == .init(agents: ["@assistant-alice:matrix.org"], areOwn: true))
        #expect(makeSession(role, ownAgents: .kept(agents: [role])).party == .init(agents: [role], areOwn: true))

        let session = makeSession(role, ownAgents: .kept(agents: ["@assistant-alice:matrix.org"]))
        #expect(session.party == .init(agents: [role], areOwn: false), "made since the list was kept, perhaps")
        session.setOwnAgents(.read(agents: ["@assistant-alice:matrix.org", role]))
        #expect(session.party == .init(agents: [role], areOwn: true))
        session.setChat(.init(joined: ["@alice:matrix.org", role, "@assistant-zoe:matrix.org"], hinted: []))
        #expect(session.party == .init(agents: ["@assistant-zoe:matrix.org"], areOwn: false), "one's own is a helper there")
    }

    /// An agent made on another device since the last call: the kept list can't name it, it has answered, and the list read a
    /// moment later says that it is the person's own.
    @Test
    func aListReadAfterTheAnswerStillSaysWhoseTheAgentIs() async throws {
        let role = "@agent-0f3c:matrix.org"
        let rtc = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = rtc.eraseToAnyPublisher()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .assistant, chat: .init(joined: ["@alice:matrix.org", role], hinted: [])),
                                        ownAgents: .kept(agents: ["@assistant-alice:matrix.org"]),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        rtc.send(.participantsChanged([.init(userID: role, deviceID: "AGENT", identity: "\(role):AGENT")]))
        transport.remoteParticipants = [.init(identity: "\(role):AGENT", isSpeaking: false, isAudioEnabled: true, isAgent: true)]
        events.send(.participantsUpdated)
        try await waitUntil { session.state == .connected }
        #expect(session.state == .connected, "it answers all the same")
        #expect(session.party == .init(agents: [role], areOwn: false))

        session.setOwnAgents(.read(agents: ["@assistant-alice:matrix.org", role]))
        #expect(session.party == .init(agents: [role], areOwn: true))
        #expect(session.state == .connected)
        await session.stop()
    }
}

// MARK: - An assistant through a reconnect (1.0.5, SDK spiral.10)

extension NativeCallSessionTests {
    /// A lost link empties LiveKit's roster of an assistant that still records: it stays in the call while the link is
    /// down and 3 s after it is back, then goes with no event of its own.
    @Test
    func anAssistantStaysThroughAReconnectAndGoesThreeSecondsAfterItWithNoEvent() async throws {
        let clock = CallTestClock()
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.remoteParticipants = [.init(identity: assistantIdentity, isSpeaking: false, isAudioEnabled: true, isAgent: true)]
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero,
                                        clock: clock.callClock)
        await session.start()
        events.send(.participantsUpdated)
        let assistants = ["@assistant-alice:matrix.org"]
        try await waitUntil { session.agents.roster.agents == assistants }

        transport.underlyingLink = .reconnecting
        transport.remoteParticipants = []
        events.send(.isReconnecting)
        try await waitUntil { session.state == .reconnecting }
        #expect(session.agents.roster.agents == assistants)

        transport.underlyingLink = .up
        events.send(.didReconnect)
        try await waitUntil { session.state == .connected }
        #expect(session.agents.roster.agents == assistants)

        try await waitUntil { session.nextLook.time != nil }

        clock.advance(by: .milliseconds(2900))
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.agents.roster.agents == assistants)
        clock.advance(by: .milliseconds(200))
        try await waitUntil { session.agents.roster.agents.isEmpty }
        await session.stop()
    }

    /// The link is back before the peer is: with one's own assistant, and with a person the call knows by their media
    /// alone. Neither has left, so the call goes on; whoever is still missing 3 s later has, with no event to say so.
    @Test(arguments: [NativeCallScope.assistant, .direct])
    func aCallOutlivesTheLinksReturnAndEndsWhenThePeerStaysAway(_ scope: NativeCallScope) async throws {
        let clock = CallTestClock()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        let peer: NativeCallTransportParticipant = scope == .assistant
            ? .init(identity: assistantIdentity, isSpeaking: false, isAudioEnabled: true, isAgent: true)
            : .init(identity: "@bob:matrix.org:DEVICE", isSpeaking: false, isAudioEnabled: true)
        transport.remoteParticipants = [peer]
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: scope),
                                        transport: transport,
                                        peerWaitDuration: .seconds(60), // Not what ends it here.
                                        endToneDuration: .zero,
                                        clock: clock.callClock)
        await session.start()
        events.send(.participantsUpdated)

        func drop() async throws {
            transport.underlyingLink = .reconnecting
            transport.remoteParticipants = []
            events.send(.isReconnecting)
            try await waitUntil { session.state == .reconnecting }
            transport.underlyingLink = .up
            events.send(.didReconnect)
            events.send(.participantsUpdated)
            try await waitUntil { session.nextLook.time != nil }
        }

        try await drop()
        clock.advance(by: .milliseconds(2900))
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.state == .connected)
        #expect(!hasBegunEnding(transport), "the peer is on its way back")
        transport.remoteParticipants = [peer]
        events.send(.participantsUpdated)
        clock.advance(by: .milliseconds(3200))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!hasBegunEnding(transport), "the peer is back")

        try await drop()
        clock.advance(by: .milliseconds(2900))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!hasBegunEnding(transport), "not before the 3 s are over")
        clock.advance(by: .milliseconds(200))
        try await waitUntil { session.state == .ended(reason: .remoteEnded) }
    }

    /// The peer is the agent the call was started with. One's own, brought to a call with somebody else's, neither answers
    /// its ring nor keeps it up once that agent has gone.
    @Test
    func onesOwnAssistantIsNoPeerInACallWithSomebodyElsesAgent() async throws {
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.connectUrlTokenClosure = { _, _ in }
        let rtc = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = rtc.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .assistant,
                                                             chat: .init(joined: ["@alice:matrix.org", "@assistant-alice:matrix.org", "@assistant-zoe:matrix.org"], hinted: [])),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        assistantAnswers(rtc: rtc, transport: transport, events: events)
        try await waitUntil { session.agents.roster.agents == ["@assistant-alice:matrix.org"] }
        #expect(session.state == .ringing, "one's own isn't whom the call rings")

        let called = NativeCallTransportParticipant(identity: "@assistant-zoe:matrix.org:AGENT", isSpeaking: false, isAudioEnabled: true, isAgent: true)
        let own = try #require(transport.remoteParticipants.first)
        rtc.send(.participantsChanged([.init(userID: "@assistant-alice:matrix.org", deviceID: "AGENT", identity: assistantIdentity),
                                       .init(userID: "@assistant-zoe:matrix.org", deviceID: "AGENT", identity: called.identity)]))
        transport.remoteParticipants = [own, called]
        events.send(.participantsUpdated)
        try await waitUntil { session.state == .connected }

        rtc.send(.participantsChanged([.init(userID: "@assistant-alice:matrix.org", deviceID: "AGENT", identity: assistantIdentity)]))
        transport.remoteParticipants = [own]
        events.send(.participantsUpdated)
        try await waitUntil { session.state == .ended(reason: .remoteEnded) }
    }

    /// A hard drop: the new connection says «connecting», which reads as the reconnect it is. The person leaves meanwhile,
    /// their membership ended: the call ends at once, link or no link, and looks no more.
    @Test
    func aPersonLeavingWhileANewConnectionConnectsEndsTheCall() async throws {
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.remoteParticipants = [.init(identity: "@bob:matrix.org:DEVICE", isSpeaking: false, isAudioEnabled: true)]
        let rtc = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = rtc.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        rtc.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "DEVICE", identity: "@bob:matrix.org:DEVICE")]))
        try await waitUntil { session.agents.roster.speakers == ["@bob:matrix.org"] }

        transport.underlyingLink = .connecting
        transport.remoteParticipants = []
        events.send(.isReconnecting)
        try await waitUntil { session.state == .reconnecting }
        #expect(session.agents.roster.link == .reconnecting)
        #expect(!hasBegunEnding(transport))

        rtc.send(.participantsChanged([]))
        try await waitUntil { session.state == .ended(reason: .remoteEnded) }
        #expect(session.nextLook.time == nil)
    }

    /// A start that fails ends the call, and nothing looks at it later.
    @Test
    func aFailedStartEndsTheWaitingLook() async {
        let transport = makeTransport()
        let rtcSession = makeRTCSession()
        rtcSession.transportCredentialsReturnValue = .failure(.roomInvalid)
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        session.nextLook.set(SpiralCallClock.now + 60000) { }
        await session.start()
        guard case .ended(.failed) = session.state else {
            Issue.record("Expected a failed start, got \(session.state)")
            return
        }
        #expect(session.nextLook.time == nil)
    }

    /// The link drops while a write reads it: it reads up, the people are gone, and only the second read says why.
    @Test
    func aLinkThatDropsWhileThePeopleAreReadIsReadTwice() async {
        let transport = DroppingTransport()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.remoteTracks = []
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.underlyingCanCameraRunOutsideApp = false
        transport.underlyingIsCameraCapturing = true
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }
        transport.people = [.init(identity: assistantIdentity, isSpeaking: false, isAudioEnabled: true, isAgent: true)]
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        session.setListeningChoice(.language("uk"))
        #expect(session.agents.roster.agents == ["@assistant-alice:matrix.org"])

        transport.dropsOnTheNextRead = true
        session.setListeningChoice(.original)
        #expect(session.agents.roster.agents == ["@assistant-alice:matrix.org"])
        #expect(session.agents.roster.link == .reconnecting)
        await session.stop()
    }

    /// A look that waits goes with its call: nothing of it reaches the next one, which remembers nobody.
    @Test
    func aWaitingLookEndsWithItsCallAndTheNextStartsFresh() async throws {
        let clock = CallTestClock()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        transport.remoteParticipants = [.init(identity: assistantIdentity, isSpeaking: false, isAudioEnabled: true, isAgent: true)]
        func makeSession(_ transport: NativeCallTransportMock) -> NativeCallSession {
            NativeCallSession(rtcSession: makeRTCSession(),
                              isRoomEncrypted: false,
                              notifyRoom: false,
                              configuration: .init(media: .audio, scope: .group),
                              transport: transport,
                              endToneDuration: .zero,
                              clock: clock.callClock)
        }
        let first = makeSession(transport)
        await first.start()
        transport.underlyingLink = .reconnecting
        transport.remoteParticipants = []
        events.send(.isReconnecting)
        try await waitUntil { first.state == .reconnecting }
        transport.underlyingLink = .up
        events.send(.didReconnect)
        try await waitUntil { first.nextLook.time != nil }

        await first.stop()
        #expect(first.nextLook.time == nil)
        let kept = first.agents
        #expect(kept.roster.agents == ["@assistant-alice:matrix.org"])

        let second = makeSession(makeTransport())
        await second.start()
        #expect(second.agents.roster.agents.isEmpty)
        #expect(second.nextLook.time == nil)
        clock.advance(by: .milliseconds(3200))
        try await Task.sleep(for: .milliseconds(50))
        #expect(first.agents == kept, "the ended call doesn't look again")
        #expect(second.agents.roster.agents.isEmpty)
        await second.stop()
    }

    /// A held call plays nothing, and its resume subscribes to new track objects, whose gains are written again.
    @Test
    func aResumedCallsNewTracksGetTheirGains() async throws {
        let rtc = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = rtc.eraseToAnyPublisher()
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        let bob = "@bob:matrix.org:DEVICE"
        transport.remoteParticipants = [.init(identity: bob, isSpeaking: false, isAudioEnabled: true)]
        transport.remoteTracks = [.init(identity: bob, name: "microphone", isSubscribed: true, trackID: "TR_1")]
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        rtc.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "DEVICE", identity: bob)]))
        try await waitUntil { transport.setTrackGainsReceivedGains == ["TR_1": 1] }

        session.setOnHold(true)
        try await waitUntil { transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedReceivedArguments?.authorizedIdentities.isEmpty == true }
        transport.remoteTracks = []
        events.send(.participantsUpdated)

        session.setOnHold(false)
        transport.remoteTracks = [.init(identity: bob, name: "microphone", isSubscribed: true, trackID: "TR_2")]
        events.send(.participantsUpdated)
        try await waitUntil { transport.setTrackGainsReceivedGains == ["TR_2": 1] }
        try await waitUntil { transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedReceivedArguments?.authorizedIdentities == [bob] }
        await session.stop()
    }

    private final class DroppingTransport: NativeCallTransportMock, @unchecked Sendable {
        var people: [NativeCallTransportParticipant] = []
        var dropsOnTheNextRead = false

        override var remoteParticipants: [NativeCallTransportParticipant] {
            get {
                if dropsOnTheNextRead {
                    dropsOnTheNextRead = false
                    people = []
                    underlyingLink = .reconnecting
                }
                return people
            }
            set { people = newValue }
        }
    }
}

// MARK: - A room call that is only this device's own membership (review item 5)

extension NativeCallSessionTests {
    private static let ownLingeringMembership = MatrixRTCParticipant(userID: "@alice:matrix.org", deviceID: "DEVICE", identity: "@alice:matrix.org:DEVICE")

    /// The user hangs up and calls again before their leave has synced back:
    /// the room still shows a call, and its only membership is this device's
    /// own. That took the join path: no ring, and as a DM join the wait ended
    /// it after 10 s.
    @Test
    func aCallBackBeforeTheLeaveEchoesRingsTheRoom() async throws {
        let rtcSession = makeRTCSession()
        rtcSession.membershipsReturnValue = .success([Self.ownLingeringMembership])
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: makeTransport(),
                                        endToneDuration: .zero)

        await session.start()

        let join = try #require(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments)
        #expect(join.notification == .ring)
        #expect(session.state == .ringing)
        await session.stop()
    }

    /// ADR-0094 A.1, row 9: "my language" rides the join; a change once joined republishes the membership once, and
    /// the same language again sends nothing.
    @Test
    func myLanguageRidesTheJoinAndAChangeRepublishesItOnce() async throws {
        let rtcSession = makeRTCSession()
        rtcSession.updateLanguageReturnValue = .success(())
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: makeTransport(),
                                        endToneDuration: .zero)

        await session.setLanguage("uk")
        #expect(rtcSession.updateLanguageCallsCount == 0, "not joined yet: kept for the join")
        await session.start()
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.language == "uk")

        #expect(await session.setLanguage("pt-BR"))
        #expect(await session.setLanguage("pt-BR"))

        #expect(rtcSession.updateLanguageCallsCount == 1)
        #expect(rtcSession.updateLanguageReceivedLanguage == "pt-BR")
        await session.stop()
    }

    /// A.1: a language changed while the join is out isn't on the membership the join sent, so it is republished once
    /// the join lands — once.
    @Test
    func aLanguageChangedDuringTheJoinIsRepublishedAfterIt() async throws {
        let rtcSession = makeRTCSession()
        rtcSession.updateLanguageReturnValue = .success(())
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: makeTransport(),
                                        endToneDuration: .zero)
        await session.setLanguage("uk")
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            await session.setLanguage("pt-BR")
            return .success(())
        }

        await session.start()
        for _ in 0..<100 where rtcSession.updateLanguageCallsCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.language == "uk")
        #expect(rtcSession.updateLanguageReceivedInvocations == ["pt-BR"])
        await session.stop()
    }

    /// A.1: a republish that failed leaves the membership on the old language, so the same language asked for again
    /// is sent again rather than taken as done.
    @Test
    func aFailedRepublishIsSentAgainForTheSameLanguage() async {
        let rtcSession = makeRTCSession()
        rtcSession.updateLanguageReturnValue = .failure(.roomInvalid)
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: makeTransport(),
                                        languageRetryDelay: .seconds(60),
                                        endToneDuration: .zero)
        await session.setLanguage("uk")
        await session.start()

        #expect(await !session.setLanguage("pt-BR"))
        rtcSession.updateLanguageReturnValue = .success(())
        #expect(await session.setLanguage("pt-BR"))
        #expect(await session.setLanguage("pt-BR"))

        #expect(rtcSession.updateLanguageReceivedInvocations == ["pt-BR", "pt-BR"])
        await session.stop()
    }

    /// A.1: nobody has to ask again — a failed republish is retried on its own while in the call.
    @Test
    func aFailedRepublishIsRetriedOnItsOwn() async throws {
        let rtcSession = makeRTCSession()
        rtcSession.updateLanguageReturnValue = .failure(.roomInvalid)
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: makeTransport(),
                                        languageRetryDelay: .milliseconds(20),
                                        endToneDuration: .zero)
        await session.setLanguage("uk")
        await session.start()

        #expect(await !session.setLanguage("pt-BR"))
        rtcSession.updateLanguageReturnValue = .success(())
        for _ in 0..<200 where rtcSession.updateLanguageCallsCount < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(rtcSession.updateLanguageReceivedInvocations == ["pt-BR", "pt-BR"])
        await session.stop()
    }

    /// A.1: every participant's language is read from the memberships; one with none (or an empty one) is absent.
    @Test
    func theParticipantsLanguagesAreReadFromTheMemberships() async throws {
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: makeTransport(),
                                        endToneDuration: .zero)

        updates.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB", language: "zh-Hans"),
                                           .init(userID: "@carol:matrix.org", deviceID: "CAROL", identity: "@carol:matrix.org:CAROL")]))

        #expect(session.agents.roster.languages == ["@bob:matrix.org": "zh-Hans"])
    }

    /// A peer switching «Я говорю» mid-call changes only their membership's language: the people stay equal, and the
    /// screen hears the call's roster changed, or this phone kept the old language until someone spoke or muted.
    @Test
    func aLanguageOnlyMembershipChangeIsTold() async throws {
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: makeTransport(),
                                        endToneDuration: .zero)
        let delegate = DelegateSpy()
        session.delegate = delegate

        updates.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB", language: "uk")]))
        try await waitUntil { delegate.rosterChanges == 1 }
        let changes = delegate.agentsChanges

        updates.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB", language: "en")]))
        try await waitUntil { delegate.agentsChanges == changes + 1 }
        #expect(delegate.rosterChanges == 1)
        #expect(session.agents.roster.languages == ["@bob:matrix.org": "en"])

        updates.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB", language: "en")]))
        try await Task.sleep(for: .milliseconds(50))
        #expect(delegate.agentsChanges == changes + 1, "the same language says nothing")
    }

    /// AGENT-PLATFORM (1.0.5): only another person is somebody to join. One's own other device or one's assistant left in
    /// the call is not, so the call rings (operator 2026-12-22 «Подзвонити завжди»).
    @Test(arguments: [(MatrixRTCParticipant(userID: "@alice:matrix.org", deviceID: "PHONE", identity: "@alice:matrix.org:PHONE"), true),
                      (.init(userID: "@assistant-alice:matrix.org", deviceID: "AGENT", identity: "@assistant-alice:matrix.org:AGENT"), true),
                      (.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB"), false)])
    func onlyAnotherPersonInTheCallIsJoinedWithoutARing(member: MatrixRTCParticipant, rings: Bool) async throws {
        let rtcSession = makeRTCSession()
        rtcSession.membershipsReturnValue = .success([Self.ownLingeringMembership, member])
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: makeTransport(),
                                        endToneDuration: .zero)

        await session.start()

        let join = try #require(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments)
        #expect((join.notification != nil) == rings)
        await session.stop()
    }

    /// An answer never rings, whatever the room's state holds.
    @Test
    func anAnswerOnItsOwnMembershipStillDoesNotRing() async throws {
        let rtcSession = makeRTCSession()
        rtcSession.membershipsReturnValue = .success([Self.ownLingeringMembership])
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: makeTransport(),
                                        endToneDuration: .zero)

        await session.start()

        let join = try #require(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments)
        #expect(join.notification == nil)
        await session.stop()
    }
}

// MARK: - What the peer wait counts

extension NativeCallSessionTests {
    /// A caller already on the SFU with live media when ours comes up: the
    /// wait never runs.
    @Test
    func aCallerOnTheSFUAtStartNeverStartsTheWait() async throws {
        let transport = makeTransport()
        transport.remoteParticipants = [NativeCallTransportParticipant(identity: Self.bob.identity, isSpeaking: false, isAudioEnabled: true)]
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        peerWaitDuration: .milliseconds(50),
                                        endToneDuration: .zero)
        await session.start()
        try await Task.sleep(for: .milliseconds(350))

        #expect(!hasBegunEnding(transport))
        #expect(session.state == .connected)
        await session.stop()
    }

    /// Media alone, with no membership yet, is somebody: it stops a wait
    /// that is running.
    @Test
    func mediaWithoutAMembershipStopsTheWait() async throws {
        let transport = makeTransport()
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        transport.underlyingEvents = events.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        isAnswer: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        peerWaitDuration: .milliseconds(300),
                                        endToneDuration: .zero)
        await session.start()

        transport.remoteParticipants = [NativeCallTransportParticipant(identity: Self.bob.identity, isSpeaking: false, isAudioEnabled: true)]
        events.send(.participantsUpdated)
        try await Task.sleep(for: .milliseconds(450))

        #expect(!hasBegunEnding(transport))
        #expect(session.state == .connected)
        await session.stop()
    }
}

// MARK: - A joined group call waits for others (operator question 94)

extension NativeCallSessionTests {
    /// A group call this device joins rather than answers waits for others
    /// for good, as one it starts does.
    @Test
    func aJoinedGroupCallWithNobodyInItStays() async throws {
        let transport = makeTransport()
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        peerWaitDuration: .milliseconds(50),
                                        endToneDuration: .zero)
        await session.start()
        try await Task.sleep(for: .milliseconds(350))

        #expect(!hasBegunEnding(transport))
        #expect(session.state == .connected)
        await session.stop()
    }

    /// A DM joined, not answered, still ends when nobody is in it.
    @Test
    func aJoinedDMCallWithNobodyInItEnds() async throws {
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: makeTransport(),
                                        peerWaitDuration: .milliseconds(100),
                                        endToneDuration: .zero)
        await session.start()

        try await waitUntil { session.state == .ended(reason: .remoteEnded) }
    }
}

// MARK: - A join that finds its SFU room closed (bug B3)

extension NativeCallSessionTests {
    /// Staging, rc.15: the last participant left, lk-jwt handed the next
    /// caller a token for the existing room, LiveKit closed that room 170 ms
    /// later and refused the join with a 404. The call failed; a redial
    /// worked. Now the start fetches a fresh token and joins once more —
    /// without a second membership or a second ring.
    @Test
    func aClosedSFURoomIsJoinedOnceMoreWithAFreshToken() async throws {
        let rtcSession = makeRTCSession()
        let url = try #require(URL(string: "wss://rtc.example.org"))
        rtcSession.transportCredentialsClosure = { [rtcSession] in
            let token = rtcSession.transportCredentialsCallsCount == 1 ? "stale" : "fresh"
            return .success(.init(url: url, token: token, identity: "@alice:matrix.org:DEVICE"))
        }
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, token in
            if token == "stale" { throw NativeCallTransportError.roomNotFound("HTTP 404: requested room does not exist") }
        }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)

        await session.start()

        #expect(session.state == .connected)
        #expect(transport.connectUrlTokenReceivedInvocations.map(\.token) == ["stale", "fresh"])
        #expect(rtcSession.transportCredentialsCallsCount == 2)
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 1, "the membership is published once")
        #expect(rtcSession.rtcNotificationEventIDCallsCount == 1, "the room rings once")
        #expect(transport.setMicrophoneEnabledCallsCount == 1)
        await session.stop()
    }

    /// One retry, not a loop: a room that is still gone fails the call.
    @Test
    func aSecondClosedRoomFailsTheCall() async {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in throw NativeCallTransportError.roomNotFound("HTTP 404") }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)

        await session.start()

        #expect(session.state == .ended(reason: .failed(.couldNotConnect)))
        #expect(transport.connectUrlTokenCallsCount == 2)
        #expect(rtcSession.transportCredentialsCallsCount == 2)
        #expect(rtcSession.leaveCallsCount == 1)
    }

    /// An auth refusal (401/403 arrive as LiveKit `.validation`) or any other
    /// failure is not a closed room: no fresh token, no second connect.
    @Test(arguments: ["HTTP 401: invalid token", "HTTP 403: permission denied", "Network error"])
    func otherConnectFailuresAreNotRetried(_ detail: String) async {
        let rtcSession = makeRTCSession()
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in throw NativeCallTransportError.connectionFailed(detail) }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)

        await session.start()

        #expect(session.state == .ended(reason: .failed(.couldNotConnect)))
        #expect(transport.connectUrlTokenCallsCount == 1)
        #expect(rtcSession.transportCredentialsCallsCount == 1)
    }

    /// The user hangs up while the retry fetches its token: the retry stops
    /// there and never reaches the SFU.
    @Test
    func hangUpWhileTheRetryFetchesItsTokenStopsIt() async throws {
        let rtcSession = makeRTCSession()
        let credentials = try #require(rtcSession.transportCredentialsReturnValue)
        let gate = Gate()
        rtcSession.transportCredentialsClosure = { [rtcSession] in
            if rtcSession.transportCredentialsCallsCount > 1 { await gate.wait() }
            return credentials
        }
        let transport = makeTransport()
        transport.connectUrlTokenClosure = { _, _ in throw NativeCallTransportError.roomNotFound("HTTP 404") }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)

        let startTask = Task { await session.start() }
        try await waitUntil { rtcSession.transportCredentialsCallsCount == 2 }
        await session.stop()
        gate.open()
        await startTask.value

        #expect(session.state == .ended(reason: .userHungUp))
        #expect(transport.connectUrlTokenCallsCount == 1, "a hung-up call must not reach the SFU again")
    }

    /// The user hangs up while the retry's connect is in flight: the late
    /// connection is put back and no microphone is published.
    @Test
    func hangUpDuringTheRetryConnectDisconnectsIt() async throws {
        let transport = makeTransport()
        let gate = Gate()
        transport.connectUrlTokenClosure = { [transport] _, _ in
            if transport.connectUrlTokenCallsCount == 1 { throw NativeCallTransportError.roomNotFound("HTTP 404") }
            await gate.wait()
        }
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)

        let startTask = Task { await session.start() }
        try await waitUntil { transport.connectUrlTokenCallsCount == 2 }
        await session.stop()
        gate.open()
        await startTask.value

        #expect(session.state == .ended(reason: .userHungUp))
        #expect(transport.setMicrophoneEnabledCallsCount == 0)
        #expect(transport.disconnectCallsCount == 1, "the retry's late connection is its own to put back")
    }
}

/// Which LiveKit connect errors count as a closed room (bug B3). The SDK
/// maps the validate endpoint's 404 alone to `.serviceNotFound`.
struct LiveKitConnectFailureTests {
    @Test(arguments: [LiveKitErrorType.serviceNotFound, .roomDeleted])
    func aMissingRoomIsRetryable(_ type: LiveKitErrorType) {
        let failure = LiveKitCallTransport.connectFailure(for: LiveKitError(type, message: "HTTP 404: requested room does not exist"))
        guard case .roomNotFound = failure else {
            Issue.record("expected roomNotFound, got \(failure)")
            return
        }
    }

    @Test(arguments: [LiveKitErrorType.validation, .network, .timedOut, .unknown])
    func otherLiveKitFailuresAreNot(_ type: LiveKitErrorType) {
        let failure = LiveKitCallTransport.connectFailure(for: LiveKitError(type, message: "HTTP 401: invalid token"))
        guard case .connectionFailed = failure else {
            Issue.record("expected connectionFailed, got \(failure)")
            return
        }
    }

    @Test
    func aNonLiveKitErrorIsNot() {
        guard case .connectionFailed = LiveKitCallTransport.connectFailure(for: URLError(.notConnectedToInternet)) else {
            Issue.record("expected connectionFailed")
            return
        }
    }
}

/// The turns the looks at the camera wait: none, so they come in the order they were asked for, but for the one held back.
/// A look asks for two, its dark's and then the queued step's, and a loaded Mac ends them in any order.
@MainActor
private final class CameraTurns {
    private(set) var asked = 0
    private let heldBack: Int?
    private let gate = Gate()

    init(heldBack: Int? = nil) {
        self.heldBack = heldBack
    }

    func wait() async {
        asked += 1
        if asked == heldBack { await gate.wait() }
    }

    func letGo() {
        gate.open()
    }
}

/// A manually-opened suspension point for scripting "the call ended while
/// this step was in flight".
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if isOpen {
                    continuation.resume()
                } else {
                    continuations.append(continuation)
                }
            }
        }
    }

    func open() {
        lock.withLock {
            isOpen = true
            continuations.forEach { $0.resume() }
            continuations.removeAll()
        }
    }
}

@MainActor
private final class DelegateSpy: NativeCallSessionDelegate {
    private(set) var states: [NativeCallSessionState] = []
    private(set) var rosterChanges = 0
    private(set) var agentsChanges = 0
    private(set) var downgrades = 0
    private(set) var activeVideo: [Bool] = []

    func nativeCallSessionDidDowngradeToAudio(_ session: NativeCallSession) {
        downgrades += 1
    }

    func nativeCallSession(_ session: NativeCallSession, didChangeState state: NativeCallSessionState) {
        states.append(state)
    }

    func nativeCallSession(_ session: NativeCallSession, didChangeParticipants participants: [NativeCallParticipant]) {
        rosterChanges += 1
    }

    func nativeCallSession(_ session: NativeCallSession, didChangeAgents agents: NativeCallAgents) {
        agentsChanges += 1
    }

    func nativeCallSession(_ session: NativeCallSession, didSendRingNotification eventID: String) { }
    func nativeCallSession(_ session: NativeCallSession, didChangeListening listening: SpiralCallListening) { }
    func nativeCallSession(_ session: NativeCallSession, didChangeVideoTiles tiles: [NativeCallVideoTile]) { }
    func nativeCallSessionDidChangeAgentState(_ session: NativeCallSession) { }
    func nativeCallSession(_ session: NativeCallSession, didChangeActiveVideo hasActiveVideo: Bool, isSpeakerEnabled: Bool) {
        activeVideo.append(hasActiveVideo)
    }

    func nativeCallSession(_ session: NativeCallSession, didChangeConnectionQuality quality: NativeCallConnectionQuality) { }
}

/// Hold semantics (audit A5-5 and its CallKit twin).
///
/// Both hold paths — the AVAudioSession interruption and CallKit's own
/// `setOnHold` — recognised only `.connected`, so a hold arriving while the
/// call was still joining or recovering was dropped on the floor. That is
/// the window where losing the audio route matters MOST: the join is about
/// to publish a microphone the session no longer owns, and the user ends up
/// with a call that reports itself connected and carries no audio, with no
/// held state to resume from.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct NativeCallSessionHoldTests {
    @Test
    func aCallCanBeHeldWhileItIsStillConnecting() {
        #expect(NativeCallSessionState.connecting.canBeHeld,
                "an interruption during the join is the case that matters most")
        #expect(NativeCallSessionState.connected.canBeHeld)
        #expect(NativeCallSessionState.reconnecting.canBeHeld,
                "the reconnect window is up to 30s; a hold inside it must land")
    }

    @Test
    func terminalAndAlreadyHeldStatesRefuseAHold() {
        // Holding something already over is meaningless...
        #expect(!NativeCallSessionState.ended(reason: .userHungUp).canBeHeld)
        #expect(!NativeCallSessionState.ended(reason: .failed(.disconnected)).canBeHeld)
        // ...an outgoing call still ringing is excluded on purpose: it can
        // become `.connected` by itself, and restoring a remembered
        // `.ringing` afterwards would undo a join that landed while held.
        #expect(!NativeCallSessionState.ringing.canBeHeld)
        // ...and holding twice would overwrite the state we exist to restore,
        // which is how a resumed call would silently become `.connected`
        // when it had been `.connecting`.
        #expect(!NativeCallSessionState.onHold.canBeHeld)
    }
}

/// The subscription quality ladder: which simulcast layer each on-screen
/// video count asks for. A pure function so the policy is pinned without a
/// LiveKit room.
struct NativeCallVideoQualityLadderTests {
    @Test
    func fewVideosTakeTheTopLayer() {
        // The regression this replaces: a 3-way call's half-screen tiles
        // (2 remote videos) dropped to 640×360 upscaled to fill.
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 0) == .high)
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 1) == .high)
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 2) == .high)
    }

    @Test
    func midGridsTakeMediumAndBigGridsTakeLow() {
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 3) == .medium)
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 4) == .medium)
        // Past four the tiles are small and the downlink otherwise grows
        // linearly with the roster.
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 5) == .low)
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 9) == .low)
    }

    /// A group's Focus (question 383): the staged person fills the screen, the filmstrip is thumbnails.
    @Test
    func aGroupsStageTakesTheTopLayerAndItsStripTheLowest() {
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 6, isStaged: true) == .high)
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 6, isStaged: false) == .low)
        #expect(LiveKitCallTransport.preferredVideoQuality(subscribedVideoCount: 2, isStaged: false) == .low)
    }
}

// MARK: - What the call's log carries (1.0.4 low defect #32, W8 § 18.6)

extension NativeCallSessionTests {
    /// A media key arrives for a participant: the log, at any level, may count keys and say their index, but never
    /// name whose key it is. A participant's identity is their MXID and device, and our own is ours.
    @Test
    func aMediaKeyIsLoggedWithoutWhoseItIs() async throws {
        let peerName = "carol-\(UUID().uuidString)"
        let ownName = "alice-\(UUID().uuidString)"
        let peer = "@\(peerName):matrix.org:CAROLDEVICE"
        let own = "@\(ownName):matrix.org:ALICEDEVICE"
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingOwnIdentity = own
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()
        let transport = makeTransport()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: true,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)

        let log = try await LogCapture.text(level: .trace) {
            updates.send(.encryptionKeyReceived(.init(participantIdentity: peer, index: 3, key: Data(repeating: 1, count: 32))))
            updates.send(.ownEncryptionKeyChanged(.init(participantIdentity: own, index: 1, key: Data(repeating: 2, count: 32))))
        }

        #expect(transport.setEncryptionKeyIndexIdentityCallsCount == 2, "both keys were applied")
        #expect(!log.contains(peerName), "a participant's MXID never reaches the log")
        #expect(!log.contains("CAROLDEVICE"), "nor their device")
        #expect(!log.contains(ownName), "nor ours")
        #expect(!log.contains("ALICEDEVICE"))
        withExtendedLifetime(session) { }
    }
}

// MARK: - Media that isn't encrypted (security pass 2, L3)

extension NativeCallSessionTests {
    /// The transport walks the live tracks with the session's check, so one published after the plan is refused as well.
    @Test
    func theTransportIsToldToRefuseAnUnencryptedTrack() async throws {
        let bob = Self.bob.identity
        let transport = makeTransport()
        transport.remoteParticipants = [.init(identity: bob, isSpeaking: false, isAudioEnabled: true)]
        let session = NativeCallSession(rtcSession: makeRTCSession(),
                                        isRoomEncrypted: true,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport,
                                        endToneDuration: .zero)
        await session.start()
        try await waitUntil { transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedReceivedArguments != nil }

        let isExcluded = try #require(transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedReceivedArguments?.isTrackExcluded)
        #expect(isExcluded(.init(identity: bob, name: "microphone", isSubscribed: false, trackID: "TR_clear", isEncrypted: false)))
        #expect(!isExcluded(.init(identity: bob, name: "microphone", isSubscribed: false, trackID: "TR_encrypted")))
        await session.stop()
    }
}

// MARK: - The camera follows whether the call can be seen (AGENT-PLATFORM (1.0.5))

extension NativeCallSessionTests {
    private func makeVideoSession(transport: NativeCallTransportMock? = nil,
                                  rtcSession: MatrixRTCSessionMock? = nil,
                                  events: PassthroughSubject<NativeCallTransportEvent, Never>? = nil,
                                  mediaPublishTimeout: Duration = .seconds(10),
                                  cameraTurns: CameraTurns? = nil,
                                  isAppActive: @escaping @MainActor () -> Bool = { true }) -> (NativeCallSession, NativeCallTransportMock) {
        let transport = transport ?? makeTransport()
        if let events { transport.underlyingEvents = events.eraseToAnyPublisher() }
        transport.connectUrlTokenClosure = { _, _ in }
        transport.setMicrophoneEnabledClosure = { enabled in transport.underlyingIsMicrophoneEnabled = enabled }
        transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
        let session = NativeCallSession(rtcSession: rtcSession ?? makeRTCSession(),
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .video, scope: .group),
                                        transport: transport,
                                        mediaPublishTimeout: mediaPublishTimeout,
                                        cameraCaptureCheckDelay: .milliseconds(30),
                                        cameraPauseRetryDelay: .milliseconds(50),
                                        cameraTurn: { if let cameraTurns { await cameraTurns.wait() } else { await Task.yield() } },
                                        endToneDuration: .zero,
                                        isAppActive: isAppActive)
        return (session, transport)
    }

    /// Minimised to the bar nothing shows the picture: the peer sees "camera off", never the inside of a pocket.
    /// Seen again, the camera comes back by itself (operator, 2026-12-17: «Вмикається сама»).
    @Test
    func theCameraPausesWhileTheCallCantBeSeenAndComesBack() async throws {
        let rtcSession = makeRTCSession()
        let (session, transport) = makeVideoSession(rtcSession: rtcSession)
        await session.start()
        #expect(transport.isCameraEnabled)

        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }

        session.setCallSeen(true)
        try await waitUntil { transport.isCameraEnabled }
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, true])
        #expect(!rtcSession.setMediaReceivedInvocations.contains(.audio), "a paused camera is not an audio call")
        await session.stop()
    }

    /// A start that is slower than the session waits, and lands unless the camera was turned off meanwhile.
    private func slowCamera(_ transport: NativeCallTransportMock, until gate: Gate) {
        transport.setCameraEnabledClosure = { enabled in
            guard enabled else {
                transport.underlyingIsCameraEnabled = false
                return
            }
            let offs = transport.stopCameraStartCallsCount
            await gate.wait()
            guard offs == transport.stopCameraStartCallsCount else { return }
            transport.underlyingIsCameraEnabled = true
        }
    }

    @Test("A video call that went on as audio stays one: a camera that starts too late doesn't come on by itself")
    func cameraTooLateAtTheStart() async throws {
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .milliseconds(300))
        let delegate = DelegateSpy()
        session.delegate = delegate
        let gate = Gate()
        slowCamera(transport, until: gate)

        await session.start()
        #expect(delegate.downgrades == 1)
        #expect(session.state == .connected)
        try await waitUntil { transport.setCameraEnabledReceivedInvocations == [true, false] }

        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.isCameraEnabled)

        #expect(await session.setCameraEnabled(true), "a tap starts it again")
        #expect(transport.isCameraEnabled)
        await session.stop()
    }

    @Test("A camera the person was told couldn't start doesn't come on later")
    func cameraTooLateForThePerson() async throws {
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .milliseconds(300))
        await session.start()
        await session.setCameraEnabled(false)
        let gate = Gate()
        slowCamera(transport, until: gate)

        #expect(await !session.setCameraEnabled(true))
        try await waitUntil { transport.setCameraEnabledReceivedInvocations == [true, false, true, false] }

        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    @Test("A camera too late for the rejoin stays off")
    func cameraTooLateForTheRejoin() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events, mediaPublishTimeout: .milliseconds(300))
        await session.start()
        let gate = Gate()
        slowCamera(transport, until: gate)

        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.setCameraEnabledReceivedInvocations == [true, true, false] }

        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .connected)
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    @Test("A camera too late for the call being seen again: the person is told, and it doesn't come on later")
    func cameraTooLateForAResume() async throws {
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .milliseconds(300))
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }
        let gate = Gate()
        slowCamera(transport, until: gate)

        session.setCallSeen(true)
        try await waitUntil { delegate.downgrades == 1 }
        try await waitUntil { transport.setCameraEnabledReceivedInvocations == [true, false, true, false] }

        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    @Test("Out of sight again before a late camera lands: dark at once, nothing is said, and it comes back when seen")
    func cameraTooLateAndOutOfSight() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events, mediaPublishTimeout: .milliseconds(300))
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }
        let gate = Gate()
        slowCamera(transport, until: gate)

        session.setCallSeen(true)
        try await waitUntil { transport.setCameraEnabledCallsCount == 3 }
        session.setCallSeen(false)
        try await Task.sleep(for: .milliseconds(500))
        #expect(transport.stopCameraStartCallsCount > 0)
        gate.open()
        events.send(.participantsUpdated)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.isCameraEnabled)
        #expect(delegate.downgrades == 0)

        session.setCallSeen(true)
        try await waitUntil { transport.isCameraEnabled }
        await session.stop()
    }

    @Test("The person's off reaches a camera that is still being started, ahead of the queue, as a hold and a pause do")
    func cameraOffDuringItsStart() async throws {
        let (session, transport) = makeVideoSession()
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        // The transport lets the on go when the camera's start is stopped.
        transport.stopCameraStartClosure = { gate.open() }
        let start = Task { await session.start() }
        try await waitUntil { transport.setCameraEnabledCallsCount == 1 }
        #expect(transport.stopCameraStartCallsCount == 0)

        let isOff = await session.setCameraEnabled(false)
        await start.value

        #expect(isOff)
        #expect(transport.stopCameraStartCallsCount == 1)
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    @Test("An off wins over a resume that is queued before it and hasn't started")
    func cameraOffBehindAQueuedResume() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }

        session.setCallSeen(true)
        await session.setCameraEnabled(false)

        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, false], "never on in between")
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    @Test("An off wins over the end of a hold that is queued before it")
    func cameraOffBehindAQueuedHoldsResume() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }

        session.setOnHold(false)
        await session.setCameraEnabled(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }

        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, false])
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    @Test("An off wins over an on that is queued before it")
    func cameraOffBehindAQueuedOn() async throws {
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .milliseconds(300))
        await session.start()
        await session.setCameraEnabled(false)
        // Something slow holds the queue.
        let gate = Gate()
        transport.announceHoldClosure = { _ in await gate.wait() }
        session.setOnHold(true)
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldCallsCount == 1 }

        let on = Task { await session.setCameraEnabled(true) }
        await Task.yield()
        let off = Task { await session.setCameraEnabled(false) }
        try await Task.sleep(for: .milliseconds(20))
        gate.open()
        _ = await on.value
        _ = await off.value

        #expect(transport.setCameraEnabledReceivedInvocations.count { $0 } == 1, "only the call's own start")
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    @Test("The person's off during a resume isn't a camera that failed: no word of audio only")
    func cameraOffDuringAResume() async throws {
        let (session, transport) = makeVideoSession()
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            // The start gives way, and nothing is published.
            if enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = false
        }
        transport.stopCameraStartClosure = { gate.open() }
        let calls = transport.setCameraEnabledCallsCount
        session.setCallSeen(true)
        try await waitUntil { transport.setCameraEnabledCallsCount == calls + 1 }

        await session.setCameraEnabled(false)

        #expect(delegate.downgrades == 0)
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    /// The pause is not the person's choice: a camera they turned off stays off when the call is seen again.
    @Test
    func aCameraThePersonTurnedOffStaysOff() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        await session.setCameraEnabled(false)

        session.setCallSeen(false)
        try await Task.sleep(for: .milliseconds(100))
        session.setCallSeen(true)
        try await Task.sleep(for: .milliseconds(100))

        #expect(transport.setCameraEnabledReceivedInvocations == [true, false], "only the person's own turn-off")
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    /// A hold under the pause takes the person's camera over and gives it back, still paused while the call can't
    /// be seen, and on when it is.
    @Test
    func aHoldUnderThePauseKeepsThePersonsCamera() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }

        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        #expect(!transport.isCameraEnabled, "back from the hold, the call still can't be seen")

        session.setCallSeen(true)
        try await waitUntil { transport.isCameraEnabled }
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, true])
        await session.stop()
    }

    /// Seen again while held (a parked call brought back before CallKit resumes it): the hold keeps the camera off,
    /// and its resume brings it back.
    @Test
    func seenAgainUnderAHoldLeavesTheCameraToTheResume() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }

        session.setCallSeen(true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.isCameraEnabled, "held: nothing publishes")

        session.setOnHold(false)
        try await waitUntil { transport.isCameraEnabled }
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, true])
        await session.stop()
    }

    /// Minimised before the call connected: the camera waits for the call to be seen, and the call says it is a
    /// video call all along — a paused camera is not an audio call (Android's review of the same feature).
    @Test
    func aCallMinimisedBeforeItConnectsStartsTheCameraWhenSeen() async throws {
        let rtcSession = makeRTCSession()
        let (session, transport) = makeVideoSession(rtcSession: rtcSession)
        session.setCallSeen(false)
        await session.start()
        #expect(session.state == .connected)
        #expect(transport.setCameraEnabledCallsCount == 0)
        #expect(rtcSession.setMediaReceivedInvocations == [.video], "the membership says video while the camera waits")

        session.setCallSeen(true)
        try await waitUntil { transport.isCameraEnabled }
        #expect(transport.setCameraEnabledReceivedInvocations == [true])
        #expect(!rtcSession.setMediaReceivedInvocations.contains(.audio))
        await session.stop()
    }

    /// The decision reads whether the call can be seen when its turn comes, not the order the screen and the window
    /// reported in: out of sight and straight back (the window opening as the full screen steps aside, a restore
    /// landing before the window's stop) pauses nothing.
    @Test
    func aQuickOutAndBackPausesNothing() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()

        session.setCallSeen(false)
        session.setCallSeen(true)
        try await Task.sleep(for: .milliseconds(100))

        #expect(transport.setCameraEnabledReceivedInvocations == [true])
        #expect(transport.isCameraEnabled)
        await session.stop()
    }

    /// A pause whose turn-off failed must not leave the camera sending from a call nobody sees: it tries again.
    @Test
    func aFailedPauseIsRetried() async throws {
        let (session, transport) = makeVideoSession()
        transport.setCameraEnabledClosure = { enabled in
            // The first turn-off (the start's turn-on is call 1) fails.
            if !enabled, transport.setCameraEnabledCallsCount == 2 {
                throw CancellationError()
            }
            transport.underlyingIsCameraEnabled = enabled
        }
        await session.start()

        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, false])
        await session.stop()
    }

    /// The retries stop once the call is seen again: the camera the person sees stays on.
    @Test
    func aPauseRetryStopsWhenTheCallIsSeenAgain() async throws {
        let (session, transport) = makeVideoSession()
        transport.setCameraEnabledClosure = { [weak session] enabled in
            guard enabled else {
                // Seen again before the next try, however slow the Mac.
                session?.setCallSeen(true)
                throw CancellationError()
            }
            transport.underlyingIsCameraEnabled = enabled
        }
        await session.start()

        session.setCallSeen(false)
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.count == 2 }
        try await Task.sleep(for: .milliseconds(200))

        #expect(transport.setCameraEnabledReceivedInvocations.filter { !$0 }.count == 1, "no retry once the call is seen")
        #expect(transport.isCameraEnabled)
        await session.stop()
    }

    /// Every try failed: the camera is tried again when anything changes (the transport recovering, an input
    /// write), not left sending for the rest of the call.
    @Test
    func anExhaustedPauseIsTriedAgainWhenTheStateChanges() async throws {
        let (session, transport) = makeVideoSession()
        transport.setCameraEnabledClosure = { enabled in
            // The start's turn-on is call 1; the pause's three tries (2…4) fail.
            if !enabled, transport.setCameraEnabledCallsCount <= 4 { throw CancellationError() }
            transport.underlyingIsCameraEnabled = enabled
        }
        await session.start()

        session.setCallSeen(false)
        try await waitUntil { transport.setCameraEnabledCallsCount == 4 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.isCameraEnabled, "the three tries failed")

        session.setListeningChoice(.language("uk"))
        try await waitUntil { !transport.isCameraEnabled }
        await session.stop()
    }

    /// A camera start that completes after the call was minimised is paused: the step runs on every change of
    /// the camera, not only on a change of visibility. And its off doesn't wait for the start to land, also when the queued
    /// step comes before the dark.
    @Test(arguments: [false, true])
    func aCameraStartCompletingWhileUnseenIsPaused(isStepFirst: Bool) async throws {
        let turns = CameraTurns(heldBack: isStepFirst ? 1 : nil)
        // The start isn't given up on, which would send an off of its own.
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .seconds(60), cameraTurns: turns)
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        let start = Task { await session.start() }
        try await waitUntil { transport.setCameraEnabledCallsCount == 1 }
        session.setCallSeen(false)
        try await waitUntil { turns.asked == 2 }
        turns.letGo()
        try await waitUntil { transport.setCameraEnabledReceivedInvocations == [true, false] }
        #expect(transport.stopCameraStartCallsCount == 1, "dark at once")
        // This engine lets it land all the same.
        gate.open()
        await start.value

        try await waitUntil { transport.setCameraEnabledReceivedInvocations.count >= 3 && !transport.isCameraEnabled }
        #expect(!transport.setCameraEnabledReceivedInvocations.dropFirst().contains(true))
        await session.stop()
    }

    /// A rejoin while nobody can see the call doesn't turn the camera on again: here the pause's turn-off failed,
    /// so the camera the rejoin reads was on.
    @Test
    func aRejoinWhileUnseenStaysPaused() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.setCameraEnabledClosure = { enabled in
            if !enabled, transport.setCameraEnabledCallsCount <= 4 { throw CancellationError() }
            transport.underlyingIsCameraEnabled = enabled
        }
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { transport.setCameraEnabledCallsCount == 4 }

        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.connectUrlTokenCallsCount == 2 }
        try await waitUntil { !transport.isCameraEnabled }
        try await Task.sleep(for: .milliseconds(100))

        #expect(!transport.setCameraEnabledReceivedInvocations.dropFirst().contains(true), "nothing turned the camera on")
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    /// A camera change that stalls in the engine must not hold a hold behind it: the phone call that holds this one
    /// would leave the microphone published.
    @Test
    func aStalledCameraChangeDoesntBlockAHold() async throws {
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .milliseconds(200))
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if !enabled, transport.setCameraEnabledCallsCount == 2 { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        await session.start()
        #expect(transport.isMicrophoneEnabled)

        let toggle = Task { await session.setCameraEnabled(false) }
        try await waitUntil { transport.setCameraEnabledCallsCount == 2 }
        session.setOnHold(true)

        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
        #expect(!transport.isMicrophoneEnabled, "the hold muted the microphone behind the stalled camera")
        gate.open()
        _ = await toggle.value
        await session.stop()
    }

    /// A resume that fails because the app went out of sight as the camera came back (iOS refuses the capture
    /// outside the app) keeps the pause: no audio, no alert, and the camera comes back when the person returns.
    @Test
    func aResumeThatFailsOutsideTheAppKeepsThePause() async throws {
        let rtcSession = makeRTCSession()
        let app = AppActivity()
        let (session, transport) = makeVideoSession(rtcSession: rtcSession) { app.isActive }
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }

        transport.setCameraEnabledClosure = { enabled in
            if enabled {
                app.isActive = false
                throw CancellationError()
            }
            transport.underlyingIsCameraEnabled = enabled
        }
        session.setCallSeen(true)
        try await waitUntil { transport.setCameraEnabledCallsCount == 3 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(delegate.downgrades == 0)
        #expect(!rtcSession.setMediaReceivedInvocations.contains(.audio))

        transport.setCameraEnabledClosure = { enabled in transport.underlyingIsCameraEnabled = enabled }
        app.isActive = true
        session.setCallSeen(true) // the app becomes active again
        try await waitUntil { transport.isCameraEnabled }
        await session.stop()
    }

    /// A camera that doesn't come back is said, as one that fails at the start is, and the call says audio.
    @Test
    func aFailedResumeDowngradesToAudio() async throws {
        let rtcSession = makeRTCSession()
        let (session, transport) = makeVideoSession(rtcSession: rtcSession)
        let delegate = DelegateSpy()
        session.delegate = delegate
        await session.start()
        session.setCallSeen(false)
        try await waitUntil { !transport.isCameraEnabled }

        transport.setCameraEnabledClosure = { enabled in
            if enabled { throw CancellationError() }
            transport.underlyingIsCameraEnabled = enabled
        }
        session.setCallSeen(true)
        try await waitUntil { delegate.downgrades == 1 }
        try await waitUntil { rtcSession.setMediaReceivedInvocations.last == .audio }
        await session.stop()
    }
}

// MARK: - The camera keeps sending in the window outside the app (AGENT-PLATFORM (1.0.5))

extension NativeCallSessionTests {
    private static let inTheWindowOutside = NativeCallVisibility(isFullScreen: false, isWindowShowing: true, isAppActive: false)
    private static let onTheFullScreen = NativeCallVisibility(isFullScreen: true, isWindowShowing: false)

    /// Home with the window up: the camera keeps sending, no pause and no resume (operator, 2026-12-17, «Так, у 1.0.5»).
    @Test
    func theCameraKeepsSendingInTheWindowOutsideTheApp() async throws {
        let (session, transport) = makeVideoSession()
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()

        session.setVisibility(Self.inTheWindowOutside)
        try await Task.sleep(for: .milliseconds(100))

        #expect(transport.setCameraEnabledReceivedInvocations == [true])
        #expect(transport.isCameraEnabled)
        await session.stop()
    }

    /// Where the camera can't run outside the app (no multitasking camera access), the window outside pauses it,
    /// as before.
    @Test
    func withoutCameraAccessOutsideTheWindowPauses() async throws {
        let (session, transport) = makeVideoSession()
        transport.underlyingCanCameraRunOutsideApp = false
        await session.start()

        session.setVisibility(Self.inTheWindowOutside)
        try await waitUntil { !transport.isCameraEnabled }

        session.setVisibility(Self.onTheFullScreen)
        try await waitUntil { transport.isCameraEnabled }
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, true])
        await session.stop()
    }

    /// A lock in the window interrupts the capture: the camera pauses (the peer sees it off, not a frozen frame). An
    /// unlock tries it once more; interrupted again, it pauses again; back in the app it comes back.
    @Test
    func anInterruptionOutsideTheAppPausesAndAnUnlockTriesAgain() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        session.setVisibility(Self.inTheWindowOutside)

        events.send(.cameraInterruptionChanged(isInterrupted: true))
        try await waitUntil { !transport.isCameraEnabled }

        session.deviceDidUnlock()
        try await waitUntil { transport.isCameraEnabled }
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, true])

        events.send(.cameraInterruptionChanged(isInterrupted: true))
        try await waitUntil { !transport.isCameraEnabled }
        session.setVisibility(Self.onTheFullScreen)
        try await waitUntil { transport.isCameraEnabled }
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, true, false, true])
        await session.stop()
    }

    /// An interruption that lands just before the app says it left (iOS refusing the capture on the way out) still
    /// counts: the window pauses rather than leave the peer a frozen frame. The app's return clears it, so the next
    /// trip home keeps the camera sending.
    @Test
    func anInterruptionBeforeLeavingCountsUntilTheAppComesBack() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()

        events.send(.cameraInterruptionChanged(isInterrupted: true))
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.setCameraEnabledReceivedInvocations == [true], "inside the app the full screen decides")
        session.setVisibility(Self.inTheWindowOutside)
        try await waitUntil { !transport.isCameraEnabled }

        session.setVisibility(Self.onTheFullScreen)
        try await waitUntil { transport.isCameraEnabled }
        session.setVisibility(Self.inTheWindowOutside)
        try await Task.sleep(for: .milliseconds(100))

        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, true])
        #expect(transport.isCameraEnabled)
        await session.stop()
    }

    /// An interruption that ends before the pause lands (the capture runs again) pauses nothing.
    @Test
    func anInterruptionThatEndsAtOnceKeepsTheCameraSending() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        session.setVisibility(Self.inTheWindowOutside)

        events.send(.cameraInterruptionChanged(isInterrupted: true))
        events.send(.cameraInterruptionChanged(isInterrupted: false))
        try await Task.sleep(for: .milliseconds(100))

        #expect(transport.setCameraEnabledReceivedInvocations == [true])
        await session.stop()
    }

    /// Our own pause stops the interrupted capture, which may say it ended: that brings nothing back, so a locked phone
    /// doesn't flip the camera on and off.
    @Test
    func anEndAfterThePauseBringsNothingBack() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        session.setVisibility(Self.inTheWindowOutside)
        events.send(.cameraInterruptionChanged(isInterrupted: true))
        try await waitUntil { !transport.isCameraEnabled }

        events.send(.cameraInterruptionChanged(isInterrupted: false))
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false])
        await session.stop()
    }

    /// A phone locked without a passcode says nothing of its lock: the interruption is all there is. The camera isn't tried
    /// again outside the app, whatever happens to the window there, or each try would send a moment of a pocket. The app back in
    /// front brings it back.
    @Test
    func aLockNobodyToldOfLeavesTheCameraDarkUntilTheAppIsBack() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        session.setVisibility(Self.inTheWindowOutside)
        events.send(.cameraInterruptionChanged(isInterrupted: true))
        try await waitUntil { !transport.isCameraEnabled }

        try await Task.sleep(for: .milliseconds(300))
        session.setVisibility(NativeCallVisibility(isFullScreen: false, isWindowShowing: false, isAppActive: false))
        session.setVisibility(Self.inTheWindowOutside)
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false], "not one try")

        session.setVisibility(NativeCallVisibility(isFullScreen: false, isWindowShowing: true))
        try await waitUntil { transport.isCameraEnabled }
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false, true])
        await session.stop()
    }

    /// Back in the app behind its PIN pad the full screen isn't seen, so the camera waits for the unlock.
    @Test
    func behindTheAppsLockTheCameraWaitsForTheUnlock() async throws {
        let (session, transport) = makeVideoSession()
        await session.start()
        session.setVisibility(NativeCallVisibility(isFullScreen: true, isWindowShowing: false, isAppActive: false))
        try await waitUntil { !transport.isCameraEnabled }

        session.setVisibility(NativeCallVisibility(isFullScreen: true, isWindowShowing: false, isBehindAppLock: true))
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false])

        session.setVisibility(NativeCallVisibility(isFullScreen: true, isWindowShowing: false))
        try await waitUntil { transport.isCameraEnabled }
        await session.stop()
    }

    /// A camera on outside the app that isn't capturing (iOS stopped it without saying so in time) is paused, not
    /// left as a frozen frame, and stays so until the app is back.
    @Test
    func aCameraThatIsntCapturingOutsideIsPaused() async throws {
        let transport = CaptureTransport()
        let (session, _) = makeVideoSession(transport: makeTransport(transport))
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        transport.underlyingIsCameraCapturing = false

        session.setVisibility(Self.inTheWindowOutside)
        // The camera reads on until its off has landed, which is after the off was asked for.
        try await waitUntil { transport.setCameraEnabledReceivedInvocations == [true, false] && !transport.isCameraEnabled }
        #expect(transport.captureLooks == 1)

        transport.underlyingIsCameraCapturing = true
        try await Task.sleep(for: .milliseconds(200))
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false])
        session.setVisibility(NativeCallVisibility(isFullScreen: false, isWindowShowing: true))
        try await waitUntil { transport.isCameraEnabled }
        await session.stop()
    }

    /// Counts the looks at whether the camera is capturing.
    private final class CaptureTransport: NativeCallTransportMock, @unchecked Sendable {
        private(set) var captureLooks = 0

        override var isCameraCapturing: Bool {
            get {
                captureLooks += 1
                return underlyingIsCameraCapturing
            }
            set { underlyingIsCameraCapturing = newValue }
        }
    }

    /// A lock pauses the camera even while AVKit still counts its window as showing, and the unlock brings it
    /// back.
    @Test
    func aLockPausesTheWindowsCameraUntilTheUnlock() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        session.setVisibility(Self.inTheWindowOutside)

        session.deviceWillLock()
        try await waitUntil { !transport.isCameraEnabled }
        events.send(.cameraInterruptionChanged(isInterrupted: true))
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false])

        session.deviceDidUnlock()
        try await waitUntil { transport.isCameraEnabled }
        await session.stop()
    }

    /// The app coming back in front means the phone is unlocked, even if its unlock wasn't heard.
    @Test
    func theAppsReturnEndsALock() async throws {
        let (session, transport) = makeVideoSession()
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        session.setVisibility(Self.inTheWindowOutside)
        session.deviceWillLock()
        try await waitUntil { !transport.isCameraEnabled }

        session.setVisibility(Self.onTheFullScreen)
        try await waitUntil { transport.isCameraEnabled }
        await session.stop()
    }

    /// A rejoin in the window outside the app brings the camera back where it can run there.
    @Test
    func aRejoinInTheWindowOutsideRestoresTheCamera() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        session.setVisibility(Self.inTheWindowOutside)

        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.connectUrlTokenCallsCount == 2 }
        try await waitUntil { transport.setCameraEnabledReceivedInvocations == [true, true] }
        #expect(transport.isCameraEnabled)
        await session.stop()
    }

    /// A rejoin while an interruption holds the camera back in the window keeps it paused.
    @Test
    func aRejoinWhileInterruptedInTheWindowStaysPaused() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        session.setVisibility(Self.inTheWindowOutside)
        events.send(.cameraInterruptionChanged(isInterrupted: true))
        try await waitUntil { !transport.isCameraEnabled }

        events.send(.didDisconnect(error: "test: transport dropped"))
        try await waitUntil { transport.connectUrlTokenCallsCount == 2 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.setCameraEnabledReceivedInvocations == [true, false])
        await session.stop()
    }

    /// A hang-up while the camera is still being built turns it off before the Matrix leave, so the build doesn't
    /// publish from a call that is over.
    @Test
    func aHangUpDuringACameraStartTurnsItOffBeforeTheLeave() async throws {
        let rtcSession = makeRTCSession()
        let (session, transport) = makeVideoSession(rtcSession: rtcSession)
        let order = CallOrder()
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            order.entries.append("camera \(enabled)")
            if enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        rtcSession.leaveClosure = {
            order.entries.append("leave")
            return .success(())
        }
        let start = Task { await session.start() }
        try await waitUntil { order.entries == ["camera true"] }

        let stop = Task { await session.stop() }
        try await waitUntil { order.entries.contains("leave") }
        gate.open()
        await start.value
        await stop.value

        #expect(Array(order.entries.prefix(3)) == ["camera true", "camera false", "leave"])
    }

    /// An unlock with nothing interrupted changes nothing, and never turns on a camera the person turned off.
    @Test
    func anUnlockNeverTurnsOnThePersonsOwnOff() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        await session.setCameraEnabled(false)
        session.setVisibility(Self.inTheWindowOutside)

        session.deviceDidUnlock()
        events.send(.cameraInterruptionChanged(isInterrupted: true))
        try await Task.sleep(for: .milliseconds(100))
        session.deviceDidUnlock()
        try await Task.sleep(for: .milliseconds(100))

        #expect(transport.setCameraEnabledReceivedInvocations == [true, false])
        #expect(!transport.isCameraEnabled)
        await session.stop()
    }

    /// A hold wins over an unlock: nothing publishes while held.
    @Test
    func aHoldWinsOverAnUnlock() async throws {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let (session, transport) = makeVideoSession(events: events)
        transport.underlyingCanCameraRunOutsideApp = true
        await session.start()
        session.setVisibility(Self.inTheWindowOutside)
        events.send(.cameraInterruptionChanged(isInterrupted: true))
        try await waitUntil { !transport.isCameraEnabled }
        session.setOnHold(true)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true] }

        session.deviceDidUnlock()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.isCameraEnabled, "held: nothing publishes")

        session.setOnHold(false)
        try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
        try await waitUntil { transport.isCameraEnabled }
        await session.stop()
    }
}

// MARK: - Dark from the moment the call goes out of sight, whatever is under way (AGENT-PLATFORM (1.0.5))

/// The session over the real `NativeCallCameraStarter`, so what is read is what leaves the phone.
extension NativeCallSessionTests {
    /// What our camera is at as the call goes out of sight.
    enum CameraMoment: CaseIterable {
        /// The call's first camera is being made; or published.
        case making, starting
        /// It is on, and nothing is under way; or something slow is before the pause.
        case on, onBehindASlowStep
        /// The person has just turned one on; or the call was seen again: neither has landed.
        case turningOn, comingBack
        /// LiveKit is putting it back after a full reconnect.
        case reconnecting
        /// After a hard drop: the new connection is being made; or its camera.
        case rejoining, rejoiningCamera
    }

    /// What the person does then, before the call is seen again.
    enum OutOfSightAction: CaseIterable {
        case comesBack, comesBackBeforeItLands
        case turnsOff, turnsOffAndOn
        /// A hold on top, and its end before the call is seen or after.
        case holdEndsFirst, holdEndsAfterTheReturn
        case hangsUp
    }

    private final class CameraTransport: NativeCallTransportMock, @unchecked Sendable {
        var readsCamera: @MainActor @Sendable () -> Bool = { false }

        override var isCameraEnabled: Bool {
            get { MainActor.assumeIsolated { readsCamera() } }
            set { }
        }
    }

    private struct CallAtAMoment {
        let session: NativeCallSession
        let transport: CameraTransport
        let engine: FakeCameraEngine
        let delegate: DelegateSpy
        /// Lets the slow step land.
        let land: () async throws -> Void
    }

    private func call(at moment: CameraMoment) async throws -> CallAtAMoment {
        let events = PassthroughSubject<NativeCallTransportEvent, Never>()
        let transport = CameraTransport()
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        transport.readsCamera = { starter.isEnabled }
        let (session, _) = makeVideoSession(transport: makeTransport(transport), events: events, mediaPublishTimeout: .seconds(20))
        transport.setCameraEnabledClosure = { try await starter.setEnabled($0) }
        transport.stopCameraStartClosure = { starter.stopStart() }
        let delegate = DelegateSpy()
        session.delegate = delegate
        let gate = Gate()

        switch moment {
        case .making, .starting:
            if moment == .making { engine.makeGate = gate } else { engine.publishGate = gate }
            let start = Task { await session.start() }
            try await waitUntil { engine.steps.contains(moment == .making ? "make 1" : "publish 1") }
            return .init(session: session, transport: transport, engine: engine, delegate: delegate, land: {
                gate.open()
                await start.value
            })
        case .on:
            await session.start()
            return .init(session: session, transport: transport, engine: engine, delegate: delegate, land: { })
        case .onBehindASlowStep:
            await session.start()
            session.setOnHold(true)
            try await waitUntil { transport.announceHoldReceivedInvocations == [true] }
            transport.announceHoldClosure = { if !$0 { await gate.wait() } }
            session.setOnHold(false)
            try await waitUntil { transport.announceHoldReceivedInvocations == [true, false] }
            return .init(session: session, transport: transport, engine: engine, delegate: delegate, land: { gate.open() })
        case .turningOn:
            await session.setCameraEnabled(false)
            await session.start()
            engine.publishGate = gate
            let on = Task { await session.setCameraEnabled(true) }
            try await waitUntil { engine.steps.contains("publish 1") }
            return .init(session: session, transport: transport, engine: engine, delegate: delegate, land: {
                gate.open()
                let isOn = await on.value
                if session.state == .connected { #expect(isOn, "nobody is told that the camera failed") }
            })
        case .comingBack:
            session.setCallSeen(false)
            await session.start()
            engine.publishGate = gate
            session.setCallSeen(true)
            try await waitUntil { engine.steps.contains("publish 1") }
            return .init(session: session, transport: transport, engine: engine, delegate: delegate, land: { gate.open() })
        case .reconnecting:
            await session.start()
            engine.takeDown(1, for: starter)
            engine.beginReturn(1, for: starter)
            return .init(session: session, transport: transport, engine: engine, delegate: delegate, land: { engine.putBack(1, for: starter) })
        case .rejoining, .rejoiningCamera:
            await session.start()
            transport.connectUrlTokenClosure = { _, _ in
                starter.connectionWillStart()
                if moment == .rejoining { await gate.wait() }
                engine.isConnected = true
            }
            if moment == .rejoiningCamera { engine.publishGate = gate }
            engine.drop(1, for: starter)
            events.send(.didDisconnect(error: "test: transport dropped"))
            try await waitUntil { moment == .rejoining ? transport.connectUrlTokenCallsCount == 2 : engine.steps.contains("publish 2") }
            return .init(session: session, transport: transport, engine: engine, delegate: delegate, land: {
                gate.open()
                try await self.waitUntil { session.state != .reconnecting }
            })
        }
    }

    @Test("Out of sight at any moment of the camera, and whatever follows: no picture leaves the phone, and what comes back is what was wished",
          arguments: CameraMoment.allCases, OutOfSightAction.allCases)
    func outOfSight(at moment: CameraMoment, then action: OutOfSightAction) async throws {
        let call = try await call(at: moment)
        let (session, transport, engine) = (call.session, call.transport, call.engine)

        session.setCallSeen(false)
        try await waitUntil { !engine.isPictureOn }
        try await Task.sleep(for: .milliseconds(20)) // where there was no picture yet either

        switch action {
        case .comesBack:
            break
        case .comesBackBeforeItLands:
            session.setCallSeen(true)
        case .turnsOff, .turnsOffAndOn:
            let off = Task { await session.setCameraEnabled(false) }
            await Task.yield()
            let on = action == .turnsOffAndOn ? Task { await session.setCameraEnabled(true) } : nil
            try await Task.sleep(for: .milliseconds(20))
            #expect(!engine.isPictureOn)
            try await call.land()
            #expect(await off.value)
            if let on { #expect(await on.value) }
        case .holdEndsFirst, .holdEndsAfterTheReturn:
            session.setOnHold(true)
        case .hangsUp:
            await session.stop()
            #expect(!engine.isPictureOn && !engine.isSending)
            try await call.land()
            try await Task.sleep(for: .milliseconds(100))
            #expect(!engine.isPictureOn && !engine.isSending)
            return
        }
        if action != .comesBackBeforeItLands {
            try await Task.sleep(for: .milliseconds(20))
            #expect(!engine.isPictureOn && !engine.isSending)
        }
        if action != .turnsOff, action != .turnsOffAndOn { try await call.land() }
        if action != .comesBackBeforeItLands {
            try await Task.sleep(for: .milliseconds(50))
            #expect(!engine.isPictureOn && !engine.isSending, "nor when it lands")
        }

        if action == .holdEndsFirst {
            session.setOnHold(false)
            try await waitUntil { transport.announceHoldReceivedInvocations.last == false && session.mediaOfTheResume == nil }
            try await Task.sleep(for: .milliseconds(50))
            #expect(!engine.isPictureOn && !engine.isSending, "resumed, it still can't be seen")
        }
        session.setCallSeen(true)
        if action == .holdEndsAfterTheReturn {
            try await Task.sleep(for: .milliseconds(50))
            #expect(!engine.isPictureOn && !engine.isSending, "seen, it is still held")
            session.setOnHold(false)
        }

        if action == .turnsOff {
            try await Task.sleep(for: .milliseconds(100))
            #expect(!engine.isPictureOn && !engine.isSending)
        } else {
            try await waitUntil { engine.isPictureOn && engine.isSending && transport.isCameraEnabled }
            try await Task.sleep(for: .milliseconds(50))
            #expect(engine.isPictureOn && engine.isSending, "and it stays")
        }
        #expect(call.delegate.downgrades == 0)
        await session.stop()
    }

    @Test("Out of sight while the person's own camera off is stalled: dark at once, and it doesn't come back when seen")
    func outOfSightBehindACameraOff() async throws {
        let (session, transport) = makeVideoSession(mediaPublishTimeout: .seconds(60))
        await session.start()
        let gate = Gate()
        transport.setCameraEnabledClosure = { enabled in
            if !enabled { await gate.wait() }
            transport.underlyingIsCameraEnabled = enabled
        }
        let off = Task { await session.setCameraEnabled(false) }
        try await waitUntil { transport.setCameraEnabledReceivedInvocations.last == false }

        session.setCallSeen(false)
        try await Task.sleep(for: .milliseconds(50))
        gate.open()
        _ = await off.value
        session.setCallSeen(true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!transport.isCameraEnabled)
        #expect(transport.setCameraEnabledReceivedInvocations.count { $0 } == 1, "only the call's own start")
        await session.stop()
    }

    @Test("Straight back in sight while the camera is still going dark: the on comes after it, and the camera is on in the end")
    func backWhileTheCameraGoesDark() async throws {
        let call = try await call(at: .starting)
        let (session, transport, engine) = (call.session, call.transport, call.engine)
        let mute = Gate()
        engine.muteGate = mute
        session.setCallSeen(false)
        try await waitUntil { engine.steps.contains("mute track 1") }
        session.setCallSeen(true)
        try await Task.sleep(for: .milliseconds(50))
        mute.open()
        try await call.land()

        try await waitUntil { engine.isPictureOn && engine.isSending && transport.isCameraEnabled }
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.isPictureOn && engine.isSending)
        #expect(call.delegate.downgrades == 0)
        await session.stop()
    }

    @Test("The window while the first camera is on its way: where the camera can run there it goes on; where it can't, or once the window closes, it is dark at once",
          arguments: [(true, false), (true, true), (false, false)])
    func intoTheWindowWhileTheCameraStarts(canRunOutside: Bool, closes: Bool) async throws {
        let call = try await call(at: .starting)
        let (session, transport, engine) = (call.session, call.transport, call.engine)
        transport.underlyingCanCameraRunOutsideApp = canRunOutside
        session.setVisibility(Self.inTheWindowOutside)
        try await Task.sleep(for: .milliseconds(50))
        if canRunOutside { #expect(engine.isPictureOn && transport.stopCameraStartCallsCount == 0) }
        if closes { session.setVisibility(.init(isFullScreen: false, isWindowShowing: false, isAppActive: false)) }

        if !canRunOutside || closes { try await waitUntil { !engine.isPictureOn } }
        try await call.land()
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.isSending == (canRunOutside && !closes))

        session.setVisibility(Self.onTheFullScreen)
        try await waitUntil { engine.isPictureOn && engine.isSending }
        await session.stop()
    }

    @Test("A first camera that fails out of sight isn't a downgrade: it is tried again when the call is seen, and only then said",
          arguments: [true, false])
    func firstCameraFailingOutOfSight(failsAgain: Bool) async throws {
        let call = try await call(at: .starting)
        let (session, transport, engine) = (call.session, call.transport, call.engine)
        engine.publishError = CancellationError()
        session.setCallSeen(false)
        try await waitUntil { !engine.isPictureOn }
        try await call.land()
        #expect(call.delegate.downgrades == 0)

        if !failsAgain { engine.publishError = nil }
        session.setCallSeen(true)
        if failsAgain {
            try await waitUntil { call.delegate.downgrades == 1 }
            #expect(!engine.isPictureOn)
        } else {
            try await waitUntil { engine.isSending }
            #expect(call.delegate.downgrades == 0)
        }
        await session.stop()
    }
}

extension NativeCallSession {
    /// The tests' shorthand: seen on the full screen in front, or on the bar.
    func setCallSeen(_ isSeen: Bool) {
        setVisibility(NativeCallVisibility(isFullScreen: isSeen, isWindowShowing: false))
    }
}

@MainActor
private final class AppActivity {
    var isActive = true
}

@MainActor
private final class CallOrder {
    var entries: [String] = []
}

// MARK: - Our camera's capture starts (AGENT-PLATFORM (1.0.5), the camera outside the app)

/// The camera track is built by the app so multitasking camera access is set before its capture first runs
/// (`AVCaptureSession.isMultitaskingCameraAccessEnabled` must be set before the session starts running); a publication
/// that exists is muted and unmuted in place, as LiveKit's `setCamera` did.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NativeCallCameraStarterTests {
    @Test
    func aNewCameraIsAllowedOutsideTheAppBeforeItIsPublished() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()

        try await starter.setEnabled(true)

        #expect(engine.steps == ["make 1", "allow 1", "publish 1", "published 1"])
        #expect(engine.isPublished && !engine.isMuted)
    }

    /// Mute and unmute stay in place on the publication that exists: no renegotiation, the same capture session (and
    /// with it the flag).
    @Test
    func anExistingPublicationIsMutedAndUnmutedInPlace() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)

        try await starter.setEnabled(false)
        try await starter.setEnabled(true)

        #expect(engine.steps == ["make 1", "allow 1", "publish 1", "published 1", "mute", "unmute"])
    }

    /// Two enables at once (the start's and a resume) build one camera: the second waits for the first's publish and
    /// then finds the publication.
    @Test
    func anEnableBehindACreateWaitsForIt() async throws {
        let engine = FakeCameraEngine()
        let gate = Gate()
        engine.publishGate = gate
        let starter = engine.makeStarter()

        let first = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps.contains("publish 1") }
        let second = Task { try await starter.setEnabled(true) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.steps == ["make 1", "allow 1", "publish 1"], "the second waits")

        gate.open()
        try await first.value
        try await second.value
        #expect(engine.steps == ["make 1", "allow 1", "publish 1", "published 1", "unmute"])
    }

    /// The person turns the camera off while it is being built: it never publishes.
    @Test
    func anOffDuringACreateKeepsItUnpublished() async throws {
        let engine = FakeCameraEngine()
        let gate = Gate()
        engine.makeGate = gate
        let starter = engine.makeStarter()

        let on = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps == ["make 1"] }
        let off = Task { try await starter.setEnabled(false) }
        gate.open()
        try await on.value
        try await off.value

        #expect(engine.steps == ["make 1", "stop 1"])
        #expect(!engine.isPublished)
    }

    /// Off while the publish is on the wire: the picture goes off then, the off doesn't wait, and what lands is taken down.
    @Test
    func anOffDuringAPublishTakesItDown() async throws {
        let engine = FakeCameraEngine()
        let gate = Gate()
        engine.publishGate = gate
        let starter = engine.makeStarter()

        let on = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps.contains("publish 1") }
        try await starter.setEnabled(false)
        try await on.value
        #expect(engine.steps == ["make 1", "allow 1", "publish 1", "mute track 1", "stop 1"], "before the publish has landed")
        #expect(!starter.isEnabled)

        gate.open()
        try await waitUntil { engine.steps.last == "stop 1" && engine.steps.contains("unpublish 1") }
        #expect(engine.steps == ["make 1", "allow 1", "publish 1", "mute track 1", "stop 1", "published 1", "unpublish 1", "stop 1"])
        #expect(!engine.isPublished)
    }

    @Test("Off and on again during a publish: the same camera, on, and no second one")
    func offAndOnDuringAPublish() async throws {
        let engine = FakeCameraEngine()
        let gate = Gate()
        engine.publishGate = gate
        let starter = engine.makeStarter()

        let on = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps.contains("publish 1") }
        try await starter.setEnabled(false)
        try await on.value
        let again = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps.last == "unmute track 1" }
        gate.open()
        try await again.value

        #expect(starter.isEnabled)
        #expect(engine.mutedTracks.isEmpty)
        #expect(!engine.steps.contains("make 2"))
        #expect(!engine.steps.contains("unpublish 1"))
    }

    @Test("The call ending during a publish turns the picture off then")
    func teardownDuringAPublish() async throws {
        let engine = FakeCameraEngine()
        let gate = Gate()
        engine.publishGate = gate
        let starter = engine.makeStarter()

        let on = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps.contains("publish 1") }
        starter.tearDown()
        try await on.value
        try await waitUntil { engine.mutedTracks == [1] }
        #expect(!engine.isPublished)

        gate.open()
        try await waitUntil { engine.steps.contains("unpublish 1") }
    }

    /// The call ends while its camera is being built: nothing publishes from a call that is over.
    @Test
    func aTeardownDuringACreateKeepsItUnpublished() async throws {
        let engine = FakeCameraEngine()
        let gate = Gate()
        engine.makeGate = gate
        let starter = engine.makeStarter()

        let on = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps == ["make 1"] }
        starter.tearDown()
        gate.open()
        try await on.value

        #expect(engine.steps == ["make 1", "stop 1"])
    }

    /// A camera turned off and on again while the first build is still running: the last word wins, once.
    @Test
    func onOffOnBuildsOneCameraThatSends() async throws {
        let engine = FakeCameraEngine()
        let gate = Gate()
        engine.makeGate = gate
        let starter = engine.makeStarter()

        let first = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps == ["make 1"] }
        let off = Task { try await starter.setEnabled(false) }
        let again = Task { try await starter.setEnabled(true) }
        gate.open()
        try await first.value
        try await off.value
        try await again.value

        #expect(engine.steps == ["make 1", "stop 1", "make 2", "allow 2", "publish 2", "published 2"])
        #expect(engine.isPublished && !engine.isMuted)
    }

    /// A publish that fails gives its track back and says so: the session's "continuing with audio" reads it.
    @Test
    func aFailedPublishThrowsAndGivesTheTrackBack() async throws {
        let engine = FakeCameraEngine()
        engine.publishError = CancellationError()
        let starter = engine.makeStarter()

        await #expect(throws: CancellationError.self) { try await starter.setEnabled(true) }
        #expect(engine.steps == ["make 1", "allow 1", "publish 1", "unpublish 1", "stop 1"])
    }

    /// An unpublish that fails still stops the capture: no camera keeps running that nothing can reach.
    @Test
    func aFailedUnpublishStillStopsTheCapture() async throws {
        let engine = FakeCameraEngine()
        let gate = Gate()
        engine.publishGate = gate
        engine.unpublishError = CancellationError()
        let starter = engine.makeStarter()

        let on = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps.contains("publish 1") }
        try await starter.setEnabled(false)
        gate.open()
        try await on.value

        try await waitUntil { engine.steps.contains("unpublish 1") && engine.steps.last == "stop 1" }
        // The publication the failed unpublish left has its picture off already.
        #expect(engine.steps == ["make 1", "allow 1", "publish 1", "mute track 1", "stop 1", "published 1", "unpublish 1", "stop 1"])
        #expect(!starter.isEnabled)
    }

    /// A mute that throws doesn't hold the changes behind it.
    @Test
    func aFailedMuteDoesntBlockTheNextChange() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)

        engine.setPublishedError = CancellationError()
        await #expect(throws: CancellationError.self) { try await starter.setEnabled(false) }
        engine.setPublishedError = nil
        try await starter.setEnabled(true)

        #expect(engine.steps == ["make 1", "allow 1", "publish 1", "published 1", "mute", "unmute"])
    }

    // MARK: After a full reconnect LiveKit puts the camera back itself, past the starter's queue

    @Test("Off while LiveKit puts the camera back: the picture goes off at once and stays off when it is back")
    func offWhileReturning() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)
        engine.takeDown(1, for: starter)
        #expect(starter.isEnabled, "a hold or a pause in the gap must find a camera to turn off")

        try await starter.setEnabled(false)
        #expect(engine.mutedTracks == [1])
        #expect(engine.steps.suffix(2) == ["mute track 1", "stop 1"])
        #expect(!starter.isEnabled)

        engine.putBack(1, for: starter)
        #expect(!starter.isEnabled)
        // LiveKit may have started the capture after the off.
        try await waitUntil { engine.steps.suffix(2) == ["mute track 1", "stop 1"] && engine.steps.count == 8 }
        #expect(engine.steps.count { $0.hasPrefix("make") } == 1)
    }

    @Test("Off before the word of LiveKit's unpublish still turns the picture off")
    func offBeforeTheWordOfTheUnpublish() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)

        engine.isPublished = false
        try await starter.setEnabled(false)
        #expect(engine.mutedTracks.isEmpty)
        starter.wasUnpublished(1, isConnected: true)

        try await waitUntil { engine.mutedTracks == [1] }
        #expect(!starter.isEnabled)
    }

    @Test("Off and on again before LiveKit came to the camera: LiveKit leaves it out, and one new camera is built")
    func offAndOnBeforeLiveKitComesToIt() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter(returnTimeout: .milliseconds(100))
        try await starter.setEnabled(true)
        engine.takeDown(1, for: starter)

        try await starter.setEnabled(false)
        let on = Task { try await starter.setEnabled(true) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(!engine.steps.contains("make 2"), "not until it is sure that LiveKit left it out")
        try await on.value

        #expect(starter.isEnabled)
        #expect(engine.steps.last == "published 2")
        #expect(engine.mutedTracks == [1])
    }

    /// The off stops the track, so from then on it says nothing about LiveKit's publish of it.
    @Test("Off and on again during a slow publish of LiveKit's: the on turns that camera on, and it lands as the only one")
    func offAndOnDuringASlowReturn() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter(returnTimeout: .milliseconds(20))
        try await starter.setEnabled(true)
        engine.takeDown(1, for: starter)
        engine.beginReturn(1, for: starter)

        try await starter.setEnabled(false)
        #expect(!engine.isStarted(1))
        #expect(!starter.isEnabled)
        // Several looks at it go by.
        try await Task.sleep(for: .milliseconds(200))
        try await starter.setEnabled(true)
        #expect(starter.isEnabled)
        #expect(!engine.steps.contains("make 2"))

        engine.putBack(1, for: starter)
        #expect(starter.isEnabled)
        #expect(engine.mutedTracks.isEmpty)
        #expect(!engine.steps.contains("make 2"))
    }

    @Test("A stopped camera whose publish failed is let go once it can't land any more, and an on builds a new one")
    func offDuringAReturnThatFails() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter(returnTimeout: .milliseconds(20), publishLimit: .milliseconds(100))
        try await starter.setEnabled(true)
        engine.takeDown(1, for: starter)
        engine.beginReturn(1, for: starter)
        try await starter.setEnabled(false)

        try await waitUntil { engine.returnTimeouts == 1 }
        try await starter.setEnabled(true)
        #expect(engine.steps.last == "published 2")
    }

    @Test("LiveKit starting the capture of a camera that is off is stopped then, not when the publish lands")
    func captureStartedAfterAnOff() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)
        engine.takeDown(1, for: starter)
        try await starter.setEnabled(false)

        engine.beginReturn(1, for: starter)
        #expect(engine.isStarted(1))
        try await waitUntil { !engine.isStarted(1) }
        #expect(!engine.isPublished, "still on its way")
        #expect(engine.mutedTracks == [1])
    }

    @Test("An off isn't held up by an on that waits for LiveKit")
    func offBehindAWaitingOn() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)
        engine.takeDown(1, for: starter)
        try await starter.setEnabled(false)

        let on = Task { try await starter.setEnabled(true) }
        try await Task.sleep(for: .milliseconds(50))
        try await starter.setEnabled(false)
        try await on.value

        #expect(engine.mutedTracks == [1])
        #expect(!starter.isEnabled)
        #expect(!engine.steps.contains("make 2"))
    }

    @Test("A camera LiveKit never put back is published by the starter: the same one")
    func neverReturned() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter(returnTimeout: .milliseconds(30))
        try await starter.setEnabled(true)
        engine.takeDown(1, for: starter)

        try await waitUntil { engine.returnTimeouts == 1 }

        #expect(engine.steps == ["make 1", "allow 1", "publish 1", "published 1", "publish 1", "published 1"])
        #expect(starter.isEnabled)
    }

    @Test("One that can't be put back reads off, its picture off, and an on builds a new one")
    func neverReturnedAndRefused() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter(returnTimeout: .milliseconds(30))
        try await starter.setEnabled(true)
        engine.takeDown(1, for: starter)
        engine.publishError = CancellationError()

        try await waitUntil { engine.returnTimeouts == 1 }
        #expect(!starter.isEnabled)
        #expect(engine.mutedTracks == [1])
        #expect(engine.steps.last == "stop 1")

        engine.publishError = nil
        try await starter.setEnabled(true)
        #expect(engine.steps.last == "published 2")
    }

    @Test("A slow return stays LiveKit's however long it takes: no second camera, and an off reaches it")
    func lateReturn() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter(returnTimeout: .milliseconds(20))
        try await starter.setEnabled(true)
        engine.takeDown(1, for: starter)
        engine.beginReturn(1, for: starter)

        try await starter.setEnabled(true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(starter.isEnabled)
        #expect(!engine.steps.contains("make 2"))
        try await starter.setEnabled(false)
        #expect(engine.mutedTracks == [1])

        engine.putBack(1, for: starter)
        #expect(!starter.isEnabled)
        #expect(!engine.steps.contains("make 2"))
    }

    @Test("A camera a hard drop took down reads on until the rejoin builds it again; an on meanwhile is only remembered")
    func hardDrop() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)
        engine.isConnected = false
        engine.isPublished = false
        starter.wasUnpublished(1, isConnected: false)
        #expect(starter.isEnabled)

        try await starter.setEnabled(false)
        #expect(!starter.isEnabled)
        try await starter.setEnabled(true)
        #expect(starter.isEnabled)
        #expect(!engine.steps.contains("make 2"))

        starter.connectionWillStart()
        engine.isConnected = true
        try await starter.setEnabled(true)
        #expect(engine.steps.last == "published 2")
        #expect(starter.isEnabled)
    }

    @Test("A camera that was off at a hard drop, as a hold leaves it, reads off, and an on before the rejoin's connection is remembered for it")
    func hardDropWhileOff() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)
        starter.stopStart()
        try await starter.setEnabled(false)
        engine.isConnected = false
        engine.isPublished = false
        starter.wasUnpublished(1, isConnected: false)
        #expect(!starter.isEnabled)

        try await starter.setEnabled(true)
        #expect(starter.isEnabled, "the rejoin reads it")
        #expect(!engine.steps.contains("make 2"), "there is nothing to publish it to")

        starter.connectionWillStart()
        engine.isConnected = true
        try await starter.setEnabled(true)
        #expect(engine.steps.last == "published 2")
        #expect(starter.isEnabled)
    }

    @Test("A camera that doesn't come back with the rejoin reads off")
    func hardDropAndRefused() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)
        engine.isPublished = false
        starter.wasUnpublished(1, isConnected: false)
        engine.publishError = CancellationError()

        await #expect(throws: CancellationError.self) { try await starter.setEnabled(true) }
        #expect(!starter.isEnabled)
    }

    @Test("A camera that was off and one taken down by us aren't on their way back")
    func notReturning() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        engine.isPublished = false
        engine.mutedTracks = [7]
        starter.wasUnpublished(7, isConnected: true)
        #expect(!starter.isReturning)

        // Off during the publish: our own unpublish.
        let gate = Gate()
        engine.publishGate = gate
        let on = Task { try await starter.setEnabled(true) }
        try await waitUntil { engine.steps.contains("publish 1") }
        try await starter.setEnabled(false)
        gate.open()
        try await on.value
        try await waitUntil { engine.steps.contains("unpublish 1") }
        engine.mutedTracks = []
        starter.wasUnpublished(1, isConnected: true)
        engine.publishGate = nil
        try await starter.setEnabled(true)
        #expect(engine.steps.last == "published 2", "it didn't wait for the first one")
    }

    @Test("The person's off darkens a published camera at once, before the change itself has its turn")
    func offOfAPublishedCameraThatWaitsItsTurn() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)

        starter.stopStart()
        try await waitUntil { engine.mutedTracks == [1] && !engine.isStarted(1) }
        #expect(!starter.isEnabled)

        try await starter.setEnabled(false)
        try await starter.setEnabled(true)
        #expect(starter.isEnabled)
        #expect(!engine.steps.contains("make 2"))
    }

    @Test("A switch of the lens that ends after an off doesn't leave the camera running")
    func switchEndingAfterAnOff() async throws {
        let engine = FakeCameraEngine()
        let starter = engine.makeStarter()
        try await starter.setEnabled(true)
        await starter.captureWasRestarted(1)
        #expect(!engine.steps.contains("stop 1"), "on: it keeps running")

        try await starter.setEnabled(false)
        await starter.captureWasRestarted(1)
        #expect(engine.steps.last == "stop 1")
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<2000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("condition not reached within the wait budget")
    }
}

@MainActor
private final class FakeCameraEngine {
    private(set) var steps: [String] = []
    var isConnected = true
    var isPublished = false
    private(set) var isMuted = false
    var mutedTracks: Set<Int> = []
    private(set) var returnTimeouts = 0
    /// Tracks whose capture runs: a publish starts it, a mute and a stop end it, whoever asks.
    private var startedTracks: Set<Int> = []
    var makeGate: Gate?
    var publishGate: Gate?
    /// LiveKit's mute stops the capture first and says «muted» last.
    var muteGate: Gate?
    var publishError: Error?
    var unpublishError: Error?
    var setPublishedError: Error?
    private var made = 0

    /// LiveKit's two steps of a full reconnect, for a camera that is on.
    func takeDown(_ track: Int, for starter: NativeCallCameraStarter<Int>) {
        isPublished = false
        startedTracks.remove(track)
        starter.wasUnpublished(track, isConnected: true)
    }

    /// The connection is gone, and the camera with it.
    func drop(_ track: Int, for starter: NativeCallCameraStarter<Int>) {
        isConnected = false
        isPublished = false
        startedTracks.remove(track)
        starter.wasUnpublished(track, isConnected: false)
    }

    /// LiveKit's publish of it begins with its capture, muted or not.
    func beginReturn(_ track: Int, for starter: NativeCallCameraStarter<Int>) {
        startedTracks.insert(track)
        starter.captureDidStart { $0 == track }
    }

    func isStarted(_ track: Int) -> Bool {
        startedTracks.contains(track)
    }

    /// A camera's capture runs.
    var isPictureOn: Bool {
        !startedTracks.isEmpty
    }

    /// The peers have a picture.
    var isSending: Bool {
        isPublished && !isMuted
    }

    func putBack(_ track: Int, for starter: NativeCallCameraStarter<Int>) {
        isPublished = true
        isMuted = mutedTracks.contains(track)
        starter.wasPublished(track)
    }

    func makeStarter(returnTimeout: Duration = .seconds(30), publishLimit: Duration = .seconds(30)) -> NativeCallCameraStarter<Int> {
        NativeCallCameraStarter(engine: .init(isConnected: { [self] in isConnected },
                                              hasPublication: { [self] in isPublished },
                                              isPublicationOn: { [self] in isPublished && !isMuted },
                                              setPublished: { [self] enabled in
                                                  steps.append(enabled ? "unmute" : "mute")
                                                  if let setPublishedError { throw setPublishedError }
                                                  isMuted = !enabled
                                                  if enabled { mutedTracks = [] }
                                                  if made > 0 { startedTracks = enabled ? [made] : [] }
                                              },
                                              publishedTracks: { [self] in isPublished && made > 0 ? [made] : [] },
                                              makeTrack: { [self] in
                                                  made += 1
                                                  let track = made
                                                  steps.append("make \(track)")
                                                  await makeGate?.wait()
                                                  return track
                                              },
                                              allowCaptureOutsideApp: { [self] track in steps.append("allow \(track)") },
                                              publish: { [self] track in
                                                  steps.append("publish \(track)")
                                                  startedTracks.insert(track)
                                                  await publishGate?.wait()
                                                  if let publishError { throw publishError }
                                                  isPublished = true
                                                  isMuted = mutedTracks.contains(track)
                                                  steps.append("published \(track)")
                                              },
                                              unpublish: { [self] track in
                                                  steps.append("unpublish \(track)")
                                                  if let unpublishError { throw unpublishError }
                                                  isPublished = false
                                              },
                                              isMuted: { [self] in mutedTracks.contains($0) },
                                              mute: { [self] track in
                                                  steps.append("mute track \(track)")
                                                  startedTracks.remove(track)
                                                  await muteGate?.wait()
                                                  mutedTracks.insert(track)
                                                  if isPublished { isMuted = true }
                                              },
                                              unmute: { [self] track in
                                                  steps.append("unmute track \(track)")
                                                  mutedTracks.remove(track)
                                                  startedTracks.insert(track)
                                              },
                                              isBeingPublished: { [self] in startedTracks.contains($0) },
                                              stop: { [self] track in
                                                  steps.append("stop \(track)")
                                                  startedTracks.remove(track)
                                              }),
                                returnTimeout: returnTimeout,
                                publishLimit: publishLimit,
                                onReturnTimeout: { [self] in returnTimeouts += 1 })
    }
}
