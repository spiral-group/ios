//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDK
import Observation
import SwiftUI

// AGENT-PLATFORM (Brief 0063)

struct NativeCallScreenCoordinatorParameters {
    let roomProxy: JoinedRoomProxyProtocol
    let callKitService: CallKitServiceProtocol
    /// Absent when the platform is not configured; the Agent Center then
    /// reports itself unavailable instead of offering actions that must fail.
    let agentPlatformService: AgentPlatformServiceProtocol?
    /// The session's Agents tab, which an edit made from the call shows at once (S5).
    let agentsStore: AgentsStore?
    /// AGENT-PLATFORM (1.0.5): keeps whose the agents are between calls.
    let accountSettings: AccountSettings
    /// AGENT-PLATFORM (1.0.5): the account's, which outlives the call: a removal the server never answers is sent again.
    var owedRemovals: OwedAssistantRemovals?
    let isRoomEncrypted: Bool
    let notifyRoom: Bool
    /// Answering a ring rather than joining a running call.
    let isAnswer: Bool
    let configuration: NativeCallConfiguration
    /// Slice 5 — camera authorisation is asked for here rather than deep in
    /// the media engine, where a denial is invisible to the user.
    let appMediator: AppMediatorProtocol
    /// Avatars on the call screen and in the Agent Center. Optional so
    /// previews and tests can run without a media stack.
    let mediaProvider: MediaProviderProtocol?
    /// AGENT-PLATFORM (1.0.5): opens «Devices & sessions», for a call one's own unconfirmed device didn't let go out.
    var showDevices: () -> Void = { }
}

enum NativeCallScreenCoordinatorAction {
    /// The call is finished and the screen is done with.
    case dismiss
    /// G13 — the user left the screen; the call continues behind the bar.
    case minimize
    /// G9 — the bar was tapped; the screen returns.
    case expand
    /// The assistant's "…" menu asked for its profile: the call goes to its bar and the profile opens (question 401).
    case showProfile(userID: String)
    /// AGENT-PLATFORM (1.0.5): a refused ring's person was set aside; the flow places the call again, replacing this
    /// ended screen.
    case callAgain
    /// The system PiP window took over; the overlay should minimize.
    /// There is deliberately no "stopped" counterpart — the window
    /// closing must not resurrect the screen; only an explicit restore
    /// (mapped to `.expand`) does.
    case pictureInPictureStarted
}

/// `SelfMinimizingOverlayCoordinator` (G9): the screen renders its own call
/// bar when the overlay minimizes — hiding a running call (and recording)
/// entirely is a disclosure regression.
final class NativeCallScreenCoordinator: CoordinatorProtocol, SelfMinimizingOverlayCoordinator {
    private let roomProxy: JoinedRoomProxyProtocol
    private let configuration: NativeCallConfiguration

    /// The room this call lives in. The flow coordinator needs it to tell
    /// "return to this call" apart from "replace it with a call in another
    /// room" — `ongoingCallRoomID` cannot answer that during `.connecting`,
    /// when it is not yet published (audit C6).
    var callRoomID: String {
        roomProxy.id
    }

    /// The CallKit call this screen ends: a teardown on its behalf is scoped
    /// to it, not to the room (follow-up N1).
    var callKitID: UUID? {
        viewModel?.callKitID
    }

    /// AGENT-PLATFORM (1.0.5): the alert the screen shows, as the person sees it (read and tapped by the flow's tests).
    var alertInfo: AlertInfo<NativeCallScreenAlertType>? {
        viewModel?.context.viewState.bindings.alertInfo
    }

    var hasCallEnded: Bool {
        viewModel?.hasCallEnded ?? true
    }

    /// An answer of this room returning to this screen (see the view model).
    func bind(toCallKitID callKitID: UUID) {
        viewModel?.bind(toCallKitID: callKitID)
    }

    private let viewModel: NativeCallScreenViewModelProtocol?
    private let actionsSubject: PassthroughSubject<NativeCallScreenCoordinatorAction, Never> = .init()
    private let showDevices: () -> Void
    private var cancellables = Set<AnyCancellable>()
    private var declineListenerHandle: TaskHandle?
    /// Kept so the view can be handed the renderer; the session owns the
    /// transport that draws.
    private var videoRenderer: NativeCallVideoRendering?
    /// How loud each voice is, for whatever draws one.
    private var voiceLevelReader: NativeCallVoiceLevelReading?
    /// The system PiP session for this call, built once the renderer exists.
    private(set) var pictureInPicture: NativeCallPictureInPictureController?
    /// AGENT-PLATFORM (1.0.5): told whether the call can be seen, so its camera follows. Read by tests.
    private(set) var session: NativeCallSession?
    /// AGENT-PLATFORM (1.0.5): whether this screen is full screen in front of the person; see `followVisibility`.
    private var isOverlayFullScreen: () -> Bool = { false }
    /// AGENT-PLATFORM (1.0.5): outside the app the floating window counts only while our camera can run there (the
    /// session knows); the full screen only while the app is in front.
    private let appMediator: AppMediatorProtocol
    private var isFollowingVisibility = false
    /// AGENT-PLATFORM (1.0.5): a lock pauses the camera even in the window, an unlock tries it again; gone with the
    /// call.
    private var lockObservers = Set<AnyCancellable>()
    /// The visibility last told to the session, and how many unlocks reached it; for tests.
    private(set) var toldVisibility: NativeCallVisibility?
    private(set) var toldUnlocks = 0
    /// How many times this screen asked for the floating window (a minimise, a notification's route); for tests.
    private(set) var pictureInPictureStartRequests = 0
    
    var actions: AnyPublisher<NativeCallScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    /// The call's room as the Agent Center needs it: its members, and this person's own invite and kick (ADR-0082).
    private static func agentCenterRoom(_ roomProxy: JoinedRoomProxyProtocol) -> NativeAgentCenterRoom {
        NativeAgentCenterRoom {
            let members = await roomProxy.members() ?? roomProxy.membersPublisher.value
            // One's own membership is always there: none at all is a room that couldn't be read, not an empty one.
            guard !members.isEmpty else { return nil }
            return .init(members: members.filter { $0.membership == .join || $0.membership == .invite }.map(\.userID),
                         canKick: roomProxy.infoPublisher.value.powerLevels?.canOwnUserKick() ?? false)
        } invite: { mxid in
            if case .failure(let error) = await roomProxy.invite(userID: mxid) {
                MXLog.warning("Agent center: agent invite failed: \(error)")
                return false
            }
            return true
        } kick: { mxid in
            guard case .failure(let error) = await roomProxy.kickUser(mxid, reason: nil) else { return (true, nil) }
            // No MXID in the log.
            MXLog.warning("Agent center: removing an assistant from the chat was refused: \(error)")
            // The server refuses to kick one who is already out (bug S2): Rust hears how it stands to the room.
            return await (false, roomProxy.membership(of: mxid).flatMap(SpiralAgentCenterMembership.init))
        }
    }

    init(parameters: NativeCallScreenCoordinatorParameters) {
        roomProxy = parameters.roomProxy
        configuration = parameters.configuration
        appMediator = parameters.appMediator
        showDevices = parameters.showDevices
        
        switch parameters.roomProxy.matrixRTCSession() {
        case .success(let rtcSession):
            let roomProxy = parameters.roomProxy
            // The live translation truth needs no publisher here: it rides
            // the agent's `spiral.agent.state` participant attributes
            // (ADR-0071 D8) inside the transport snapshot, identically on
            // every device. Who is an agent needs none either: the room's
            // member hints aren't read for it (defect 4, adjacent).
            let session = NativeCallSession(rtcSession: rtcSession,
                                            isRoomEncrypted: parameters.isRoomEncrypted,
                                            notifyRoom: parameters.notifyRoom,
                                            isAnswer: parameters.isAnswer,
                                            configuration: parameters.configuration,
                                            ownAgents: OwnAgentIDs.atStart(settings: parameters.accountSettings, spaces: parameters.agentsStore?.spaces)) { [appMediator = parameters.appMediator] in
                // AGENT-PLATFORM (1.0.5): a camera that fails to come back outside the app stays paused.
                appMediator.appState == .active
            }

            // AGENT-PLATFORM (1.0.5): the chats' languages and assistants are the account's.
            let myLanguageStore = NativeCallMyLanguageStore.onDevice(of: parameters.accountSettings)
            let agentCenter = NativeAgentCenterController(agentPlatformService: parameters.agentPlatformService,
                                                          agentsStore: parameters.agentsStore,
                                                          roomID: roomProxy.id,
                                                          room: Self.agentCenterRoom(roomProxy),
                                                          // ADR-0094: the catalog and the tool from the platform, the
                                                          // languages from this call's memberships.
                                                          translationPort: parameters.agentPlatformService.map {
                                                              NativeCallTranslationPort(service: $0, memberships: session, myLanguageStore: myLanguageStore)
                                                          },
                                                          owedRemovals: parameters.owedRemovals,
                                                          agentEdited: { [weak agentsStore = parameters.agentsStore] readModel in
                                                              agentsStore?.agentEdited(readModel)
                                                          })

            self.session = session
            videoRenderer = session.videoRenderer
            voiceLevelReader = session.voiceLevelReader
            pictureInPicture = NativeCallPictureInPictureController(renderer: session.videoRenderer,
                                                                    mediaProvider: parameters.mediaProvider,
                                                                    levels: session.voiceLevelReader)
            // Phase 2 — member profiles (names + avatars) for the call
            // screens. The member list is already being fetched for the
            // candidate filter above, so this publisher fills without its
            // own request.
            let memberProfiles = roomProxy.membersPublisher
                .map { members in
                    Dictionary(members.map { member in
                        (member.userID, NativeCallMemberProfile(displayName: member.disambiguatedDisplayName,
                                                                avatarURL: member.avatarURL))
                    }) { first, _ in first }
                }
                .removeDuplicates()
                .eraseToAnyPublisher()
            let roomPresentation = roomProxy.infoPublisher
                .map { info in
                    NativeCallRoomPresentation(name: info.displayName ?? "", avatar: info.avatar)
                }
                .removeDuplicates()
                .eraseToAnyPublisher()
            let roomInfo = parameters.roomProxy.infoPublisher.value
            // AGENT-PLATFORM (1.0.5, D9): this call takes away what an earlier one here left.
            let refusedCallNotification = RefusedCallNotification(userID: roomProxy.ownUserID, roomID: roomProxy.id) { [appMediator = parameters.appMediator] in appMediator.appState }
            refusedCallNotification.clear()

            viewModel = NativeCallScreenViewModel(session: session,
                                                  callKitService: parameters.callKitService,
                                                  agentCenter: agentCenter,
                                                  appMediator: parameters.appMediator,
                                                  mediaProvider: parameters.mediaProvider,
                                                  isVideoCall: parameters.configuration.media == .video,
                                                  roomID: parameters.roomProxy.id,
                                                  ownUserID: parameters.roomProxy.ownUserID,
                                                  personID: PhoneBookCallers.personCalled(roomInfo: roomInfo,
                                                                                          members: roomProxy.membersPublisher.value,
                                                                                          ownUserID: roomProxy.ownUserID),
                                                  roomName: roomInfo.displayName ?? "",
                                                  scope: parameters.configuration.scope,
                                                  roomAvatar: roomInfo.avatar,
                                                  memberProfiles: memberProfiles,
                                                  roomPresentation: roomPresentation,
                                                  myLanguageStore: myLanguageStore,
                                                  refusedCallNotification: refusedCallNotification,
                                                  // AGENT-PLATFORM (1.0.5): as a message's resolve does, in every chat.
                                                  setAsideRingRefusal: { await Self.setAside($0, in: roomProxy) })
            followParty(of: session, agentCenter: agentCenter, accountSettings: parameters.accountSettings)

        case .failure(let error):
            // Without a session there is no call to present; the flow
            // coordinator dismisses immediately instead of showing an empty
            // screen that can never connect. The CallKit session is torn
            // down too (audit W6-6-2): on the answer path it was already
            // claimed and reported, and a bare dismissal left a phantom
            // system call plus a held activation-audio claim behind.
            MXLog.error("Cannot start a native call: \(error)")
            parameters.callKitService.tearDownCallSession(forRoomID: parameters.roomProxy.id)
            viewModel = nil
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): what whom the call is with is told from (`spiral_call_party`), as it changes: who is in a chat
    /// with nobody but assistants, and the platform's list of the person's own agents, which is kept for the next call.
    private func followParty(of session: NativeCallSession, agentCenter: NativeAgentCenterController, accountSettings: AccountSettings) {
        if configuration.chat != nil {
            roomProxy.membersPublisher
                .combineLatest(roomProxy.infoPublisher)
                .map { members, info in NativeCallConfiguration.assistantChat(roomInfo: info, members: members) }
                .removeDuplicates()
                .sink { [weak session] in session?.setChat($0) }
                .store(in: &cancellables)
        }
        agentCenter.snapshotPublisher
            .compactMap { OwnAgentIDs.read(by: $0) }
            .removeDuplicates()
            .sink { [weak session] ownAgents in
                session?.setOwnAgents(ownAgents)
                OwnAgentIDs.keep(ownAgents, in: accountSettings)
            }
            .store(in: &cancellables)
    }

    /// Brief 0068 Slice 2: a parked call screen. `NavigationTabCoordinator`
    /// tears down (`stop()`s) the overlay it replaces and `start()`s the one
    /// it presents; a call that is merely parked behind another must
    /// survive the first and not re-run the second — a second `start()`
    /// would re-join the room and take a second audio claim.
    var isParked = false
    private var hasStarted = false

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        guard let viewModel else {
            actionsSubject.send(.dismiss)
            return
        }
        
        viewModel.actions
            .sink { [weak self] action in
                switch action {
                case .dismiss:
                    self?.actionsSubject.send(.dismiss)
                case .minimize:
                    self?.actionsSubject.send(.minimize)
                case .expand:
                    self?.actionsSubject.send(.expand)
                case .showProfile(let userID):
                    self?.actionsSubject.send(.showProfile(userID: userID))
                case .callAgain:
                    self?.actionsSubject.send(.callAgain)
                case .showDevices:
                    self?.showDevices()
                    self?.actionsSubject.send(.dismiss) // Last: it lets this coordinator go.
                case .didSendRingNotification(let eventID):
                    if self?.configuration.scope == .direct {
                        self?.observeDeclineEvents(rtcNotificationEventID: eventID)
                    }
                }
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (1.0.5): not through the screen, which SwiftUI doesn't update outside the app.
        viewModel.context.$viewState
            .sink { [weak pictureInPicture] in pictureInPicture?.setContent($0.windowContent, isVideoCall: $0.isVideoCall) }
            .store(in: &cancellables)
        
        pictureInPicture?.actions
            .sink { [weak self] action in
                switch action {
                case .started:
                    self?.actionsSubject.send(.pictureInPictureStarted)
                case .restoreRequested:
                    // The window's restore button means "take me back to the
                    // call" — the same request the call bar makes.
                    self?.actionsSubject.send(.expand)
                case .windowShowingChanged:
                    self?.updateVisibility()
                }
            }
            .store(in: &cancellables)
        
        viewModel.start()
    }
    
    func stop() {
        if isParked {
            // Parked, not over: the screen leaves, the call stays. Only the
            // floating window comes down — it belongs to the screen.
            pictureInPicture?.stopForFullScreenReturn()
            return
        }
        declineListenerHandle?.cancel()
        declineListenerHandle = nil
        isFollowingVisibility = false
        lockObservers.removeAll()
        // The floating window must not outlive the call it belongs to.
        pictureInPicture?.invalidate()
        viewModel?.stop()
    }
    
    /// AGENT-PLATFORM (1.0.5): `isFullScreen` says whether this screen is full screen in front of the person (the
    /// overlay is this call's, not minimised). It must read observable state: it is read again after every change to
    /// it, and with the floating window's state that is whether the call can be seen (`NativeCallVisibility`). The
    /// session pauses the camera while it can't.
    func followVisibility(isFullScreen: @escaping () -> Bool) {
        isOverlayFullScreen = isFullScreen
        isFollowingVisibility = true
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.updateVisibility() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            // A turn later: the app's lock decides on the same notification whether it stays (`isBehindAppLock`).
            .sink { [weak self] _ in Task { self?.updateVisibility() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIWindow.didBecomeVisibleNotification)
            .merge(with: NotificationCenter.default.publisher(for: UIWindow.didBecomeHiddenNotification))
            .sink { [weak self] _ in
                // Not while the app only resigned: the cover comes up then too, under Control Center, and pauses nothing.
                guard let self, isFollowingVisibility, appMediator.appState == .active,
                      toldVisibility?.isBehindAppLock != isBehindAppLock else { return }
                updateVisibility()
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
            .sink { [weak self] _ in
                guard let self, isFollowingVisibility else { return }
                session?.deviceWillLock()
                pictureInPicture?.isPhoneLocked = true
            }
            .store(in: &lockObservers)
        NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .sink { [weak self] _ in
                guard let self, isFollowingVisibility else { return }
                toldUnlocks += 1
                session?.deviceDidUnlock()
                pictureInPicture?.isPhoneLocked = false
            }
            .store(in: &lockObservers)
        observeOverlay()
    }

    private func observeOverlay() {
        guard isFollowingVisibility else { return }
        withObservationTracking {
            _ = isOverlayFullScreen()
        } onChange: { [weak self] in
            // Called before the change lands, so it is read again a turn later.
            Task { @MainActor [weak self] in self?.observeOverlay() }
        }
        updateVisibility()
    }

    /// The lock is a window that takes the main one's place (`WindowManager.switchToAlternate`), so nothing of Element's lock
    /// is changed. Unlocked, the main window is back at once and the lock's goes a moment later: it is the main one that tells.
    private var isBehindAppLock: Bool {
        appMediator.windowManager.mainWindow?.isHidden == true && appMediator.windowManager.alternateWindow?.isHidden == false
    }

    private func updateVisibility() {
        guard isFollowingVisibility else { return }
        let isAppActive = appMediator.appState == .active
        // A window that was only asked for counts inside the app alone: outside it, one that never opens would leave the camera
        // sending with nobody to see it.
        let isWindowShowing = isAppActive ? pictureInPicture?.isWindowShowing : pictureInPicture?.isActive
        let visibility = NativeCallVisibility(isFullScreen: isOverlayFullScreen(),
                                              isWindowShowing: isWindowShowing ?? false,
                                              isAppActive: isAppActive,
                                              // Outside the app the cover for the app switcher counts for nothing.
                                              isBehindAppLock: isAppActive && isBehindAppLock)
        toldVisibility = visibility
        // In front, the phone is unlocked, whether or not its unlock was heard.
        if isAppActive { pictureInPicture?.isPhoneLocked = false }
        session?.setVisibility(visibility)
        viewModel?.setIsFullScreen(visibility.isFullScreen) // AGENT-PLATFORM (1.0.5): a failed ring's alert
    }

    /// Starts system PiP on demand — the notification-navigation path and the
    /// call's own minimise (1.0.5), where the app stays foreground but the
    /// call screen has to get out of the way. For an audio call, or where the
    /// window can't open, it does nothing and the bar is the answer.
    func startPictureInPicture() {
        pictureInPictureStartRequests += 1
        pictureInPicture?.start()
    }

    /// AGENT-PLATFORM (1.0.5): what the screen would send, for the flow coordinator's tests.
    func sendForTesting(_ action: NativeCallScreenCoordinatorAction) {
        actionsSubject.send(action)
    }
    
    /// Takes the floating window down because the full screen is returning
    /// by a route that is not the window's own restore button.
    func stopPictureInPictureForFullScreenReturn() {
        pictureInPicture?.stopForFullScreenReturn()
    }
    
    /// A direct-call MSC4310 decline means the callee refused this ring. Group
    /// declines are per invitee and never terminate the conference.
    private func observeDeclineEvents(rtcNotificationEventID: String) {
        let ownUserID = roomProxy.ownUserID
        let listener: CallDeclineListener = SDKListener.onMainActor { [weak self] senderID in
            guard senderID != ownUserID else { return }
            
            MXLog.info("The callee declined the call")
            self?.viewModel?.remoteDeclined()
        }
        
        guard case let .success(handle) = roomProxy.subscribeToCallDeclineEvents(rtcNotificationEventID: rtcNotificationEventID,
                                                                                 listener: listener) else {
            MXLog.error("Unable to observe decline events for the outgoing call")
            return
        }
        
        declineListenerHandle = handle
        MXLog.info("Watching for declines of ring notification \(rtcNotificationEventID)")
    }
    
    func toPresentable() -> AnyView {
        guard let viewModel else { return AnyView(EmptyView()) }
        return AnyView(NativeCallScreen(context: viewModel.context,
                                        videoRenderer: videoRenderer,
                                        voiceLevels: voiceLevelReader,
                                        pictureInPicture: pictureInPicture))
    }
}

// AGENT-PLATFORM (1.0.5, SDK spiral.5/.6)
extension NativeCallScreenCoordinator {
    /// Sets aside the person a refused ring named, as a message's resolve does, in every chat: their unverified
    /// devices are shared with after all, or their reset identity is no longer held against them.
    static func setAside(_ refusal: NativeCallRingRefusal, in roomProxy: JoinedRoomProxyProtocol) async -> Bool {
        let result = if let devices = refusal.insecureDevices {
            await roomProxy.ignoreDeviceTrust(devices: [refusal.userID: devices])
        } else {
            await roomProxy.withdrawVerification(userIDs: [refusal.userID])
        }
        return (try? result.get()) != nil
    }
}
