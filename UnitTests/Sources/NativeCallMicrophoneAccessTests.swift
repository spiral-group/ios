//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import AVFoundation
import Combine
import Foundation
@testable import Spiral
import Testing
import UIKit

// AGENT-PLATFORM (1.0.5): WebRTC no longer asks for the microphone, so a call does.

@Suite(.timeLimit(.minutes(1)))
struct NativeCallMicrophoneAccessTests {
    private let roomID = "!room:matrix.org"

    @Test("A call asks for the microphone once, only in front, and joins muted without it",
          arguments: [(AVAuthorizationStatus.authorized, true, NativeCallMicrophoneStep.goOn),
                      (.authorized, false, .goOn),
                      (.notDetermined, true, .ask),
                      (.notDetermined, false, .joinMuted),
                      (.denied, true, .joinMuted),
                      (.denied, false, .joinMuted),
                      (.restricted, true, .joinMuted)])
    func step(permission: AVAuthorizationStatus, isAppActive: Bool, expected: NativeCallMicrophoneStep) {
        #expect(NativeCallMicrophoneStep(permission: permission, isAppActive: isAppActive) == expected)
    }

    @Test("The question is answered before the microphone is published, and a refusal never fails the call",
          arguments: [true, false])
    func anUndeterminedPermissionIsAskedFirst(isGranted: Bool) async {
        let phone = Phone(permission: .notDetermined, answer: isGranted)
        let transport = makeTransport()
        transport.setMicrophoneEnabledClosure = { [weak transport] enabled in
            #expect(phone.questionsAsked == 1, "published before the question")
            transport?.underlyingIsMicrophoneEnabled = enabled
        }
        let session = makeSession(phone: phone, transport: transport)

        await session.start()

        #expect(phone.questionsAsked == 1)
        #expect(transport.setMicrophoneEnabledReceivedInvocations == (isGranted ? [true] : []))
        #expect(session.joinedMuted == !isGranted)
        #expect(session.state == .connected)
        await session.stop()
    }

    @Test("A call that rings somebody asks before the join rings them; an answer joins first", arguments: [true, false])
    func theQuestionComesBeforeTheRing(rings: Bool) async {
        let phone = Phone(permission: .notDetermined, answer: true)
        let rtcSession = makeRTCSession()
        var questionsAskedAtJoin: Int?
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            questionsAskedAtJoin = phone.questionsAsked
            return .success(())
        }
        let session = makeSession(phone: phone, transport: makeTransport(), rtcSession: rtcSession, notifyRoom: rings)

        await session.start()

        #expect(questionsAskedAtJoin == (rings ? 1 : 0))
        #expect(phone.questionsAsked == 1)
        #expect(session.state == .connected)
        await session.stop()
    }

    @Test("Answered on a locked phone, the call is muted, the system is told, and the question comes with the app")
    func aLockedAnswerAsksOnceTheAppIsInFront() async throws {
        let phone = Phone(permission: .notDetermined, isAppActive: false, answer: true)
        let transport = makeTransport()
        transport.setMicrophoneEnabledClosure = { [weak transport] in transport?.underlyingIsMicrophoneEnabled = $0 }
        let session = makeSession(phone: phone, transport: transport)
        let callKitService = CallKitServiceMock(.init())
        let viewModel = makeViewModel(session: session, callKitService: callKitService)

        viewModel.start()
        try await waitUntil { callKitService.requestAudioEnabledRoomIDReceivedArguments?.enabled == false }
        try await waitUntil { !viewModel.context.viewState.isMicrophoneEnabled }
        #expect(session.state == .connected)
        #expect(phone.questionsAsked == 0)
        #expect(!transport.setMicrophoneEnabledReceivedInvocations.contains(true))

        phone.isAppActive = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await waitUntil { viewModel.context.viewState.isMicrophoneEnabled }

        #expect(phone.questionsAsked == 1)
        #expect(callKitService.requestAudioEnabledRoomIDReceivedArguments?.enabled == true)
        #expect(!session.joinedMuted)
        await session.stop()
    }

    @Test("With the microphone refused in Settings, the call goes on muted and its button says where to change it")
    func aRefusedMicrophoneIsExplainedOnTheButton() async throws {
        let phone = Phone(permission: .denied, answer: false)
        let transport = makeTransport()
        let session = makeSession(phone: phone, transport: transport)
        let viewModel = makeViewModel(session: session, callKitService: CallKitServiceMock(.init()))

        viewModel.start()
        try await waitUntil { session.state == .connected && !viewModel.context.viewState.isMicrophoneEnabled }
        #expect(viewModel.context.alertInfo == nil)

        viewModel.context.send(viewAction: .toggleMicrophone)
        try await waitUntil { viewModel.context.alertInfo != nil }

        #expect(viewModel.context.alertInfo?.id == .microphoneDenied)
        #expect(viewModel.context.alertInfo?.message == L10n.dialogPermissionMicrophone)
        #expect(phone.questionsAsked == 0)
        #expect(!transport.setMicrophoneEnabledReceivedInvocations.contains(true))
        await session.stop()
    }

    @Test("Held, the button stays on, as the resume will give the microphone back; tapped, the person comes back muted", arguments: [true, false])
    func theButtonOfAHeldCall(isTapped: Bool) async throws {
        let transport = makeTransport()
        transport.setMicrophoneEnabledClosure = { [weak transport] in transport?.underlyingIsMicrophoneEnabled = $0 }
        let session = makeSession(phone: Phone(permission: .authorized, answer: true), transport: transport)
        let viewModel = makeViewModel(session: session, callKitService: CallKitServiceMock(.init()))
        viewModel.start()
        try await waitUntil { session.state == .connected && transport.isMicrophoneEnabled && viewModel.context.viewState.isMicrophoneEnabled }

        session.setOnHold(true)
        try await waitUntil { transport.announceHoldCallsCount == 1 }
        #expect(!transport.isMicrophoneEnabled)
        #expect(viewModel.context.viewState.isMicrophoneEnabled)

        if isTapped {
            viewModel.context.send(viewAction: .toggleMicrophone)
            try await waitUntil { !viewModel.context.viewState.isMicrophoneEnabled }
        }
        session.setOnHold(false)
        try await waitUntil { transport.announceHoldCallsCount == 2 }
        try await waitUntil { viewModel.context.viewState.isMicrophoneEnabled == transport.isMicrophoneEnabled }
        #expect(transport.isMicrophoneEnabled == !isTapped)
        await session.stop()
    }

    // MARK: - Harness

    /// The permission and the app's state, as iOS would hold them.
    private final class Phone {
        var permission: AVAuthorizationStatus
        var isAppActive: Bool
        private(set) var questionsAsked = 0
        private let answer: Bool

        init(permission: AVAuthorizationStatus, isAppActive: Bool = true, answer: Bool) {
            self.permission = permission
            self.isAppActive = isAppActive
            self.answer = answer
        }

        var access: NativeCallMicrophoneAccess {
            .init(permission: { self.permission }, isAppActive: { self.isAppActive }, request: {
                self.questionsAsked += 1
                self.permission = self.answer ? .authorized : .denied
                return self.answer
            })
        }
    }

    private func makeTransport() -> NativeCallTransportMock {
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.remoteParticipants = []
        transport.remoteTracks = []
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = false
        transport.underlyingIsCameraEnabled = false
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        return transport
    }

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

    private func makeSession(phone: Phone,
                             transport: NativeCallTransportMock,
                             rtcSession: MatrixRTCSessionMock? = nil,
                             notifyRoom: Bool = false) -> NativeCallSession {
        NativeCallSession(rtcSession: rtcSession ?? makeRTCSession(),
                          isRoomEncrypted: false,
                          notifyRoom: notifyRoom,
                          configuration: .init(media: .audio, scope: .group),
                          transport: transport,
                          microphoneAccess: phone.access,
                          endToneDuration: .zero)
    }

    private func makeViewModel(session: NativeCallSession, callKitService: CallKitServiceProtocol) -> NativeCallScreenViewModel {
        NativeCallScreenViewModel(session: session,
                                  callKitService: callKitService,
                                  agentCenter: NativeAgentCenterController(agentPlatformService: nil,
                                                                           roomID: roomID,
                                                                           room: .none),
                                  appMediator: AppMediatorMock(.init()),
                                  haptics: .none,
                                  audioRouting: .inert,
                                  isVideoCall: false,
                                  roomID: roomID,
                                  roomName: "Native call",
                                  scope: .group,
                                  myLanguageStore: .onDevice(of: nil))
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<5000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("condition not reached within the wait budget")
    }
}
