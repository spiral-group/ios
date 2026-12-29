//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import AVFoundation
import Combine
import Foundation
@testable import Spiral
import SwiftUI
import Testing

// AGENT-PLATFORM (1.0.5): a call asks for the camera itself, in the call, and sends nothing before iOS allows it.

@Suite(.timeLimit(.minutes(1)))
struct NativeCallCameraAccessTests {
    private let roomID = "!room:matrix.org"

    @Test("The question comes once, over a call that can be seen in the app in front; a refusal isn't asked about again",
          arguments: [(AVAuthorizationStatus.authorized, true, true, NativeCallCameraStep.goOn),
                      (.authorized, false, false, .goOn),
                      (.notDetermined, true, true, .ask),
                      (.notDetermined, false, true, .askLater),
                      (.notDetermined, true, false, .askLater),
                      (.denied, true, true, .stayOff),
                      (.denied, false, true, .stayOff),
                      (.restricted, true, true, .stayOff)])
    func step(permission: AVAuthorizationStatus, isAppActive: Bool, isCallSeen: Bool, expected: NativeCallCameraStep) {
        #expect(NativeCallCameraStep(permission: permission, isAppActive: isAppActive, isCallSeen: isCallSeen) == expected)
    }

    @Test("Allowed long ago, a video call starts with the camera and nobody is asked")
    func anAllowedCameraStartsWithTheCall() async throws {
        let call = makeCall(Phone(permission: .authorized))

        call.viewModel.start()
        try await waitUntil { call.viewModel.context.viewState.isCameraEnabled && call.transport.isCameraEnabled }

        #expect(call.phone.questionsAsked == 0)
        #expect(call.joinedAs == .video)
        try await waitUntil { call.lastIntent == .video }
        await call.session.stop()
    }

    @Test("Never asked, the call goes on under the question, dark for everybody, and the answer decides; a refusal is all there is to say",
          arguments: [true, false])
    func neverAskedInFront(isAllowed: Bool) async throws {
        let call = makeCall(Phone(permission: .notDetermined))

        call.viewModel.start()
        try await waitUntil { call.phone.questionsAsked == 1 && call.lastIntent != nil }
        #expect(call.session.state == .connected)
        #expect(!call.viewModel.context.viewState.isCameraEnabled)
        #expect(call.joinedAs == .audio)
        #expect(call.lastIntent == .audio)
        #expect(!call.askedTheCameraOn)

        call.phone.answer(isAllowed)
        if isAllowed {
            try await waitUntil { call.viewModel.context.viewState.isCameraEnabled && call.lastIntent == .video }
            #expect(call.transport.isCameraEnabled)
        } else {
            try await Task.sleep(for: .milliseconds(100))
            #expect(!call.viewModel.context.viewState.isCameraEnabled)
            #expect(!call.askedTheCameraOn)
            #expect(call.lastIntent == .audio)
            #expect(call.session.state == .connected)
        }
        #expect(call.viewModel.context.alertInfo == nil)
        #expect(call.phone.questionsAsked == 1)

        if !isAllowed {
            call.viewModel.context.send(viewAction: .toggleCamera)
            try await waitUntil { call.viewModel.context.alertInfo?.id == .cameraDenied }
        }
        await call.session.stop()
    }

    @Test("Refused while the call is out of sight, nothing is said then or when it is seen again")
    func refusedOutOfSight() async throws {
        let call = makeCall(Phone(permission: .notDetermined))
        call.viewModel.start()
        try await waitUntil { call.phone.questionsAsked == 1 && call.lastIntent != nil }

        call.session.deviceWillLock()
        call.phone.answer(false)
        try await Task.sleep(for: .milliseconds(100))
        call.session.deviceDidUnlock()
        call.session.setVisibility(.init(isFullScreen: true, isWindowShowing: false))
        try await Task.sleep(for: .milliseconds(100))

        #expect(call.viewModel.context.alertInfo == nil)
        #expect(!call.askedTheCameraOn)
        #expect(call.lastIntent == .audio)
        #expect(call.phone.questionsAsked == 1)
        await call.session.stop()
    }

    @Test("Allowed, but the camera didn't start: that is said, and the call says audio")
    func allowedButTheCameraFails() async throws {
        let call = makeCall(Phone(permission: .notDetermined))
        call.transport.setCameraEnabledClosure = { if $0 { throw NativeCallTransportError.cameraUnavailable("busy") } }
        call.viewModel.start()
        try await waitUntil { call.phone.questionsAsked == 1 && call.lastIntent != nil }

        call.phone.answer(true)
        try await waitUntil { call.viewModel.context.alertInfo != nil }

        #expect(call.viewModel.context.alertInfo?.id == .cameraUnavailable)
        #expect(!call.viewModel.context.viewState.isCameraEnabled)
        #expect(call.askedTheCameraOn)
        #expect(call.lastIntent == .audio)
        await call.session.stop()
    }

    @Test("The notice of a camera that didn't start goes with the call: it says the call goes on, and it covered the next ring")
    func theCameraNoticeEndsWithTheCall() async throws {
        let call = makeCall(Phone(permission: .notDetermined))
        call.transport.setCameraEnabledClosure = { if $0 { throw NativeCallTransportError.cameraUnavailable("busy") } }
        call.viewModel.start()
        try await waitUntil { call.phone.questionsAsked == 1 && call.lastIntent != nil }
        call.phone.answer(true)
        try await waitUntil { call.viewModel.context.alertInfo?.id == .cameraUnavailable }

        await call.session.stop()

        try await waitUntil { call.viewModel.context.alertInfo == nil }
    }

    @Test("On screen too: the first picture to come changes the call's layout under the notice, and the notice still goes with the call")
    func theCameraNoticeLeavesTheScreenWithTheCall() async throws {
        let call = makeCall(Phone(permission: .authorized))
        call.transport.setCameraEnabledClosure = { if $0 { throw NativeCallTransportError.cameraUnavailable("busy") } }
        let window = try UIWindow(windowScene: #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        let host = UIHostingController(rootView: NativeCallScreen(context: call.viewModel.context, videoRenderer: nil))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        call.viewModel.start()
        try await waitUntil { host.presentedViewController is UIAlertController && host.presentedViewController?.isBeingPresented == false }
        #expect(!call.viewModel.context.viewState.isVideoCall)

        call.viewModel.nativeCallSession(call.session, didChangeActiveVideo: true, isSpeakerEnabled: true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(host.presentedViewController is UIAlertController, "the call goes on, so what it says stays")
        await call.session.stop()

        try await waitUntil { host.presentedViewController == nil }
    }

    @Test("A call that failed under the camera's notice says so: the failure takes the notice's place")
    func aFailedEndReplacesTheCameraNotice() async throws {
        let call = makeCall(Phone(permission: .authorized))
        call.transport.setCameraEnabledClosure = { if $0 { throw NativeCallTransportError.cameraUnavailable("busy") } }
        call.viewModel.start()
        try await waitUntil { call.viewModel.context.alertInfo?.id == .cameraUnavailable }

        await call.session.stop(reason: .failed(.disconnected))

        try await waitUntil { call.viewModel.context.alertInfo?.id == .callFailed }
    }

    @Test("Ended from the system's screen, the notice is gone before the call's screen is")
    func theCameraNoticeGoesBeforeTheScreen() async throws {
        let systemActions = PassthroughSubject<CallKitServiceAction, Never>()
        let callKitService = CallKitServiceMock(.init())
        callKitService.actions = systemActions.eraseToAnyPublisher()
        let call = makeCall(Phone(permission: .authorized), callKitService: callKitService)
        call.transport.setCameraEnabledClosure = { if $0 { throw NativeCallTransportError.cameraUnavailable("busy") } }
        var noticesAtDismissal: [Bool] = []
        let subscription = call.viewModel.actions.sink { [viewModel = call.viewModel] action in
            if case .dismiss = action { noticesAtDismissal.append(viewModel.context.alertInfo != nil) }
        }
        call.viewModel.start()
        try await waitUntil { call.viewModel.context.alertInfo?.id == .cameraUnavailable }

        systemActions.send(.endCall(roomID: roomID))

        try await waitUntil { !noticesAtDismissal.isEmpty }
        #expect(noticesAtDismissal == [false])
        subscription.cancel()
        await call.session.stop()
    }

    /// The camera's turn comes after the microphone's, at the start and at a resume: a lock can land between them.
    @Test("Locked before the camera's turn, a camera iOS doesn't allow isn't paused: the unlock tries nothing and says nothing",
          arguments: [AVAuthorizationStatus.denied, .notDetermined], [false, true])
    func lockedBeforeTheCamerasTurn(permission: AVAuthorizationStatus, isAfterAHold: Bool) async throws {
        let call = makeCall(Phone(permission: permission, isAppActive: false))
        var microphoneTurns = 0
        call.transport.setMicrophoneEnabledClosure = { [weak transport = call.transport, weak session = call.session] enabled in
            transport?.underlyingIsMicrophoneEnabled = enabled
            guard enabled else { return }
            microphoneTurns += 1
            if isAfterAHold, microphoneTurns == 1 {
                session?.setOnHold(true)
            } else {
                session?.deviceWillLock()
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        call.viewModel.start()
        if isAfterAHold {
            // A hold under the start is told twice, by its own step and by the start's end.
            try await waitUntil { call.lastIntent != nil && call.transport.announceHoldReceivedInvocations.last == true }
            call.session.setOnHold(false)
            try await waitUntil { call.transport.announceHoldReceivedInvocations.last == false }
        }
        try await waitUntil { call.session.state == .connected && call.lastIntent != nil }
        #expect(microphoneTurns == (isAfterAHold ? 2 : 1))
        try await Task.sleep(for: .milliseconds(50))
        let intentsSent = call.rtcSession.setMediaCallsCount

        call.phone.isAppActive = true
        call.session.deviceDidUnlock()
        call.session.setVisibility(.init(isFullScreen: true, isWindowShowing: false))
        try await Task.sleep(for: .milliseconds(100))

        #expect(call.viewModel.context.alertInfo == nil)
        #expect(call.rtcSession.setMediaCallsCount == intentsSent, "a camera that fails to resume sends the intent again")
        #expect(call.lastIntent == .audio)
        #expect(!call.askedTheCameraOn)
        #expect(call.phone.questionsAsked == (permission == .notDetermined ? 1 : 0))

        if permission == .notDetermined {
            call.phone.answer(true)
            try await waitUntil { call.transport.isCameraEnabled && call.lastIntent == .video }
        }
        await call.session.stop()
    }

    @Test("Answered on a locked phone, the question waits for the unlock and for the app in front")
    func neverAskedWhileLocked() async throws {
        let call = makeCall(Phone(permission: .notDetermined, isAppActive: false))
        call.session.setVisibility(.init(isFullScreen: true, isWindowShowing: false, isAppActive: false))
        call.session.deviceWillLock()

        call.viewModel.start()
        try await waitUntil { call.session.state == .connected && call.lastIntent != nil }
        call.session.deviceDidUnlock()
        try await Task.sleep(for: .milliseconds(100))
        #expect(call.phone.questionsAsked == 0, "unlocked, but another app is in front")
        #expect(call.lastIntent == .audio)
        #expect(!call.viewModel.context.viewState.isCameraEnabled)

        call.phone.isAppActive = true
        call.session.setVisibility(.init(isFullScreen: true, isWindowShowing: false))
        try await waitUntil { call.phone.questionsAsked == 1 }
        #expect(!call.askedTheCameraOn)
        // Closing the question makes the app active again, which is told as any other time.
        call.session.setVisibility(.init(isFullScreen: true, isWindowShowing: false))
        call.phone.answer(true)
        try await waitUntil { call.transport.isCameraEnabled && call.lastIntent == .video }

        #expect(call.phone.questionsAsked == 1)
        await call.session.stop()
    }

    @Test("Minimised to its bar the call asks nothing; seen again it does")
    func minimisedToTheBar() async throws {
        let call = makeCall(Phone(permission: .notDetermined))
        call.session.setVisibility(.init(isFullScreen: false, isWindowShowing: false))

        call.viewModel.start()
        try await waitUntil { call.session.state == .connected && call.lastIntent != nil }
        try await Task.sleep(for: .milliseconds(100))
        #expect(call.phone.questionsAsked == 0)
        #expect(call.lastIntent == .audio, "off, not paused")

        call.session.setVisibility(.init(isFullScreen: true, isWindowShowing: false))
        try await waitUntil { call.phone.questionsAsked == 1 }
        call.phone.answer(true)
        try await waitUntil { call.transport.isCameraEnabled }
        await call.session.stop()
    }

    @Test("Refused in an earlier call, nothing is asked or said until the button is tapped; allowed in Settings, the tap turns it on")
    func refusedBefore() async throws {
        let call = makeCall(Phone(permission: .denied))

        call.viewModel.start()
        try await waitUntil { call.session.state == .connected && call.lastIntent != nil }
        call.session.setVisibility(.init(isFullScreen: true, isWindowShowing: false))
        try await Task.sleep(for: .milliseconds(100))
        #expect(call.viewModel.context.alertInfo == nil)
        #expect(!call.viewModel.context.viewState.isCameraEnabled)
        #expect(call.joinedAs == .audio)
        #expect(call.lastIntent == .audio)

        call.viewModel.context.send(viewAction: .toggleCamera)
        try await waitUntil { call.viewModel.context.alertInfo != nil }
        #expect(call.viewModel.context.alertInfo?.id == .cameraDenied)
        #expect(call.viewModel.context.alertInfo?.title == UntranslatedL10n.screenNativeCallCameraDeniedTitle)
        #expect(call.phone.questionsAsked == 0)
        #expect(!call.askedTheCameraOn)

        call.phone.permission = .authorized
        call.viewModel.context.send(viewAction: .toggleCamera)
        try await waitUntil { call.viewModel.context.viewState.isCameraEnabled && call.lastIntent == .video }
        #expect(call.phone.questionsAsked == 0)
        await call.session.stop()
    }

    @Test("In a voice call the button asks; while the question is up nothing is sent", arguments: [true, false])
    func theButtonOfAVoiceCall(isAllowed: Bool) async throws {
        let call = makeCall(Phone(permission: .notDetermined), media: .audio)
        call.viewModel.start()
        try await waitUntil { call.session.state == .connected && call.lastIntent != nil }
        #expect(call.phone.questionsAsked == 0)

        call.viewModel.context.send(viewAction: .toggleCamera)
        try await waitUntil { call.phone.questionsAsked == 1 }
        #expect(!call.askedTheCameraOn)
        call.phone.answer(isAllowed)
        try await waitUntil { isAllowed ? call.viewModel.context.viewState.isCameraEnabled : call.viewModel.context.alertInfo?.id == .cameraDenied }

        #expect(call.transport.isCameraEnabled == isAllowed)
        #expect(call.phone.questionsAsked == 1)
        await call.session.stop()
    }

    @Test("Held under the question, the camera that was allowed comes with the resume, not before")
    func heldUnderTheQuestion() async throws {
        let call = makeCall(Phone(permission: .notDetermined))
        call.viewModel.start()
        try await waitUntil { call.phone.questionsAsked == 1 }

        call.session.setOnHold(true)
        try await waitUntil { call.transport.announceHoldReceivedInvocations == [true] }
        call.phone.answer(true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!call.askedTheCameraOn)

        call.session.setOnHold(false)
        try await waitUntil { call.transport.isCameraEnabled && call.lastIntent == .video }
        #expect(call.phone.questionsAsked == 1)
        await call.session.stop()
    }

    @Test("Held before anybody was asked, the question comes with the resume", arguments: [AVAuthorizationStatus.notDetermined, .denied])
    func heldBeforeTheQuestion(permission: AVAuthorizationStatus) async throws {
        let call = makeCall(Phone(permission: permission, isAppActive: false))
        call.viewModel.start()
        try await waitUntil { call.session.state == .connected && call.lastIntent != nil }

        call.session.setOnHold(true)
        try await waitUntil { call.transport.announceHoldReceivedInvocations == [true] }
        call.phone.isAppActive = true
        call.session.setVisibility(.init(isFullScreen: true, isWindowShowing: false))
        try await Task.sleep(for: .milliseconds(100))
        #expect(call.phone.questionsAsked == 0)
        #expect(!call.viewModel.context.viewState.isCameraEnabled)

        call.session.setOnHold(false)
        try await waitUntil { call.transport.announceHoldReceivedInvocations == [true, false] }
        if permission == .notDetermined {
            try await waitUntil { call.phone.questionsAsked == 1 }
            call.phone.answer(true)
            try await waitUntil { call.transport.isCameraEnabled }
        } else {
            try await Task.sleep(for: .milliseconds(100))
            #expect(call.phone.questionsAsked == 0)
            #expect(call.viewModel.context.alertInfo == nil)
            #expect(!call.askedTheCameraOn)
        }
        await call.session.stop()
    }

    @Test("Hung up under the question, its answer turns nothing on and says nothing", arguments: [true, false])
    func hungUpUnderTheQuestion(isAllowed: Bool) async throws {
        let call = makeCall(Phone(permission: .notDetermined))
        call.viewModel.start()
        try await waitUntil { call.phone.questionsAsked == 1 }

        await call.session.stop()
        call.phone.answer(isAllowed)
        try await Task.sleep(for: .milliseconds(100))

        #expect(!call.askedTheCameraOn)
        #expect(call.viewModel.context.alertInfo == nil)
    }

    @Test("Turned off again before the question could come, it never comes")
    func turnedOffBeforeTheQuestion() async throws {
        let call = makeCall(Phone(permission: .notDetermined, isAppActive: false))
        call.viewModel.start()
        try await waitUntil { call.session.state == .connected && call.lastIntent != nil }

        await call.session.setCameraEnabled(false)
        call.phone.isAppActive = true
        call.session.setVisibility(.init(isFullScreen: true, isWindowShowing: false))
        try await Task.sleep(for: .milliseconds(100))

        #expect(call.phone.questionsAsked == 0)
        await call.session.stop()
    }

    @Test("A call that rings somebody rings as the video call it is; what this device says of itself is audio",
          arguments: [AVAuthorizationStatus.denied, .notDetermined])
    func theRingSaysWhichCallItIs(permission: AVAuthorizationStatus) async throws {
        let call = makeCall(Phone(permission: permission), notifyRoom: true)

        call.viewModel.start()
        if permission == .notDetermined {
            try await waitUntil { call.phone.questionsAsked == 1 }
            call.phone.answer(false)
        }
        try await waitUntil { call.lastIntent != nil }

        #expect(call.joinedAs == .video)
        #expect(call.lastIntent == .audio)
        await call.session.stop()
    }

    // MARK: - Harness

    /// The permission, the app's state and the question, as iOS would hold them.
    private final class Phone {
        var permission: AVAuthorizationStatus
        var isAppActive: Bool
        private(set) var questionsAsked = 0
        private var question: CheckedContinuation<Bool, Never>?

        init(permission: AVAuthorizationStatus, isAppActive: Bool = true) {
            self.permission = permission
            self.isAppActive = isAppActive
        }

        func answer(_ isAllowed: Bool) {
            permission = isAllowed ? .authorized : .denied
            question?.resume(returning: isAllowed)
            question = nil
        }

        var access: NativeCallCameraAccess {
            .init(permission: { self.permission }, isAppActive: { self.isAppActive }, request: {
                self.questionsAsked += 1
                return await withCheckedContinuation { self.question = $0 }
            })
        }
    }

    private struct Call {
        let phone: Phone
        let session: NativeCallSession
        let viewModel: NativeCallScreenViewModel
        let transport: NativeCallTransportMock
        let rtcSession: MatrixRTCSessionMock

        var joinedAs: NativeCallMedia? {
            rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.media
        }

        var lastIntent: NativeCallMedia? {
            rtcSession.setMediaReceivedInvocations.last
        }

        var askedTheCameraOn: Bool {
            transport.setCameraEnabledReceivedInvocations.contains(true)
        }
    }

    private func makeCall(_ phone: Phone,
                          media: NativeCallMedia = .video,
                          notifyRoom: Bool = false,
                          callKitService: CallKitServiceMock = .init(.init())) -> Call {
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
        transport.setMicrophoneEnabledClosure = { [weak transport] in transport?.underlyingIsMicrophoneEnabled = $0 }
        transport.setCameraEnabledClosure = { [weak transport] enabled in
            #expect(!enabled || phone.permission == .authorized, "a camera iOS doesn't allow sends black")
            transport?.underlyingIsCameraEnabled = enabled
        }
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }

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

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: notifyRoom,
                                        configuration: .init(media: media, scope: .group),
                                        transport: transport,
                                        microphoneAccess: .granted,
                                        cameraAccess: phone.access,
                                        endToneDuration: .zero)
        let viewModel = NativeCallScreenViewModel(session: session,
                                                  callKitService: callKitService,
                                                  agentCenter: NativeAgentCenterController(agentPlatformService: nil,
                                                                                           roomID: roomID,
                                                                                           room: .none),
                                                  appMediator: AppMediatorMock(.init()),
                                                  haptics: .none,
                                                  audioRouting: .inert,
                                                  isVideoCall: media == .video,
                                                  roomID: roomID,
                                                  roomName: "Native call",
                                                  scope: .group,
                                                  myLanguageStore: .onDevice(of: nil))
        return Call(phone: phone, session: session, viewModel: viewModel, transport: transport, rtcSession: rtcSession)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<5000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("condition not reached within the wait budget", sourceLocation: sourceLocation)
    }
}
