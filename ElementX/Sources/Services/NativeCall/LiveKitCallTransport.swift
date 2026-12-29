//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import AVFoundation
import Combine
import Foundation
import LiveKit
import enum MatrixRustSDK.SpiralCallLink
import SwiftUI

// AGENT-PLATFORM (Brief 0063): the only file that touches LiveKit for calls.
// Owns the room, its tracks and the E2EE key provider, and projects them into
// the app-owned `NativeCallTransportProtocol` snapshot.

@MainActor
final class LiveKitCallTransport: NSObject, NativeCallTransportProtocol {
    private let room: Room
    /// Holds every key and the ring slot our senders encrypt with, and outlives a reconnect; nil in an unencrypted call.
    let keyProvider: BaseKeyProvider?
    /// Brief 0066 — how loud each remote audio track plays, the quiet original under a translation among them.
    private lazy var trackGains = NativeCallTrackGainController(media: LiveKitRemoteAudio(room: room))

    private let eventsSubject = PassthroughSubject<NativeCallTransportEvent, Never>()
    var events: AnyPublisher<NativeCallTransportEvent, Never> {
        eventsSubject.eraseToAnyPublisher()
    }

    /// Every delegate callback reaches `eventsSubject` through here, so the
    /// session reads them in the order LiveKit raised them.
    private nonisolated let delivery = MainActorSerialDelivery()

    private nonisolated func send(_ event: NativeCallTransportEvent) {
        send { _ in event }
    }

    /// For callbacks that can only name their event by reading the room,
    /// which is main actor state — the read stays on the delivery hop, where
    /// it always happened. Returning `nil` drops the callback.
    private nonisolated func send(_ resolveEvent: @escaping @MainActor @Sendable (LiveKitCallTransport) -> NativeCallTransportEvent?) {
        delivery.enqueue { [weak self] in
            guard let self, let event = resolveEvent(self) else { return }
            trackGains.mediaDidChange()
            eventsSubject.send(event)
        }
    }

    var localIdentity: String? {
        room.localParticipant.identity?.stringValue
    }

    var link: SpiralCallLink {
        switch room.connectionState {
        case .connected: .up
        case .reconnecting: .reconnecting
        // Torn down, or a new connection: Rust reads either as a reconnect once the call was up.
        case .connecting, .disconnecting, .disconnected: .connecting
        }
    }

    var isLocalSpeaking: Bool {
        room.localParticipant.isSpeaking
    }

    var localConnectionQuality: NativeCallConnectionQuality {
        Self.quality(room.localParticipant.connectionQuality)
    }

    private static func quality(_ quality: ConnectionQuality) -> NativeCallConnectionQuality {
        switch quality {
        case .excellent: .excellent
        case .good: .good
        case .poor: .poor
        case .lost: .lost
        case .unknown: .unknown
        }
    }

    var isMicrophoneEnabled: Bool {
        microphone.isEnabled
    }

    // AGENT-PLATFORM (1.0.5): a muted microphone comes back after a full reconnect.
    private lazy var microphone = makeMicrophoneKeeper()

    var isCameraEnabled: Bool {
        cameraStarter.isEnabled
    }

    /// The capturer behind our own camera publication, if it is running.
    private var cameraCapturer: CameraCapturer? {
        room.localParticipant.firstCameraPublication?.track
            .flatMap { ($0 as? LocalVideoTrack)?.capturer as? CameraCapturer }
    }

    // AGENT-PLATFORM (1.0.5): the camera keeps sending in the call's window outside the app.
    /// Every capture start of our camera: a new camera is built here so multitasking access is set before it runs.
    private lazy var cameraStarter = makeCameraStarter()
    private var cancellables = Set<AnyCancellable>()

    var canCameraRunOutsideApp: Bool {
        if let cameraCapturer {
            return cameraCapturer.isMultitaskingAccessEnabled
        }
        return Self.isMultitaskingCameraAccessSupported
    }

    var isCameraCapturing: Bool {
        // It is being started again, or waits for the connection: nothing to judge yet.
        if cameraStarter.isReturning { return true }
        guard let session = cameraCapturer?.captureSession else { return false }
        return session.isRunning && !session.isInterrupted
    }

    /// The capture session of the camera built last, from before it is published: an interruption that lands while
    /// the publish is on the wire is still ours (the session applies it once the camera is on).
    private weak var cameraCaptureSession: AVCaptureSession?

    /// The same for every capture session of this app: iOS 18 allows it to an app with the `voip` background mode.
    private static let isMultitaskingCameraAccessSupported = AVCaptureSession().isMultitaskingCameraAccessSupported

    var remoteParticipants: [NativeCallTransportParticipant] {
        room.remoteParticipants.values.compactMap { participant in
            guard let identity = participant.identity?.stringValue else { return nil }
            return NativeCallTransportParticipant(identity: identity,
                                                  isSpeaking: participant.isSpeaking,
                                                  isAudioEnabled: participant.isMicrophoneEnabled(),
                                                  isAgent: participant.kind == .agent,
                                                  isCameraEnabled: participant.isCameraEnabled(),
                                                  isOnHold: heldIdentities.contains(identity),
                                                  connectionQuality: Self.quality(participant.connectionQuality),
                                                  attributes: participant.attributes)
        }
    }

    // MARK: - Hold (Brief 0068 Slice 1)

    /// Peers that announced a hold and have not announced a resume.
    private var heldIdentities: Set<String> = []
    /// AGENT-PLATFORM (1.0.5): who is told whether a floating window's picture draws, by its view.
    private var pictureInPictureDrawing: [ObjectIdentifier: (Bool) -> Void] = [:]
    /// Our own announced state, re-sent to late joiners.
    private var isAnnouncedHeld = false
    nonisolated static let holdTopic = "spiral.hold"

    func announceHold(_ held: Bool) async {
        isAnnouncedHeld = held
        await sendHoldMessage(held)
    }

    private func sendHoldMessage(_ held: Bool) async {
        guard let data = try? JSONEncoder().encode(HoldMessage(held: held)) else { return }
        do {
            try await room.localParticipant.publish(data: data,
                                                    options: DataPublishOptions(topic: Self.holdTopic, reliable: true))
        } catch {
            // The muted microphone underneath still tells the peer something;
            // the label is the courtesy that did not land.
            MXLog.warning("Could not announce hold=\(held): \(error)")
        }
    }

    nonisolated struct HoldMessage: Codable {
        let held: Bool
    }

    /// 720p front camera. Deliberately NOT the SDK default in one respect:
    /// see `videoPublishOptions`.
    private static let cameraCaptureOptions = CameraCaptureOptions(position: .front,
                                                                   dimensions: .h720_169,
                                                                   fps: 30)

    /// Brief 0068 Slice 3: Low Power Mode asks for less of everything; the
    /// camera is the biggest single draw a call has. 540p/24 keeps a
    /// talking head legible at roughly half the encode cost. Read at each
    /// camera start — a call that began on battery saver and left it gets
    /// full quality the next time the camera comes on.
    private static var currentCameraCaptureOptions: CameraCaptureOptions {
        guard ProcessInfo.processInfo.isLowPowerModeEnabled else { return cameraCaptureOptions }
        return CameraCaptureOptions(position: .front, dimensions: .h540_169, fps: 24)
    }

    /// Simulcast is ON: the sender publishes layered encodings so a grid
    /// subscriber can take the medium layer instead of 7×720p downlink
    /// (`setSubscriptions` asks per publication). `adaptiveStream` stays OFF
    /// on the room — this client drives every subscription itself from the
    /// derived plan, because media may only play for an authorized identity.
    ///
    /// `degradationPreference` is chosen, not left to WebRTC's default: on a
    /// congested uplink a talking head should lose RESOLUTION and keep
    /// MOTION — a soft face that moves reads as a call, a sharp face at
    /// 7 fps reads as broken.
    ///
    /// H264 over the negotiated default (VP8) for the hardware encoder:
    /// VideoToolbox runs 720p30×3-layer simulcast at a fraction of the CPU
    /// of software VP8, which is thermal headroom — and thermal throttling
    /// is a quality degradation no bitrate knob can buy back. Safe with
    /// E2EE (the frame cryptor is codec-aware inside libwebrtc) and does
    /// not touch the voice agent, which subscribes to no video at all.
    private static let videoPublishOptions = VideoPublishOptions(simulcast: true,
                                                                 preferredCodec: .h264,
                                                                 degradationPreference: .maintainFramerate)

    init(encryptMedia: Bool) {
        if encryptMedia {
            // These values are the interoperability contract with Element Call
            // and the voice agent: HKDF over a per-participant ring of 256
            // keys, salted with LiveKit's default frame-encryption salt.
            let options = KeyProviderOptions(sharedKey: false,
                                             ratchetSalt: Data(defaultRatchetSalt.utf8),
                                             ratchetWindowSize: 10,
                                             failureTolerance: -1,
                                             keyRingSize: 256,
                                             keyDerivationAlgorithm: .hkdf)
            keyProvider = BaseKeyProvider(options: options)
        } else {
            keyProvider = nil
        }

        room = Room(roomOptions: Self.roomOptions(encryption: keyProvider.map { E2EEOptions(keyProvider: $0) }))

        super.init()

        room.add(delegate: self)
        observeCameraInterruptions()
    }

    /// What the room is made with; read by tests.
    static func roomOptions(encryption: E2EEOptions?) -> RoomOptions {
        // `dynacast` is ON while `adaptiveStream` stays OFF — they answer
        // different questions. Dynacast lets the SFU pause simulcast LAYERS
        // no subscriber currently wants, sparing the sender's uplink and
        // battery exactly on the networks the quality complaint came from;
        // it never adds a subscription, so the authorization gate (manual
        // subscriptions from the derived plan) is untouched.
        //
        // AGENT-PLATFORM (1.0.5): left on, LiveKit turns the camera off whenever the app goes to the background, the floating window up
        // or not. When it goes off there is the session's to say (`NativeCallVisibility`).
        //
        // Two peer connections, as before LiveKit 2.21.0 made one the default: `connectFailure` reads the v0 path's
        // answers, and nothing here has been tried on the other one.
        RoomOptions(defaultCameraCaptureOptions: cameraCaptureOptions,
                    defaultVideoPublishOptions: videoPublishOptions,
                    defaultAudioPublishOptions: AudioPublishOptions(name: "microphone"),
                    adaptiveStream: false,
                    dynacast: true,
                    suspendLocalVideoTracksInBackground: false,
                    e2eeOptions: encryption,
                    singlePeerConnection: false)
    }

    func connect(url: String, token: String) async throws {
        // A fresh connection knows nothing about who is held; the honest
        // fallback until a peer announces again is their muted glyph.
        heldIdentities.removeAll()
        microphone.connectionWillStart()
        cameraStarter.connectionWillStart()
        do {
            // Subscriptions are membership/key gated by the session; automatic
            // subscription would play media from unauthorized identities.
            try await room.connect(url: url,
                                   token: token,
                                   connectOptions: .init(autoSubscribe: false))
        } catch {
            throw Self.connectFailure(for: error)
        }
    }

    func disconnect() async {
        // A camera still being built for this connection must not publish into the next one.
        cameraStarter.tearDown()
        microphone.connectionEnded()
        await room.disconnect()
    }

    /// Which connect failures mean "the room is gone" (bug B3). After a
    /// failed signalling connect the SDK asks LiveKit's validate endpoint,
    /// and only its HTTP 404 becomes `.serviceNotFound`; 401/403 and other
    /// 4xx are `.validation`, 429/5xx `.network` (client-sdk-swift
    /// 2.21.0 `Support/Network/HTTP.swift:66-67`, rethrown by
    /// `Core/SignalClient.swift:266-267`). We connect on the v0 path
    /// (`singlePeerConnection` is off), so the v1 fallback in
    /// `Room+Engine.swift:296` never consumes it. `.roomDeleted` is the
    /// server's own leave reason (`Errors.swift:300`) for a room closing
    /// under a join.
    nonisolated static func connectFailure(for error: Error) -> NativeCallTransportError {
        let detail = String(describing: error)
        guard let liveKitError = error as? LiveKitError else { return .connectionFailed(detail) }
        switch liveKitError.type {
        case .serviceNotFound, .roomDeleted: return .roomNotFound(detail)
        default: return .connectionFailed(detail)
        }
    }

    func setMicrophone(enabled: Bool) async throws {
        do {
            try await microphone.setEnabled(enabled)
        } catch {
            throw NativeCallTransportError.microphoneUnavailable(String(describing: error))
        }
    }

    func startMutedMicrophone() async throws {
        do {
            try await microphone.startMuted()
        } catch {
            throw NativeCallTransportError.microphoneUnavailable(String(describing: error))
        }
    }

    func restoreMicrophone() async throws {
        do {
            try await microphone.restore()
        } catch {
            throw NativeCallTransportError.microphoneUnavailable(String(describing: error))
        }
    }

    /// After a reconnect the track LiveKit had is published again, not a new one: `mute` turned its WebRTC track off, and a publish leaves
    /// that alone, so its sender is silent from the moment it exists. The rest of the way is an unmuted track's own:
    /// the server is told it is encrypted, and the frame cryptor is attached with the key slot in use.
    private func makeMicrophoneKeeper() -> NativeCallMicrophoneKeeper<LocalAudioTrack> {
        let room = room
        let publications = { @MainActor in room.localParticipant.localAudioTracks.filter { $0.source == .microphone } }
        return NativeCallMicrophoneKeeper(engine: .init(isConnected: { room.connectionState == .connected },
                                                        isPublicationMuted: {
                                                            let publications = publications()
                                                            return publications.isEmpty ? nil : publications.allSatisfy(\.isMuted)
                                                        },
                                                        setPublished: { enabled in
                                                            guard !enabled else {
                                                                try await publications().first?.unmute()
                                                                return
                                                            }
                                                            // LiveKit's own mute reaches only the first.
                                                            for publication in publications() {
                                                                try await publication.mute()
                                                            }
                                                        },
                                                        makeTrack: {
                                                            // The room sets neither, so these are the defaults `setMicrophone`
                                                            // takes: `AudioCaptureOptions()` and no statistics.
                                                            await LocalAudioTrack.createTrack()
                                                        },
                                                        isMuted: { $0.isMuted },
                                                        setMuted: { track, isMuted in
                                                            try await isMuted ? track.mute() : track.unmute()
                                                        },
                                                        isBeingPublished: { $0.trackState == .started },
                                                        publish: { track in
                                                            _ = try await room.localParticipant.publish(audioTrack: track,
                                                                                                        options: track.publishOptions as? AudioPublishOptions)
                                                            MXLog.info("Published the microphone")
                                                        },
                                                        publishMuted: { track in
                                                            try await NativeCallAudio.startingInputMuted {
                                                                try await room.localParticipant.publish(audioTrack: track,
                                                                                                        options: track.publishOptions as? AudioPublishOptions)
                                                            }
                                                            MXLog.info("Published a muted microphone")
                                                        }),
                                          onReturnTimeout: { [weak self] in self?.send(.microphoneLost) })
    }

    /// Publishing the camera is a MUTE/UNMUTE of the same publication once
    /// it exists, so toggling never renegotiates and never disturbs audio.
    /// AGENT-PLATFORM (1.0.5): a new camera is built by `cameraStarter`, not by LiveKit's `setCamera`.
    func setCamera(enabled: Bool) async throws {
        do {
            try await cameraStarter.setEnabled(enabled)
        } catch {
            throw NativeCallTransportError.cameraUnavailable(String(describing: error))
        }
        if enabled {
            logCameraCapture("started")
        }
    }

    func stopCameraStart() {
        cameraStarter.stopStart()
    }

    func switchCamera() async throws {
        // While LiveKit puts the camera back there is no publication: refused, as a second start of its capture would be.
        guard let track = room.localParticipant.firstCameraPublication?.track as? LocalVideoTrack,
              let cameraCapturer = track.capturer as? CameraCapturer else {
            throw NativeCallTransportError.cameraUnavailable("the camera is not capturing")
        }
        do {
            _ = try await cameraCapturer.switchCameraPosition()
        } catch {
            await cameraStarter.captureWasRestarted(track)
            throw NativeCallTransportError.cameraUnavailable(String(describing: error))
        }
        // The switch stops and starts the capture past the track: turned off in between, it would run on.
        await cameraStarter.captureWasRestarted(track)
        // The switch restarts the same capture session.
        logCameraCapture("switched")
    }

    // MARK: - The camera outside the app (AGENT-PLATFORM (1.0.5))

    private func makeCameraStarter() -> NativeCallCameraStarter<LocalVideoTrack> {
        let room = room
        let publications = { @MainActor in room.localParticipant.localVideoTracks.filter { $0.source == .camera } }
        return NativeCallCameraStarter(engine: .init(isConnected: { room.connectionState == .connected },
                                                     hasPublication: { !publications().isEmpty },
                                                     isPublicationOn: { publications().contains { !$0.isMuted } },
                                                     setPublished: { enabled in
                                                         guard !enabled else {
                                                             try await room.localParticipant.setCamera(enabled: true,
                                                                                                       captureOptions: Self.currentCameraCaptureOptions,
                                                                                                       publishOptions: Self.videoPublishOptions)
                                                             return
                                                         }
                                                         // LiveKit's own off reaches only the first.
                                                         for publication in publications() {
                                                             try await publication.mute()
                                                             if let track = publication.track as? LocalVideoTrack { await Self.stopCapture(of: track) }
                                                         }
                                                     },
                                                     publishedTracks: { publications().compactMap { $0.track as? LocalVideoTrack } },
                                                     makeTrack: { [weak self] in
                                                         // The room's default leaves statistics off; so does this.
                                                         let track = await LocalVideoTrack.createCameraTrack(options: Self.currentCameraCaptureOptions)
                                                         if let self { track.capturer.add(delegate: self) }
                                                         return track
                                                     },
                                                     allowCaptureOutsideApp: { [weak self] track in
                                                         guard let capturer = track.capturer as? CameraCapturer else { return }
                                                         self?.cameraCaptureSession = capturer.captureSession
                                                         Self.allowCaptureOutsideApp(capturer)
                                                     },
                                                     publish: { track in
                                                         _ = try await room.localParticipant.publish(videoTrack: track, options: Self.videoPublishOptions)
                                                     },
                                                     unpublish: { track in
                                                         guard let publication = room.localParticipant.localVideoTracks.first(where: { $0.track === track }) else { return }
                                                         try await room.localParticipant.unpublish(publication: publication)
                                                     },
                                                     isMuted: { $0.isMuted },
                                                     mute: { try? await $0.mute() },
                                                     unmute: { try? await $0.unmute() },
                                                     // The capturer counts a start from its first moment, the track once it runs.
                                                     isBeingPublished: { $0.trackState == .started || $0.capturer.captureState == .started },
                                                     stop: { await Self.stopCapture(of: $0) }),
                                       onReturnTimeout: { [weak self] in self?.send(.participantsUpdated) })
    }

    /// Stops the track and what is left of its capture. The capturer counts its starts, and a switch of the lens starts
    /// it past the track, so one stop can leave the camera running.
    private static func stopCapture(of track: LocalVideoTrack) async {
        try? await track.stop()
        for _ in 0..<3 where track.capturer.captureState != .stopped {
            _ = try? await track.capturer.stopCapture()
        }
    }

    /// Multitasking camera access must be set before the capture session first runs (`AVCaptureSession.h`), and
    /// only where it is supported. The session is the capturer's for life, so mute, unmute and a switch keep it.
    private static func allowCaptureOutsideApp(_ capturer: CameraCapturer) {
        let isSupported = capturer.isMultitaskingAccessSupported
        if isSupported {
            capturer.isMultitaskingAccessEnabled = true
        }
        MXLog.info("New camera capture: outside the app supported \(isSupported), enabled \(capturer.isMultitaskingAccessEnabled)")
    }

    /// The flag read back from the capture session after a start: the proof that the camera may run outside the app.
    private func logCameraCapture(_ event: String) {
        guard let cameraCapturer else { return }
        MXLog.info("Camera capture \(event): outside the app enabled \(cameraCapturer.isMultitaskingAccessEnabled), running \(cameraCapturer.captureSession.isRunning)")
    }

    /// iOS stops our camera's capture outside the app when it can't run there (a lock, access refused, another app
    /// taking the camera) and says why; the session pauses the camera rather than leave the peer a frozen frame.
    private func observeCameraInterruptions() {
        let center = NotificationCenter.default
        center.publisher(for: AVCaptureSession.wasInterruptedNotification)
            .merge(with: center.publisher(for: AVCaptureSession.interruptionEndedNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                self?.cameraCaptureChanged(notification)
            }
            .store(in: &cancellables)
    }

    private func cameraCaptureChanged(_ notification: Notification) {
        guard let session = notification.object as? AVCaptureSession,
              session === cameraCapturer?.captureSession || session === cameraCaptureSession else { return }
        if notification.name == AVCaptureSession.wasInterruptedNotification {
            let reason = (notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int).map(String.init) ?? "unknown"
            MXLog.warning("Camera capture interrupted, reason \(reason)")
            send(.cameraInterruptionChanged(isInterrupted: true))
        } else {
            MXLog.info("Camera capture interruption ended")
            send(.cameraInterruptionChanged(isInterrupted: false))
        }
    }

    func setEncryptionKey(_ key: Data, index: Int32, identity: String) {
        guard let keyProvider else {
            MXLog.warning("Received a media key for an unencrypted transport, ignoring it")
            return
        }
        keyProvider.setKey(keyData: key, participantId: identity, index: index)
    }

    func setSenderKeyIndex(_ index: Int32) {
        // Installing a key doesn't move the senders (LiveKit 2.19.0); this does, the live ones and any published later.
        keyProvider?.setCurrentKeyIndex(index)
    }

    var remoteTracks: [NativeCallTransportTrack] {
        var tracks = [NativeCallTransportTrack]()
        for participant in room.remoteParticipants.values {
            guard let identity = participant.identity?.stringValue else { continue }
            for case let publication as RemoteTrackPublication in participant.trackPublications.values {
                guard let track = transportTrack(identity: identity, publication: publication) else { continue }
                tracks.append(track)
            }
        }
        return tracks
    }

    /// Which simulcast layer to ask for, by how many videos are on screen.
    ///
    /// This replaced a two-position switch (1 video high, everything else
    /// medium) that blanketed a 3-way call's half-screen tiles — and a
    /// group's full-bleed stage — with 640×360 upscaled to fill, which is
    /// exactly the softness the operator reported. Two tiles still cover
    /// most of the screen each: they deserve the top layer. Past four, the
    /// tiles are small enough that the low layer both looks right and stops
    /// the downlink growing linearly with the roster.
    ///
    /// A group's Focus (question 383) is not a grid: the staged person fills most of the screen and takes the top
    /// layer, the filmstrip's tiles are thumbnails and take the lowest, however many there are.
    nonisolated static func preferredVideoQuality(subscribedVideoCount: Int, isStaged: Bool? = nil) -> VideoQuality {
        if let isStaged {
            return isStaged ? .high : .low
        }
        return switch subscribedVideoCount {
        case ..<3: .high
        case 3...4: .medium
        default: .low
        }
    }

    /// The layer for one sender: by the stage when there is one, else by how many videos are on screen.
    nonisolated static func preferredVideoQuality(identity: String, stagedVideoIdentities: Set<String>, subscribedVideoCount: Int) -> VideoQuality {
        preferredVideoQuality(subscribedVideoCount: subscribedVideoCount,
                              isStaged: stagedVideoIdentities.isEmpty ? nil : stagedVideoIdentities.contains(identity))
    }

    func setSubscriptions(authorizedIdentities: Set<String>,
                          stagedVideoIdentities: Set<String>,
                          isTrackExcluded: @escaping @Sendable (NativeCallTransportTrack) -> Bool) async -> Bool {
        var allApplied = true
        // With simulcast published, a grid of tiles has no use for every
        // sender's full 720p layer — ask for the medium one as soon as
        // more than one camera is on screen. The full-bleed 1:1 stage is
        // the single-video case and keeps the high layer.
        //
        // Counted from the VIDEO publications this plan actually subscribes,
        // not from authorized identities (audit C7): an audio-only agent is
        // an authorized identity with no camera, and counting it dropped the
        // flagship 1:1-plus-agent video call's full-bleed stage to the
        // medium layer on every call.
        var subscribedVideoCount = 0
        for participant in room.remoteParticipants.values {
            guard let identity = participant.identity?.stringValue,
                  authorizedIdentities.contains(identity) else { continue }
            for case let publication as RemoteTrackPublication in participant.trackPublications.values {
                guard let track = transportTrack(identity: identity, publication: publication),
                      track.kind == .video, !isTrackExcluded(track) else { continue }
                subscribedVideoCount += 1
            }
        }

        for participant in room.remoteParticipants.values {
            guard let identity = participant.identity?.stringValue else { continue }
            let identityAuthorized = authorizedIdentities.contains(identity)

            for case let publication as RemoteTrackPublication in participant.trackPublications.values {
                guard let track = transportTrack(identity: identity, publication: publication) else { continue }
                let shouldSubscribe = identityAuthorized && !isTrackExcluded(track)
                do {
                    try await publication.set(subscribed: shouldSubscribe)
                } catch {
                    // The plan is only "applied" when the transport really
                    // did it — a swallowed failed unsubscribe kept playing
                    // media the policy had revoked.
                    allApplied = false
                    // Never whose: an identity is an MXID and a device.
                    MXLog.error("Failed updating the subscription to track \(publication.sid): \(error)")
                    continue
                }

                if shouldSubscribe, track.kind == .video {
                    let preferredQuality = Self.preferredVideoQuality(identity: identity,
                                                                      stagedVideoIdentities: stagedVideoIdentities,
                                                                      subscribedVideoCount: subscribedVideoCount)
                    do {
                        try await publication.set(videoQuality: preferredQuality)
                    } catch {
                        // Separate from the subscription above because it
                        // fails for a different, EXPECTED reason: the SDK
                        // refuses a quality preference until the subscription
                        // has actually landed, which is routinely a beat after
                        // we asked for it. Reporting that at ERROR made a
                        // normal race look like a policy failure in the logs
                        // (seen on a device while switching cameras). The plan
                        // still counts as unapplied so the caller's retry
                        // carries the preference — without it a grid stays on
                        // the high layer for every sender.
                        allApplied = false
                        MXLog.info("Video quality preference not applied yet: \(error)")
                    }
                }
            }
        }
        return allApplied
    }

    func setTrackGains(_ gains: [String: Float]) {
        trackGains.setGains(gains)
    }

    private func transportTrack(identity: String,
                                publication: RemoteTrackPublication) -> NativeCallTransportTrack? {
        let kind: NativeCallTransportTrack.Kind? = switch publication.kind {
        case .audio: .audio
        case .video: .video
        default: nil
        }
        guard let kind else { return nil }

        let source: NativeCallTransportTrack.Source = switch publication.source {
        case .microphone: .microphone
        case .camera: .camera
        case .screenShareAudio: .screenShareAudio
        case .screenShareVideo: .screenShareVideo
        default: .unknown
        }

        return .init(identity: identity,
                     name: publication.name,
                     isSubscribed: publication.isSubscribed,
                     kind: kind,
                     trackID: publication.sid.stringValue,
                     source: source,
                     isMuted: publication.isMuted,
                     isStreamPaused: publication.streamState == .paused,
                     isEncrypted: publication.encryptionType != .none)
    }
}

// MARK: - VideoCapturerDelegate (AGENT-PLATFORM (1.0.5))

extension LiveKitCallTransport: VideoCapturerDelegate {
    /// LiveKit starts our camera's capture past us when it puts the camera back after a full reconnect.
    nonisolated func capturer(_ capturer: VideoCapturer, didUpdate state: VideoCapturer.CapturerState) {
        guard state == .started else { return }
        send { transport in
            transport.cameraStarter.captureDidStart { $0.capturer === capturer }
            return nil
        }
    }
}

// MARK: - NativeCallVideoRendering

extension LiveKitCallTransport: NativeCallVideoRendering {
    /// The only place in the app that turns a descriptor into pixels.
    ///
    /// `SwiftUIVideoView` takes a LiveKit `VideoTrack`, which is why the
    /// resolution happens here and not in the view: the view asks for a
    /// descriptor it derived, and gets back an opaque `AnyView`.
    func videoView(for source: NativeCallVideoSource) -> AnyView? {
        guard let track = videoTrack(for: source) else { return nil }
        // `.fill` matches how every messenger renders a call tile, and the
        // mirror mode is left on `.auto` so the front camera mirrors and the
        // back camera does not — which is what users expect from a preview.
        let layoutMode: VideoView.LayoutMode = source.source == .screenShareVideo ? .fit : .fill
        return AnyView(SwiftUIVideoView(track, layoutMode: layoutMode, mirrorMode: .auto))
    }

    func canRenderPictureInPictureVideo(for source: NativeCallVideoSource) -> Bool {
        videoTrack(for: source) != nil
    }

    func pictureInPictureVideoView(for source: NativeCallVideoSource, onDrawingChange: @escaping (Bool) -> Void) -> UIView? {
        guard let track = videoTrack(for: source) else { return nil }

        let videoView = VideoView()
        // The whole point of this path: Metal stops rendering in the
        // background, a sample-buffer layer does not.
        videoView.renderMode = .sampleBuffer
        videoView.layoutMode = source.source == .screenShareVideo ? .fit : .fill
        videoView.mirrorMode = .auto
        videoView.add(delegate: self)
        pictureInPictureDrawing[ObjectIdentifier(videoView)] = onDrawingChange
        videoView.track = track
        return videoView
    }

    func tearDownPictureInPictureVideoView(_ view: UIView) {
        pictureInPictureDrawing[ObjectIdentifier(view)] = nil
        // Reassigning the track is the SDK's only deregistration path —
        // `VideoView` has no deinit and the underlying RTC track would keep
        // a dead adapter in its fan-out list otherwise.
        (view as? VideoView)?.track = nil
    }

    private func videoTrack(for source: NativeCallVideoSource) -> VideoTrack? {
        if source.isLocal {
            return room.localParticipant.firstCameraVideoTrack
        }
        guard let participant = room.remoteParticipants.values.first(where: {
            $0.identity?.stringValue == source.identity
        }) else {
            return nil
        }
        // Match the publication the descriptor names; falling back to "any
        // camera" would render the wrong stream after a republish.
        let publication = participant.trackPublications.values.first { publication in
            publication.sid.stringValue == source.trackID
        }
        return publication?.track as? VideoTrack
    }
}

// AGENT-PLATFORM (1.0.5)
extension LiveKitCallTransport: VideoViewDelegate {
    /// The window's picture draws, or has stopped. A shared screen doesn't fill the window: from its first frame on nothing of the
    /// card under it shows at its sides.
    nonisolated func videoView(_ videoView: VideoView, didUpdate isRendering: Bool) {
        MXLog.info("The floating window's picture \(isRendering ? "draws" : "has stopped")")
        Task { @MainActor in
            if isRendering { videoView.backgroundColor = videoView.layoutMode == .fit ? .black : nil }
            pictureInPictureDrawing[ObjectIdentifier(videoView)]?(isRendering)
        }
    }
}

// MARK: - NativeCallVoiceLevelReading

extension LiveKitCallTransport: NativeCallVoiceLevelReading {
    /// The LiveKit server refreshes `audioLevel` with its active-speaker
    /// updates, and the runtime squelches between-utterance silence on the
    /// translation tracks — so this envelope is audible speech, the same
    /// signal the EC fork's dock samples.
    func voiceLevel(forUserID userID: String) -> Double {
        // Our OWN voice lives on the local participant: searching only the
        // remotes left every self-facing wave (the roster row, the bar)
        // permanently flat.
        if matches(participant: room.localParticipant, userID: userID) {
            return level(of: room.localParticipant)
        }
        guard let participant = room.remoteParticipants.values.first(where: {
            matches(participant: $0, userID: userID)
        }) else {
            return 0
        }
        return level(of: participant)
    }

    var loudestVoiceLevel: Double {
        let remotes = room.remoteParticipants.values.map { level(of: $0) }
        return ([level(of: room.localParticipant)] + remotes).max() ?? 0
    }

    /// The identity carries a device suffix (`@bob:host:DEVICE`); a caller
    /// naming the user must still match.
    private func matches(participant: Participant, userID: String) -> Bool {
        let identity = participant.identity?.stringValue ?? ""
        return identity == userID || identity.hasPrefix("\(userID):")
    }

    private func level(of participant: Participant) -> Double {
        guard participant.isSpeaking else { return 0 }
        return Double(min(1, max(0, participant.audioLevel)))
    }
}

// MARK: - RoomDelegate

extension LiveKitCallTransport: RoomDelegate {
    nonisolated func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        send(.didDisconnect(error: error.map { String(describing: $0) }))
    }

    nonisolated func roomIsReconnecting(_ room: Room) {
        send(.isReconnecting)
    }

    nonisolated func roomDidReconnect(_ room: Room) {
        send { transport in
            // Data packets sent while we were reconnecting were dropped on
            // our side (LiveKit only delivers them when connected), so what
            // we knew about holds is stale — fail open to the muted glyph —
            // and nobody re-announced to us, so we re-announce ourselves.
            transport.heldIdentities.removeAll()
            if transport.isAnnouncedHeld {
                Task { await transport.sendHoldMessage(true) }
            }
            return .didReconnect
        }
    }

    // AGENT-PLATFORM (1.0.5): a full reconnect takes our tracks down, and LiveKit puts back only the unmuted ones.
    nonisolated func room(_ room: Room, participant: LocalParticipant, didUnpublishTrack publication: LocalTrackPublication) {
        let track = publication.track
        send { transport in
            let isConnected = transport.room.connectionState == .connected
            if let track = track as? LocalAudioTrack, publication.source == .microphone {
                let wasMuted = transport.microphone.wasUnpublished(track, isConnected: isConnected)
                return wasMuted && isConnected ? .microphoneLost : .participantsUpdated
            }
            if let track = track as? LocalVideoTrack, publication.source == .camera {
                transport.cameraStarter.wasUnpublished(track, isConnected: isConnected)
            }
            return .participantsUpdated
        }
    }

    nonisolated func room(_ room: Room, participant: LocalParticipant, didPublishTrack publication: LocalTrackPublication) {
        let track = publication.track
        send { transport in
            if let track = track as? LocalAudioTrack, publication.source == .microphone {
                transport.microphone.wasPublished(track)
            }
            if let track = track as? LocalVideoTrack, publication.source == .camera {
                transport.cameraStarter.wasPublished(track)
            }
            return .participantsUpdated
        }
    }

    nonisolated func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        send { transport in
            // A late joiner never saw our hold announcement.
            if transport.isAnnouncedHeld {
                Task { await transport.sendHoldMessage(true) }
            }
            return .participantDidConnect
        }
    }

    nonisolated func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        let identity = participant.identity?.stringValue
        send { transport in
            if let identity {
                transport.heldIdentities.remove(identity)
            }
            return .participantDidDisconnect
        }
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data, forTopic topic: String, encryptionType: EncryptionType) {
        // The sender is whoever LiveKit says it is — the payload names
        // nobody, so a peer can only mark itself. Agents never hold.
        guard topic == Self.holdTopic, let participant, participant.kind != .agent,
              let identity = participant.identity?.stringValue else { return }
        guard let message = try? JSONDecoder().decode(HoldMessage.self, from: data) else { return }
        send { transport in
            if message.held {
                transport.heldIdentities.insert(identity)
            } else {
                transport.heldIdentities.remove(identity)
            }
            return .participantsUpdated
        }
    }

    nonisolated func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) {
        send(.participantsUpdated)
    }

    nonisolated func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) {
        // Mute is its OWN event: no track is published or unpublished and
        // nobody starts speaking, so without this hook a remote mute only
        // surfaced when some unrelated event happened to re-read the
        // snapshot — the operator saw their own mic toggle "fix" the
        // other device's stale state.
        send(.participantsUpdated)
    }

    nonisolated func room(_ room: Room, participant: Participant, didUpdateAttributes attributes: [String: String]) {
        // The agent's live state document (`spiral.agent.state`) changes
        // on every applied reconfigure — the derivation re-reads it from
        // the participant snapshot.
        send(.participantsUpdated)
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant, didPublishTrack publication: RemoteTrackPublication) {
        send(.participantsUpdated)
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        // The plan never asks for an unencrypted track in an encrypted call, but the server can send one unasked, and
        // LiveKit gives it no decryptor: silenced here, at once. The server's word is final for a publication, and
        // frames it only calls encrypted are dropped by the decryptor. The next look's gain for it is 0 too.
        if keyProvider != nil, publication.encryptionType == .none, let audio = publication.track as? RemoteAudioTrack {
            audio.volume = 0
            MXLog.error("Silenced an unencrypted track \(publication.sid) in an encrypted call")
        }
        send(.didSubscribeToTrack)
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication) {
        send(.participantsUpdated)
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant, didUnpublishTrack publication: RemoteTrackPublication) {
        // A withdrawn publication is how a translation lane ends; the
        // derivation must re-read the snapshot or the listening surfaces
        // keep offering a language nobody produces any more.
        send(.participantsUpdated)
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant, didFailToSubscribeTrackWithSid trackSid: Track.Sid, error: LiveKitError) {
        // A failed subscription is a track we believe we are hearing and
        // are not — a lane that never landed must not keep ducking the
        // original (fail audible: the derivation re-reads the snapshot).
        // Never whose track: an identity is an MXID and a device.
        MXLog.error("Failed subscribing to track \(trackSid): \(error)")
        send(.participantsUpdated)
    }

    nonisolated func room(_ room: Room, participant: RemoteParticipant, trackPublication: RemoteTrackPublication, didUpdateStreamState streamState: StreamState) {
        // G10 — the SFU pausing a congested video stream is a state the
        // screen narrates ("Video paused"), not a silent freeze.
        send(.participantsUpdated)
    }

    nonisolated func room(_ room: Room, participant: Participant, didUpdateConnectionQuality quality: ConnectionQuality) {
        // G10 — quality changes re-derive the "Poor connection" line.
        send(.participantsUpdated)
    }

    nonisolated func room(_ room: Room, trackPublication: TrackPublication, didUpdateE2EEState state: E2EEState) {
        // Frame-decryption truth: this is where an inaudible-but-connected
        // participant explains itself (missingKey, decryptionFailed, ...).
        MXLog.info("E2EE state for track \(trackPublication.sid) (\(trackPublication.kind)): \(state)")
        let isHealthy = switch state {
        case .ok, .key_ratcheted, .new: true
        default: false
        }
        let sid = trackPublication.sid
        send { transport in
            // The publication does not expose its owner — resolve the
            // identity through the roster instead.
            guard let identity = transport.room.remoteParticipants.values.first(where: { participant in
                participant.trackPublications.keys.contains(sid)
            })?.identity?.stringValue else { return nil }
            return .encryptionHealthChanged(identity: identity, isHealthy: isHealthy)
        }
    }
}

// MARK: - Our camera's capture starts (AGENT-PLATFORM (1.0.5))

/// Every capture start of our camera. A publication that exists is muted and unmuted in place (no renegotiation, the
/// same capture session); a new camera is built here, so multitasking camera access is set before its capture first
/// runs, which LiveKit's `setCamera` (build, start and publish in one call) gives no moment for. Changes run one at a
/// time in order, as LiveKit's own publish runner ran them: an enable behind a build waits for it, then unmutes. The
/// person's off and the call's end win over a build in flight: it doesn't publish; or its picture is off at once, on the
/// track itself, and what lands is taken down. Neither the off nor the changes behind it wait for that publish.
///
/// A full reconnect takes the camera down and LiveKit puts it back by itself, past this queue
/// (`LocalParticipant.republishAllTracks`), unless it was off. Until it is back there is no publication, and LiveKit's own
/// off does nothing: an off then goes to the track itself, at once, and so does an on after it. While its publish may
/// still land no other camera is made: the others could be shown the wrong one of two. An off stops the track, which
/// then no longer tells that its publish is under way, so that is remembered.
///
/// After a hard drop nobody puts it back but the session's rejoin: it reads as it was last asked, so the rejoin and a hold
/// know, and an on before the new connection is only remembered.
@MainActor
final class NativeCallCameraStarter<Track: Equatable> {
    struct Engine {
        var isConnected: @MainActor () -> Bool
        /// A camera publication exists, muted or not.
        var hasPublication: @MainActor () -> Bool
        /// It exists and isn't muted.
        var isPublicationOn: @MainActor () -> Bool
        /// Mutes or unmutes the publication that exists.
        var setPublished: @MainActor (Bool) async throws -> Void
        /// The tracks of every camera publication there is.
        var publishedTracks: @MainActor () -> [Track]
        var makeTrack: @MainActor () async -> Track
        /// Allows the capture outside the app where it can be, before the track's capture first runs.
        var allowCaptureOutsideApp: @MainActor (Track) -> Void
        /// Starts the track's capture and publishes it.
        var publish: @MainActor (Track) async throws -> Void
        /// Takes a published track's publication down.
        var unpublish: @MainActor (Track) async throws -> Void
        var isMuted: @MainActor (Track) -> Bool
        /// Turns a track's picture off at once, published or not, then stops its capture.
        var mute: @MainActor (Track) async -> Void
        /// Starts a track's capture and turns its picture on, published or not.
        var unmute: @MainActor (Track) async -> Void
        /// A publish of the track, whose capture nobody stopped, has begun and has neither landed nor failed.
        var isBeingPublished: @MainActor (Track) -> Bool
        /// Stops a track's capture.
        var stop: @MainActor (Track) async -> Void
    }

    private let engine: Engine
    /// How long before a look at what became of a camera LiveKit is putting back. Under the bound the session gives an on.
    private let returnTimeout: Duration
    /// The camera LiveKit didn't put back has been seen to.
    private let onReturnTimeout: @MainActor () -> Void
    /// Moves on every off and teardown: a build started before it doesn't publish.
    private var stopCount = 0
    private var lastChange: Task<Void, Never>?
    /// The last thing asked of the camera.
    private var isWanted = false
    /// Our own new camera while its publish is under way.
    private var building: Track?
    /// The ons that wait for it.
    private var buildWaiters: [CheckedContinuation<Void, Error>] = []
    /// The camera LiveKit is putting back after a full reconnect.
    private var returning: Track?
    /// When LiveKit's publish of it was first seen to have begun.
    private var returnBegan: ContinuousClock.Instant?
    /// We stopped it on its way: `isBeingPublished` says nothing any more.
    private var wasReturnStopped = false
    /// The longest a publish that began takes to land or fail: LiveKit gives the first frame 10 s and the server's answer 10 s.
    private let publishLimit: Duration
    /// A lost connection took the camera down, on or off, and the next one hasn't it yet.
    private var isDropped = false
    /// Taken down by us: its unpublish is no reconnect.
    private var discarded: Track?
    @CancellableTask private var returnTimeoutTask: Task<Void, Never>?
    private var returnWaiters: [CheckedContinuation<Void, Never>] = []

    init(engine: Engine,
         returnTimeout: Duration = .seconds(8),
         publishLimit: Duration = .seconds(25),
         onReturnTimeout: @escaping @MainActor () -> Void) {
        self.engine = engine
        self.returnTimeout = returnTimeout
        self.publishLimit = publishLimit
        self.onReturnTimeout = onReturnTimeout
    }

    /// On, or on its way back: a hold, a pause and the control must not take the gap for a camera that is off.
    var isEnabled: Bool {
        engine.hasPublication() ? engine.isPublicationOn() : isReturning
    }

    var isReturning: Bool {
        (returning != nil || isDropped) && isWanted && !engine.hasPublication()
    }

    func setEnabled(_ enabled: Bool) async throws {
        isWanted = enabled
        if !enabled {
            // Not behind the queue: neither publish waits for it.
            for step in giveWay() {
                await step.value
            }
        }
        let stopCountAtRequest = stopCount
        let previous = lastChange
        let change = Task { @MainActor in
            await previous?.value
            try await self.apply(enabled, stopCountAtRequest: stopCountAtRequest)
        }
        lastChange = Task { _ = try? await change.value }
        try await change.value
    }

    /// The person turned the camera off, and that change waits its turn: whatever camera there is goes dark now, one that is
    /// being started or put back, and one that is published.
    func stopStart() {
        isWanted = false
        giveWay()
        for track in engine.publishedTracks() {
            Task { await turnOff(track) }
        }
    }

    /// The call is ending: a build in flight doesn't publish.
    func tearDown() {
        stopStart()
        isDropped = false
        stopWaitingForReturn()
    }

    /// Every on asked for until now gives way, and a camera on its way out goes dark at once.
    @discardableResult
    private func giveWay() -> [Task<Void, Never>] {
        stopCount += 1
        wakeReturnWaiters()
        wakeBuildWaiters(with: .success(()))
        var steps: [Task<Void, Never>] = []
        if let building { steps.append(Task { await turnOff(building) }) }
        if let returning { steps.append(Task { await turnOffReturning(returning) }) }
        return steps
    }

    /// A new connection starts: LiveKit puts nothing back into it, and the rejoin builds a camera of its own.
    func connectionWillStart() {
        guard let track = returning else { return }
        isDropped = true
        stopWaitingForReturn()
        Task { await turnOff(track) }
    }

    /// LiveKit took our camera's publication down; while connected that is a full reconnect, and it puts one that was on
    /// back.
    func wasUnpublished(_ track: Track, isConnected: Bool) {
        guard track != discarded, !engine.hasPublication() else { return }
        guard isConnected else {
            // One that was off too: turned on before the new connection, as by a hold's resume, it is the rejoin's to build.
            isDropped = true
            return
        }
        guard !engine.isMuted(track) else { return }
        returning = track
        returnBegan = engine.isBeingPublished(track) ? .now : nil
        wasReturnStopped = false
        waitForReturn()
        // Turned off between LiveKit's unpublish and this word of it.
        if !isWanted { Task { await turnOffReturning(track) } }
    }

    /// A capture has started: LiveKit's publish of the camera it puts back has begun. One that was turned off before that
    /// is stopped at once rather than when it lands.
    func captureDidStart(_ isOf: (Track) -> Bool) {
        guard let returning, isOf(returning) else { return }
        returnBegan = returnBegan ?? .now
        if !isWanted {
            Task { await turnOffReturning(returning) }
        } else if engine.isMuted(returning) {
            // An on waits to hear whether LiveKit left it out.
            wakeReturnWaiters()
        }
    }

    func wasPublished(_ track: Track) {
        if returning == track { stopWaitingForReturn() }
        // Turned off on its way back: LiveKit may have started the capture after that, with the picture off.
        if !isWanted { Task { await turnOff(track) } }
    }

    /// A switch of the lens stopped and started the track's capture: turned off, or taken down for good, meanwhile, it
    /// must not run on.
    func captureWasRestarted(_ track: Track) async {
        guard !isWanted || (!engine.hasPublication() && returning == nil) else { return }
        await engine.stop(track)
    }

    private func turnOff(_ track: Track) async {
        await engine.mute(track)
        await engine.stop(track)
    }

    private func turnOffReturning(_ track: Track) async {
        if returning == track {
            if returnBegan == nil, engine.isBeingPublished(track) { returnBegan = .now }
            wasReturnStopped = true
        }
        await turnOff(track)
    }

    /// LiveKit's publish of the camera it puts back has begun, and may still land.
    private func mayStillLand(_ track: Track) -> Bool {
        guard wasReturnStopped, let returnBegan else { return engine.isBeingPublished(track) }
        return ContinuousClock.now - returnBegan < publishLimit
    }

    private func waitForReturn() {
        returnTimeoutTask = Task { [weak self, returnTimeout] in
            try? await Task.sleep(for: returnTimeout)
            guard !Task.isCancelled else { return }
            // On a task of its own: what it publishes must not be cancelled with the wait.
            Task { await self?.lookAtTheReturn() }
        }
    }

    /// It still isn't back. LiveKit is slow with it, and it stays LiveKit's; or it failed, or hasn't come to it yet, and
    /// the same track is published here. One that is off is let go: LiveKit leaves a muted one out.
    private func lookAtTheReturn() async {
        guard let track = returning, !engine.hasPublication() else { return }
        if mayStillLand(track) {
            waitForReturn()
            return
        }
        if isWanted, !engine.isMuted(track) {
            do {
                try await engine.publish(track)
            } catch {
                MXLog.warning("Couldn't put the camera back after a reconnect; it is off: \(error)")
                await turnOff(track)
            }
        } else {
            await turnOff(track)
        }
        if returning == track { stopWaitingForReturn() }
        onReturnTimeout()
    }

    private func stopWaitingForReturn() {
        returning = nil
        returnTimeoutTask = nil
        wakeReturnWaiters()
    }

    private func wakeReturnWaiters() {
        let waiters = returnWaiters
        returnWaiters = []
        waiters.forEach { $0.resume() }
    }

    private func wakeBuildWaiters(with result: Result<Void, Error>) {
        let waiters = buildWaiters
        buildWaiters = []
        waiters.forEach { $0.resume(with: result) }
    }

    /// Publishes a new camera, on a task of its own: an off lets go of whoever waits for it, not of the publish.
    private func build(_ track: Track) {
        building = track
        Task {
            var failure: Error?
            do {
                try await engine.publish(track)
            } catch {
                failure = error
            }
            // A publish can fail after its capture started.
            if failure != nil || !isWanted {
                await discard(track, wasPublished: true)
            }
            building = nil
            wakeBuildWaiters(with: failure.map { .failure($0) } ?? .success(()))
        }
    }

    private func apply(_ enabled: Bool, stopCountAtRequest: Int) async throws {
        guard enabled else {
            if engine.hasPublication() {
                try await engine.setPublished(false)
            }
            return
        }
        while let returning, !engine.hasPublication(), stopCountAtRequest == stopCount {
            // On its way as it is.
            guard engine.isMuted(returning) else { return }
            if mayStillLand(returning) {
                await engine.unmute(returning)
                return
            }
            // Off before LiveKit came to it, so LiveKit leaves it out, and a new one is built once that is sure.
            await withCheckedContinuation { returnWaiters.append($0) }
        }
        if let building, stopCountAtRequest == stopCount {
            // On again while the camera that was turned off is still being published, and not yet being taken down.
            if engine.isMuted(building), building != discarded { await engine.unmute(building) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard self.building != nil else { return continuation.resume() }
                buildWaiters.append(continuation)
            }
        }
        // Turned off, or the call ended, since this enable was asked for.
        guard stopCountAtRequest == stopCount else { return }
        // Between two connections: the rejoin turns it on.
        if isDropped, !engine.isConnected() { return }
        // Built below, or it failed and is off.
        defer { isDropped = false }
        if engine.hasPublication() {
            try await engine.setPublished(true)
            return
        }
        let track = await engine.makeTrack()
        guard stopCountAtRequest == stopCount else {
            await discard(track, wasPublished: false)
            return
        }
        engine.allowCaptureOutsideApp(track)
        build(track)
        try await withCheckedThrowingContinuation { buildWaiters.append($0) }
    }

    /// A track that must not send: its publication taken down if it has one, and its capture stopped whatever
    /// that did, so a failed unpublish can't leave a camera running that nothing reaches.
    private func discard(_ track: Track, wasPublished: Bool) async {
        discarded = track
        if wasPublished {
            do {
                try await engine.unpublish(track)
            } catch {
                MXLog.warning("Couldn't unpublish a camera that must not send; stopping its capture: \(error)")
            }
        }
        await engine.stop(track)
    }
}

// MARK: - Ordered delivery

/// Runs work on the main actor in the order it was offered, one item at a
/// time.
///
/// LiveKit raises every room callback on one serial delegate queue, and
/// `NativeCallSession` reads the resulting events as a sequence: a
/// `didReconnect` is only honoured while the call is already `reconnecting`,
/// so one that overtook its `isReconnecting` would be dropped by the guard
/// and leave a working call to die on the reconnect timeout. An unstructured
/// `Task { @MainActor in }` per callback only preserves that order for as
/// long as the main actor's executor happens to run independent jobs in
/// submission order, which nothing in the language promises.
///
/// This is the mechanism behind `SDKListener.onMainActor`, which the sibling
/// `MatrixRTCSessionProxy` uses for the same reason. That primitive cannot be
/// reused as-is: its input is a private closure reachable only through the
/// Rust SDK's listener protocol conformances, none of which LiveKit adopts.
final nonisolated class MainActorSerialDelivery: Sendable {
    private let continuation: AsyncStream<@MainActor @Sendable () -> Void>.Continuation

    init() {
        // Unbounded by default: a burst has to queue up, never be dropped.
        let (stream, continuation) = AsyncStream<@MainActor @Sendable () -> Void>.makeStream()
        self.continuation = continuation

        Task { @MainActor in
            for await work in stream {
                work()
            }
        }
    }

    /// Queues `work`. Delivery order is the order these calls return in.
    func enqueue(_ work: @escaping @MainActor @Sendable () -> Void) {
        continuation.yield(work)
    }

    deinit {
        // Ends the consumer task above. Releasing the continuation alone does
        // not finish the stream (SE-0406), which would leak that task.
        continuation.finish()
    }
}
