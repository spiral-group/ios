//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Observation
@testable import Spiral
import Testing
import UIKit

@MainActor
struct NativeCallScreenCoordinatorTests {
    /// A call can start from Recents, a push notification or the room list, and
    /// none of those open the room — so the live timeline is unsubscribed and
    /// its item provider does not exist. Building the call screen used to read
    /// it for the Agent Center doorbell and crashed on the implicitly
    /// unwrapped provider; the doorbell now rides the agents' own state
    /// documents, so a call touches no timeline at all.
    @Test
    func buildingTheCallScreenTouchesNoTimeline() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        roomProxy.matrixRTCSessionReturnValue = .success(makeRTCSession())
        let timeline = try #require(roomProxy.timeline as? TimelineProxyMock)

        let coordinator = NativeCallScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                                        callKitService: CallKitServiceMock(.init()),
                                                                        agentPlatformService: nil,
                                                                        agentsStore: nil,
                                                                        accountSettings: UserSettings.mock().account,
                                                                        isRoomEncrypted: false,
                                                                        notifyRoom: false,
                                                                        isAnswer: false,
                                                                        configuration: .init(media: .audio, scope: .direct),
                                                                        appMediator: AppMediatorMock(.init()),
                                                                        mediaProvider: nil))

        // Give any deferred work a chance to run before asserting the absence.
        try await Task.sleep(for: .milliseconds(100))
        #expect(!timeline.subscribeForUpdatesCalled)

        withExtendedLifetime(coordinator) { }
    }

    /// AGENT-PLATFORM (1.0.5): «Call anyway» shares with the named person's unverified devices; «Withdraw
    /// verification and call» stops holding their reset identity against them. Each asks only its own.
    @Test
    func aRefusedRingSetsAsideWhatItNamed() async {
        let roomProxy = JoinedRoomProxyMock(.init())
        roomProxy.ignoreDeviceTrustDevicesReturnValue = .success(())
        roomProxy.withdrawVerificationUserIDsReturnValue = .success(())

        #expect(await NativeCallScreenCoordinator.setAside(.init(userID: "@bob:matrix.org", insecureDevices: ["PHONE"]), in: roomProxy))
        #expect(roomProxy.ignoreDeviceTrustDevicesReceivedDevices == ["@bob:matrix.org": ["PHONE"]])
        #expect(!roomProxy.withdrawVerificationUserIDsCalled)

        #expect(await NativeCallScreenCoordinator.setAside(.init(userID: "@carol:matrix.org", insecureDevices: nil), in: roomProxy))
        #expect(roomProxy.withdrawVerificationUserIDsReceivedUserIDs == ["@carol:matrix.org"])
        #expect(roomProxy.ignoreDeviceTrustDevicesCallsCount == 1)

        roomProxy.withdrawVerificationUserIDsReturnValue = .failure(.eventNotFound)
        #expect(await !NativeCallScreenCoordinator.setAside(.init(userID: "@carol:matrix.org", insecureDevices: nil), in: roomProxy))
    }

    /// Brief 0068 Slice 2 — the lesson of attempt 1: the tab coordinator
    /// `stop()`s the overlay it replaces and `start()`s the one it presents.
    /// A PARKED call screen must survive the first and not re-join on the
    /// second; only an un-parked stop ends the call.
    @Test
    func aParkedCallScreenSurvivesReplacementAndDoesNotRejoinOnReturn() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let rtcSession = makeRTCSession()
        rtcSession.leaveReturnValue = .success(())
        roomProxy.matrixRTCSessionReturnValue = .success(rtcSession)
        let callKitService = CallKitServiceMock(.init())
        let coordinator = NativeCallScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                                        callKitService: callKitService,
                                                                        agentPlatformService: nil,
                                                                        agentsStore: nil,
                                                                        accountSettings: UserSettings.mock().account,
                                                                        isRoomEncrypted: false,
                                                                        notifyRoom: false,
                                                                        isAnswer: false,
                                                                        configuration: .init(media: .audio, scope: .direct),
                                                                        appMediator: AppMediatorMock(.init()),
                                                                        mediaProvider: nil))
        coordinator.start()
        try await Task.sleep(for: .milliseconds(300))
        // The real transport behind this coordinator fails its connect in a
        // test process, so the session's own start outcome is not the
        // subject here; what the coordinator does with stop()/start() is.
        let joinsAfterFirstStart = rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount
        let leavesAfterFirstStart = rtcSession.leaveCallsCount
        let teardownsAfterFirstStart = callKitService.tearDownCallSessionForRoomIDCallKitIDCallsCount

        // Replaced while parked: the overlay's teardown reaches stop().
        coordinator.isParked = true
        coordinator.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(rtcSession.leaveCallsCount == leavesAfterFirstStart, "a parked call is not left")
        #expect(callKitService.tearDownCallSessionForRoomIDCallKitIDCallsCount == teardownsAfterFirstStart,
                "nor torn down in CallKit")

        // Brought back: presented again, so start() runs again.
        coordinator.isParked = false
        coordinator.start()
        try await Task.sleep(for: .milliseconds(200))
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == joinsAfterFirstStart, "no second join")

        // An un-parked stop is the real thing.
        coordinator.stop()
        try await Task.sleep(for: .milliseconds(300))
        #expect(callKitService.tearDownCallSessionForRoomIDCallKitIDCallsCount == teardownsAfterFirstStart + 1,
                "the un-parked stop tears the call down")
    }

    /// AGENT-PLATFORM (1.0.5): following the overlay must not keep the call screen alive after its call ends — an
    /// observation that held the coordinator strongly re-registered for ever.
    @Test
    func theCallScreenIsReleasedAfterTheCallEnds() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let rtcSession = makeRTCSession()
        rtcSession.leaveReturnValue = .success(())
        roomProxy.matrixRTCSessionReturnValue = .success(rtcSession)
        let overlay = OverlayStateStub()
        weak var released: NativeCallScreenCoordinator?
        do {
            let coordinator = NativeCallScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                                            callKitService: CallKitServiceMock(.init()),
                                                                            agentPlatformService: nil,
                                                                            agentsStore: nil,
                                                                            accountSettings: UserSettings.mock().account,
                                                                            isRoomEncrypted: false,
                                                                            notifyRoom: false,
                                                                            isAnswer: false,
                                                                            configuration: .init(media: .video, scope: .direct),
                                                                            appMediator: AppMediatorMock(.init()),
                                                                            mediaProvider: nil))
            released = coordinator
            coordinator.followVisibility { overlay.isFullScreen }
            coordinator.start()
            overlay.isFullScreen = false
            try await Task.sleep(for: .milliseconds(100))
            coordinator.stop()
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(released == nil, "the ended call's screen is released while the overlay it followed lives on")
        withExtendedLifetime(overlay) { }
    }

    /// AGENT-PLATFORM (1.0.5): an unlock reaches the session while the call lives, and nothing after it ends.
    @Test
    func anUnlockReachesTheSessionUntilTheCallEnds() {
        let coordinator = makeVideoCoordinator(appMediator: AppMediatorMock(.init()))
        coordinator.followVisibility { false }
        coordinator.start()

        NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        #expect(coordinator.toldUnlocks == 1)

        coordinator.stop()
        NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        #expect(coordinator.toldUnlocks == 1, "the ended call hears nothing")
    }

    /// AGENT-PLATFORM (1.0.5): a lock lets the window's card rest until the unlock, or the app in front where no unlock was heard.
    @Test(arguments: [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.didBecomeActiveNotification])
    func aLockRestsTheWindowsCard(end: Notification.Name) async throws {
        let coordinator = makeVideoCoordinator(appMediator: AppMediatorMock(.init()))
        coordinator.followVisibility { false }
        coordinator.start()
        let pictureInPicture = try #require(coordinator.pictureInPicture)
        pictureInPicture.handleWillStart()
        #expect(pictureInPicture.isCardSeen)

        NotificationCenter.default.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        #expect(!pictureInPicture.isCardSeen)
        NotificationCenter.default.post(name: end, object: nil)
        try await eventually { pictureInPicture.isCardSeen }
        #expect(pictureInPicture.isCardSeen)
        coordinator.stop()
    }

    /// AGENT-PLATFORM (1.0.5): the window showing while the app is in the background is told as outside the app,
    /// where the session decides whether the camera can run.
    @Test
    func theWindowInTheBackgroundIsToldAsOutsideTheApp() throws {
        let appMediator = AppMediatorMock(.init())
        let coordinator = makeVideoCoordinator(appMediator: appMediator)
        coordinator.followVisibility { false }
        coordinator.start()

        appMediator.appState = .background
        let pictureInPicture = try #require(coordinator.pictureInPicture)
        pictureInPicture.handleWillStart()

        #expect(coordinator.toldVisibility == NativeCallVisibility(isFullScreen: false, isWindowShowing: true, isAppActive: false))
        coordinator.stop()
    }

    /// AGENT-PLATFORM (1.0.5): home with no window up: nobody sees the call, whatever its screen was. Nor does a window that was
    /// only asked for count there; one that then opens does.
    @Test
    func outsideTheAppOnlyAWindowThatIsUpCounts() throws {
        let appMediator = AppMediatorMock(.init())
        appMediator.appState = .active
        let coordinator = makeVideoCoordinator(appMediator: appMediator)
        coordinator.followVisibility { true }
        coordinator.start()
        #expect(coordinator.toldVisibility?.isSeen == true)

        appMediator.appState = .background
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(coordinator.toldVisibility == NativeCallVisibility(isFullScreen: true, isWindowShowing: false, isAppActive: false))

        let pictureInPicture = try #require(coordinator.pictureInPicture)
        pictureInPicture.markWindowRequested()
        #expect(coordinator.toldVisibility?.isWindowShowing == false)
        pictureInPicture.handleWillStart()
        #expect(coordinator.toldVisibility?.isWindowShowing == true)
        pictureInPicture.handleDidStop()
        #expect(coordinator.toldVisibility?.isWindowShowing == false, "closed, or it failed to open")
        coordinator.stop()
    }

    /// AGENT-PLATFORM (1.0.5): back in the app under its PIN pad, with the window closed outside, nobody sees the call yet; the
    /// unlock shows it. The cover that comes up as the app only resigns (Control Center) changes nothing.
    @Test
    func behindTheAppsLockTheCallIsntSeen() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let main = UIWindow(windowScene: scene), lock = UIWindow(windowScene: scene)
        main.isHidden = false
        defer { main.isHidden = true; lock.isHidden = true }
        let windowManager = WindowManagerMock()
        windowManager.mainWindow = main
        windowManager.alternateWindow = lock
        let appMediator = AppMediatorMock(.init())
        appMediator.windowManager = windowManager
        let coordinator = makeVideoCoordinator(appMediator: appMediator)
        coordinator.followVisibility { true }
        coordinator.start()

        appMediator.appState = .inactive
        lock.isHidden = false
        main.isHidden = true
        #expect(coordinator.toldVisibility?.isSeen == true, "Control Center over the call")

        appMediator.appState = .background
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(coordinator.toldVisibility?.isSeen == false)

        appMediator.appState = .active
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await eventually { coordinator.toldVisibility?.isAppActive == true }
        #expect(coordinator.toldVisibility == NativeCallVisibility(isFullScreen: true, isWindowShowing: false, isBehindAppLock: true))
        #expect(coordinator.toldVisibility?.isSeen == false, "the PIN pad covers it")

        // The unlock, as `WindowManager.switchToMain` does it: the lock's own window goes a moment later.
        main.isHidden = false
        #expect(coordinator.toldVisibility?.isSeen == true)
        coordinator.stop()
    }

    /// AGENT-PLATFORM (1.0.5): the window outside the app says who the call is with when no camera is left on: theirs off before the
    /// app leaves or under the window, ours on or off by then. No screen is mounted here, as SwiftUI updates none outside the app.
    @Test(arguments: [true, false], [true, false])
    func theWindowSaysWhoTheCallIsWith(isOursOn: Bool, isTheirsOffFirst: Bool) throws {
        let coordinator = makeVideoCoordinator(appMediator: AppMediatorMock(.init()))
        coordinator.start()
        let pictureInPicture = try #require(coordinator.pictureInPicture)
        
        setCameras(of: coordinator, ours: isOursOn, theirs: !isTheirsOffFirst)
        pictureInPicture.handleWillStart()
        #expect(pictureInPicture.shown.card?.person.userID == "@bob:matrix.org")
        
        setCameras(of: coordinator, ours: false, theirs: false)
        #expect(pictureInPicture.shown.card?.person.userID == "@bob:matrix.org")
        #expect(pictureInPicture.contentChildCount == 1)
        coordinator.stop()
    }

    private func setCameras(of coordinator: NativeCallScreenCoordinator, ours: Bool, theirs: Bool) {
        guard let session = coordinator.session, let delegate = session.delegate else {
            Issue.record("No call")
            return
        }
        func tile(_ name: String, isLocal: Bool, isOn: Bool) -> NativeCallVideoTile {
            let userID = "@\(name):matrix.org"
            return .init(participant: .init(id: "\(userID):DEVICE", userID: userID, role: .human, mediaState: .connected,
                                            isSpeaking: false, isAudioEnabled: true, isLocal: isLocal, isVideoEnabled: isOn),
                         source: isOn ? .init(identity: "\(userID):DEVICE", trackID: "TR_\(name)", isLocal: isLocal) : nil)
        }
        let tiles = [tile("alice", isLocal: true, isOn: ours), tile("bob", isLocal: false, isOn: theirs)]
        delegate.nativeCallSession(session, didChangeParticipants: tiles.map(\.participant))
        delegate.nativeCallSession(session, didChangeVideoTiles: tiles)
        delegate.nativeCallSession(session, didChangeActiveVideo: ours || theirs, isSpeakerEnabled: true)
    }

    /// AGENT-PLATFORM (1.0.5): whom the call is with follows the call's own read of the person's agents, which is kept for the next
    /// call, and the chat's members.
    @Test
    func whomTheCallIsWithFollowsTheAgentsReadAndTheMembers() async throws {
        let me = "@me:matrix.org"
        let role = "@agent-0f3c:matrix.org"
        let others = "@assistant-zoe:matrix.org"
        func members(_ userIDs: String...) -> [RoomMemberProxyMock] {
            userIDs.map { RoomMemberProxyMock(with: .init(userID: $0, membership: .join)) }
        }
        let roomProxy = JoinedRoomProxyMock(.init(members: members(me, role), ownUserID: me))
        let membersSubject = CurrentValueSubject<[RoomMemberProxyProtocol], Never>(members(me, role))
        roomProxy.membersPublisher = membersSubject.asCurrentValuePublisher()
        let rtcSession = makeRTCSession()
        rtcSession.underlyingOwnIdentity = "\(me):DEVICE"
        rtcSession.leaveReturnValue = .success(())
        // The call is still being joined for as long as this looks at it.
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            try? await Task.sleep(for: .seconds(10))
            return .success(())
        }
        roomProxy.matrixRTCSessionReturnValue = .success(rtcSession)

        let service = AgentPlatformServiceMock()
        service.agentCenterAnswerToRoomIDClosure = { request, _ in
            if case .listSessions = request { return PlatformAnswer(status: 200, body: #"{"items":[]}"#) }
            return PlatformAnswer(status: 404, body: "{}")
        }
        service.listMyPersonalAgentsReturnValue = .success(.init(agents: [.init(id: "agent-1", matrixUserID: role, displayName: "Work", avatarMXC: nil,
                                                                                visibility: "private", lifecycleState: "active")],
                                                                 provisioningStatus: .ready))
        service.voiceLanguagesReturnValue = .success([])
        service.fetchRoomToolsRoomIDReturnValue = .success(.init(roomID: roomProxy.id, agents: []))
        let settings = UserSettings.mock().account

        let coordinator = NativeCallScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                                        callKitService: CallKitServiceMock(.init()),
                                                                        agentPlatformService: service,
                                                                        agentsStore: nil,
                                                                        accountSettings: settings,
                                                                        isRoomEncrypted: false,
                                                                        notifyRoom: true,
                                                                        isAnswer: false,
                                                                        configuration: .init(media: .audio, scope: .assistant,
                                                                                             chat: .init(joined: [me, role], hinted: [])),
                                                                        appMediator: AppMediatorMock(.init()),
                                                                        mediaProvider: nil))
        let session = try #require(coordinator.session)
        #expect(session.party == .init(agents: [role], areOwn: false), "nothing was read yet")
        #expect(settings.ownAgentIDs == nil)

        coordinator.start()
        try await eventually { session.party.areOwn }
        #expect(session.party == .init(agents: [role], areOwn: true))
        #expect(settings.ownAgentIDs == [role])

        membersSubject.send(members(me, role, others))
        try await eventually { session.party.agents == [others] }
        #expect(session.party == .init(agents: [others], areOwn: false))
        coordinator.stop()
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeVideoCoordinator(appMediator: AppMediatorMock) -> NativeCallScreenCoordinator {
        let roomProxy = JoinedRoomProxyMock(.init())
        let rtcSession = makeRTCSession()
        rtcSession.leaveReturnValue = .success(())
        roomProxy.matrixRTCSessionReturnValue = .success(rtcSession)
        return NativeCallScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                             callKitService: CallKitServiceMock(.init()),
                                                             agentPlatformService: nil,
                                                             agentsStore: nil,
                                                             accountSettings: UserSettings.mock().account,
                                                             isRoomEncrypted: false,
                                                             notifyRoom: false,
                                                             isAnswer: false,
                                                             configuration: .init(media: .video, scope: .direct),
                                                             appMediator: appMediator,
                                                             mediaProvider: nil))
    }

    private func makeRTCSession() -> MatrixRTCSessionMock {
        let rtcSession = MatrixRTCSessionMock()
        rtcSession.underlyingOwnIdentity = "@alice:matrix.org:DEVICE"
        rtcSession.underlyingUpdates = Empty().eraseToAnyPublisher()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .success(())
        rtcSession.setMediaReturnValue = .success(())
        rtcSession.rtcNotificationEventIDReturnValue = "$ring:matrix.org"
        rtcSession.transportCredentialsReturnValue = .failure(.roomInvalid)
        rtcSession.membershipsReturnValue = .success([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")])
        return rtcSession
    }
}

@Observable @MainActor
private final class OverlayStateStub {
    var isFullScreen = true
}
