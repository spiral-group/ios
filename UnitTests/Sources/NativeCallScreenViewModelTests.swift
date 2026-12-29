//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import AVFoundation
import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0063)

@MainActor
@Suite(.timeLimit(.minutes(2)))
struct NativeCallScreenViewModelTests {
    @Test
    func joiningAnEncryptedRoomRequestsEncryptedMedia() async throws {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true)

        viewModel.start()
        try await waitForJoin(on: rtcSession)

        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.encryptMedia == true)
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.notification == .ring)
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.media == .audio)
    }

    @Test
    func joiningAnUnencryptedRoomDoesNotRequestEncryptedMedia() async throws {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: false)

        viewModel.start()
        try await waitForJoin(on: rtcSession)

        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.encryptMedia == false)
    }

    @Test
    func aFailedJoinNeverAsksForTransportCredentials() async throws {
        let rtcSession = makeSession()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .failure(.roomInvalid)
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true)

        viewModel.start()
        try await waitForJoin(on: rtcSession)
        try await waitFor {
            viewModel.context.viewState.callState == .ended(status: UntranslatedL10n.screenNativeCallStatusEnded)
        }

        // Authorizing against the SFU before we hold a membership would leak a
        // participant that the other side never sees join.
        #expect(rtcSession.transportCredentialsCalled == false)
        #expect(viewModel.context.viewState.callState == .ended(status: UntranslatedL10n.screenNativeCallStatusEnded))
    }

    @Test
    func answeringAnIncomingCallDoesNotNotifyTheRoomAgain() async throws {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, notifyRoom: false)

        viewModel.start()
        try await waitForJoin(on: rtcSession)

        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.notification == nil)
    }

    @Test
    func outgoingRingNotificationIsForwarded() async throws {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true)

        var ringEventIDs: [String] = []
        let cancellable = viewModel.actions.sink { action in
            if case let .didSendRingNotification(eventID) = action {
                ringEventIDs.append(eventID)
            }
        }
        defer { cancellable.cancel() }

        viewModel.start()
        try await waitFor { !ringEventIDs.isEmpty }

        #expect(ringEventIDs == ["$ring:matrix.org"])
    }

    @Test
    func answeringAnIncomingCallDoesNotWatchForDeclines() async throws {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, notifyRoom: false)

        var ringActionCount = 0
        let cancellable = viewModel.actions.sink { action in
            if case .didSendRingNotification = action {
                ringActionCount += 1
            }
        }
        defer { cancellable.cancel() }

        viewModel.start()
        try await waitForJoin(on: rtcSession)

        #expect(ringActionCount == 0)
        #expect(!rtcSession.rtcNotificationEventIDCalled)
    }

    @Test
    func videoIntentReachesTheMatrixRTCSession() async {
        let rtcSession = makeSession()
        let session = makeNativeSession(rtcSession: rtcSession, media: .video)

        await session.start()

        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.media == .video)
    }

    @Test
    func cameraCanUpgradeAndDowngradeAnAudioCall() async throws {
        let rtcSession = makeSession()
        let transportURL = try #require(URL(string: "wss://rtc.example.org"))
        rtcSession.transportCredentialsReturnValue = .success(.init(url: transportURL,
                                                                    token: "token",
                                                                    identity: rtcSession.underlyingOwnIdentity))
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = rtcSession.underlyingOwnIdentity
        transport.remoteParticipants = []
        transport.remoteTracks = []
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }
        transport.setCameraEnabledClosure = { enabled in
            transport.underlyingIsCameraEnabled = enabled
        }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)
        let delegate = NativeCallSessionDelegateSpy()
        session.delegate = delegate

        await session.start()
        #expect(delegate.activeVideoStates.last == false)

        await session.setCameraEnabled(true)
        #expect(rtcSession.setMediaReceivedInvocations.last == .video)
        #expect(delegate.activeVideoStates.last == true)

        await session.setCameraEnabled(false)
        #expect(rtcSession.setMediaReceivedInvocations.last == .audio)
        #expect(delegate.activeVideoStates.last == false)
    }

    @Test
    func anAudioCallShowsAndHidesTheVideoStageAsVideoChanges() {
        let rtcSession = makeSession()
        let callKitService = CallKitServiceMock(.init())
        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      callKitService: callKitService)
        let session = makeNativeSession(rtcSession: rtcSession)

        #expect(!viewModel.context.viewState.isVideoCall)

        viewModel.nativeCallSession(session, didChangeActiveVideo: true, isSpeakerEnabled: true)
        #expect(viewModel.context.viewState.isVideoCall)
        #expect(viewModel.context.viewState.isSpeakerEnabled)
        #expect(callKitService.updateCallVideoStateHasVideoCallKitIDReceivedArguments?.hasVideo == true)

        viewModel.nativeCallSession(session, didChangeActiveVideo: false, isSpeakerEnabled: true)
        #expect(!viewModel.context.viewState.isVideoCall)
        #expect(callKitService.updateCallVideoStateHasVideoCallKitIDReceivedArguments?.hasVideo == false)
    }

    /// The doorbell moved off `com.spiral.session` timeline events and onto
    /// the agents' own state documents — the register LiveKit pushes to every
    /// device. The panel's controls are still REST, so the document says only
    /// WHEN to re-read.
    @Test
    func aChangedAgentDocumentReloadsTheAgentCenter() async throws {
        let agentPlatformService = AgentPlatformServiceMock()
        agentPlatformService.agentCenterAnswerToRoomIDReturnValue = PlatformAnswer(status: 200, body: #"{"items":[]}"#)
        agentPlatformService.listMyPersonalAgentsReturnValue = .success(.init(agents: [], provisioningStatus: .ready))
        let rtcSession = makeSession()
        let viewModel = NativeCallScreenViewModel(session: makeNativeSession(rtcSession: rtcSession),
                                                  callKitService: CallKitServiceMock(.init()),
                                                  agentCenter: NativeAgentCenterController(agentPlatformService: agentPlatformService,
                                                                                           roomID: "!room:matrix.org",
                                                                                           room: .none),
                                                  appMediator: AppMediatorMock(.init()),
                                                  isVideoCall: false,
                                                  roomID: "!room:matrix.org",
                                                  roomName: "Native call",
                                                  myLanguageStore: .onDevice(of: nil))
        let session = makeNativeSession(rtcSession: rtcSession)

        viewModel.nativeCallSessionDidChangeAgentState(session)

        try await waitFor { agentPlatformService.agentCenterAnswerToRoomIDCalled }
    }

    /// ONE call (the Telegram model, operator decision 2026-08-21): a
    /// call that STARTED as video opens on the video stage (the initial
    /// intent), but once every camera is dark it falls back to the avatar
    /// stage — and comes right back when any camera returns. CallKit's
    /// label follows the live truth.
    @Test
    func aVideoCallFallsBackToTheAvatarStageWhenAllCamerasAreOff() {
        let rtcSession = makeSession()
        let callKitService = CallKitServiceMock(.init())
        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      isVideoCall: true,
                                      callKitService: callKitService)
        let session = makeNativeSession(rtcSession: rtcSession)

        // The initial intent shows the video stage before media connects.
        #expect(viewModel.context.viewState.isVideoCall)

        // All cameras dark: the avatar stage, honestly.
        viewModel.nativeCallSession(session, didChangeActiveVideo: false, isSpeakerEnabled: true)
        #expect(!viewModel.context.viewState.isVideoCall)
        #expect(callKitService.updateCallVideoStateHasVideoCallKitIDReceivedArguments?.hasVideo == false)

        // A camera returns: the video stage again.
        viewModel.nativeCallSession(session, didChangeActiveVideo: true, isSpeakerEnabled: true)
        #expect(viewModel.context.viewState.isVideoCall)
        #expect(callKitService.updateCallVideoStateHasVideoCallKitIDReceivedArguments?.hasVideo == true)
    }

    /// The meta line's signal bars are the transport's live quality
    /// ladder — and the "Poor connection" note reads its low end.
    @Test
    func theConnectionQualityLadderReachesTheViewState() {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: false)
        let session = makeNativeSession(rtcSession: rtcSession)

        #expect(viewModel.context.viewState.connectionQuality == .unknown)
        #expect(!viewModel.context.viewState.isConnectionPoor)

        viewModel.nativeCallSession(session, didChangeConnectionQuality: .excellent)
        #expect(viewModel.context.viewState.connectionQuality == .excellent)
        #expect(!viewModel.context.viewState.isConnectionPoor)

        viewModel.nativeCallSession(session, didChangeConnectionQuality: .poor)
        #expect(viewModel.context.viewState.connectionQuality == .poor)
        #expect(viewModel.context.viewState.isConnectionPoor)
        #expect(viewModel.context.viewState.connectionQuality.filledBars == 1)
    }

    @Test
    func aVideoCallIsDeclaredToCallKitAsVideo() async throws {
        let rtcSession = makeSession()
        let callKitService = CallKitServiceMock(.init())
        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      isVideoCall: true,
                                      callKitService: callKitService)
        let session = makeNativeSession(rtcSession: rtcSession)

        viewModel.nativeCallSession(session, didChangeState: .connected)

        try await waitFor { callKitService.setupCallSessionRoomIDRoomDisplayNameIsVoiceCallCallKitIDUserIDPersonIDCalled }
        #expect(callKitService.setupCallSessionRoomIDRoomDisplayNameIsVoiceCallCallKitIDUserIDPersonIDReceivedArguments?.isVoiceCall == false)
        // The kind is asserted again for an answered incoming call, whose CallKit
        // metadata was guessed from the push payload.
        try await waitFor { callKitService.updateCallVideoStateHasVideoCallKitIDCalled }
        #expect(callKitService.updateCallVideoStateHasVideoCallKitIDReceivedArguments?.hasVideo == true)
    }

    @Test
    func resolvedVideoStateIsReappliedAfterCallKitSetup() async throws {
        let rtcSession = makeSession()
        let callKitService = CallKitServiceMock(.init())
        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      callKitService: callKitService)
        let session = makeNativeSession(rtcSession: rtcSession)

        // Media can settle before the async CallKit transaction creates its
        // ongoing call. The first update is allowed to be a no-op in the real
        // service; setup must apply the latest resolved state again.
        viewModel.nativeCallSession(session, didChangeActiveVideo: true, isSpeakerEnabled: true)
        viewModel.nativeCallSession(session, didChangeState: .connected)

        try await waitFor {
            callKitService.setupCallSessionRoomIDRoomDisplayNameIsVoiceCallCallKitIDUserIDPersonIDCalled
                && callKitService.updateCallVideoStateHasVideoCallKitIDReceivedInvocations.count == 2
        }
        #expect(callKitService.updateCallVideoStateHasVideoCallKitIDReceivedInvocations.last?.hasVideo == true)
    }

    @Test
    func groupCallsDoNotUseDirectCallRinging() async {
        let rtcSession = makeSession()
        let session = makeNativeSession(rtcSession: rtcSession, scope: .group)
        let delegate = NativeCallSessionDelegateSpy()
        session.delegate = delegate

        await session.start()

        #expect(!delegate.states.contains(.ringing))
    }

    @Test
    func aGroupDeclineDoesNotEndTheConference() async {
        let rtcSession = makeSession()
        let session = makeNativeSession(rtcSession: rtcSession, scope: .group)

        await session.remoteDeclined()

        #expect(!rtcSession.leaveCalled)
    }

    @Test
    func groupMembershipChangesDoNotEndTheConference() {
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()
        let session = makeNativeSession(rtcSession: rtcSession, scope: .group)
        let bob = MatrixRTCParticipant(userID: "@bob:matrix.org",
                                       deviceID: "BOB",
                                       identity: "opaque-bob-identity")

        updates.send(.participantsChanged([bob]))
        updates.send(.participantsChanged([]))
        updates.send(.participantsChanged([bob]))

        #expect(session.state == .connecting)
        #expect(!rtcSession.leaveCalled)
    }

    /// Operator report 2026-09-11: calling one's own assistant rang until
    /// the no-answer timeout although the agent had joined within seconds.
    /// A DM is a call with its other member; when that member is an agent
    /// the call is WITH the assistant — its own scope.
    @Test
    func aDMWithOnlyTheAssistantIsAnAssistantCall() {
        // Me + my assistant, flagged by the member hints.
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 2, activeAgentHintsCount: 1,
                                              otherMemberIDs: [], ownUserID: Self.me) == .assistant)
        // Me + a human.
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 2, activeAgentHintsCount: 0,
                                              otherMemberIDs: [Self.human], ownUserID: Self.me) == .direct)
        // Me + a human + the human's translating agent: the HUMAN answers,
        // whether or not the heroes leave the service member out.
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 3, activeAgentHintsCount: 1,
                                              otherMemberIDs: [Self.human], ownUserID: Self.me) == .direct)
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 3, activeAgentHintsCount: 1,
                                              otherMemberIDs: [Self.human, Self.humansAgent], ownUserID: Self.me) == .direct)
        // Not a DM at all.
        #expect(NativeCallConfiguration.scope(isDM: false, joinedMembersCount: 2, activeAgentHintsCount: 1,
                                              otherMemberIDs: [Self.assistant], ownUserID: Self.me) == .group)
        #expect(NativeCallConfiguration.scope(isDM: false, joinedMembersCount: 2, activeAgentHintsCount: 0,
                                              otherMemberIDs: [Self.assistant], ownUserID: Self.me) == .group)
        // A DM whose agent has not joined the room yet has no callee to
        // answer; it rings out as a direct call.
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 1, activeAgentHintsCount: 0,
                                              otherMemberIDs: [], ownUserID: Self.me) == .direct)
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 1, activeAgentHintsCount: 0,
                                              otherMemberIDs: [Self.assistant], ownUserID: Self.me) == .direct)
        #expect(NativeCallScope.assistant.isOneToOne && NativeCallScope.direct.isOneToOne && !NativeCallScope.group.isOneToOne)
    }

    /// Walk 2026-10-11: since backend `02043c5e` an agent alone with its
    /// owner is not a service member (so the DM is not «Empty Room»). The
    /// call routed as `.direct` — `activeService 0, serviceMembers []` — and
    /// rang out at 30 s while the agent talked. Who the other member IS
    /// decides, not the hints.
    @Test
    func aDMWithOnlyTheAssistantIsAnAssistantCallWithoutMemberHints() {
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 2, activeAgentHintsCount: 0,
                                              otherMemberIDs: [Self.assistant], ownUserID: Self.me) == .assistant)
        // A company agent is an agent too.
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 2, activeAgentHintsCount: 0,
                                              otherMemberIDs: ["@agent-acme-1:localhost"], ownUserID: Self.me) == .assistant)
        // A human in the DM, unhinted agent beside them: still the human's call.
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 3, activeAgentHintsCount: 0,
                                              otherMemberIDs: [Self.human, Self.humansAgent], ownUserID: Self.me) == .direct)
        // My assistant joined, a human only invited: someone may yet answer.
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 2, activeAgentHintsCount: 0,
                                              otherMemberIDs: [Self.assistant, Self.human], ownUserID: Self.me) == .direct)
        // Another server's `@assistant-…` is a person: agents live on ours.
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 2, activeAgentHintsCount: 0,
                                              otherMemberIDs: ["@assistant-walkb:elsewhere.org"], ownUserID: Self.me) == .direct)
        // A name that merely contains the word is not the namespace.
        #expect(NativeCallConfiguration.scope(isDM: true, joinedMembersCount: 2, activeAgentHintsCount: 0,
                                              otherMemberIDs: ["@my-assistant-bob:localhost"], ownUserID: Self.me) == .direct)
    }

    /// The same, read off the room the way the flow coordinator does —
    /// the walk's exact topology first. Members not loaded yet: the heroes.
    @Test
    func theConfigurationReadsAnAssistantCallOffTheRoom() {
        let roomInfo = Self.dm()
        roomInfo.heroes = [Self.hero(Self.assistant)]
        #expect(Self.configuration(roomInfo).scope == .assistant)

        roomInfo.heroes = []
        roomInfo.activeServiceMembersCount = 1
        roomInfo.serviceMembers = [Self.assistant]
        #expect(Self.configuration(roomInfo).scope == .assistant)

        roomInfo.heroes = [Self.hero(Self.human)]
        roomInfo.activeServiceMembersCount = 0
        roomInfo.serviceMembers = []
        #expect(Self.configuration(roomInfo).scope == .direct)
    }

    /// Defect 4, adjacent: adding an agent opens `io.element.functional_members` to default-level members. In
    /// a DM of me and a human with my assistant, the human names themself in the hints: the SDK counts 2 of 3
    /// joined as service members, which read as an assistant call. Only this server's agents count, so the human
    /// still answers it — before the members load and after.
    @Test
    func aPersonWhoNamesThemselfInTheMemberHintsStaysThePeer() {
        let roomInfo = Self.dm()
        roomInfo.joinedMembersCount = 3
        roomInfo.activeServiceMembersCount = 2
        roomInfo.serviceMembers = [Self.assistant, Self.human]
        roomInfo.heroes = [Self.hero(Self.human)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: [], ownUserID: Self.me) == 1)
        #expect(Self.configuration(roomInfo).scope == .direct)

        let members = [Self.member(Self.me), Self.member(Self.human), Self.member(Self.assistant)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members, ownUserID: Self.me) == 1)
        #expect(Self.configuration(roomInfo, members: members).scope == .direct)

        // Loaded members say who is still there: a hinted agent that left isn't counted, nor one only invited
        // (operator, 2026-11-29: only joined agents count).
        let leftAndInvited = [Self.member(Self.me), Self.member(Self.human), Self.member(Self.humansAgent),
                              Self.member(Self.assistant, membership: .leave)]
        roomInfo.serviceMembers = [Self.assistant, Self.human, Self.humansAgent]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: leftAndInvited, ownUserID: Self.me) == 1)
        let invited = [Self.member(Self.me), Self.member(Self.human), Self.member(Self.humansAgent),
                       Self.member(Self.assistant, membership: .invite)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: invited, ownUserID: Self.me) == 1)
    }

    /// Review 2026-10-11: heroes are a naming hint — the server sends them
    /// only while the room has no name or alias. A renamed assistant DM has
    /// none, and the call rang out again; its joined members still say who
    /// the call is with.
    @Test
    func aNamedAssistantDMIsAnAssistantCallByItsJoinedMembers() {
        let roomInfo = Self.dm()
        roomInfo.rawName = "My assistant"
        roomInfo.heroes = []
        #expect(Self.configuration(roomInfo, members: [Self.member(Self.me), Self.member(Self.assistant)]).scope == .assistant)

        // A human who joined decides it, whatever the heroes say.
        roomInfo.heroes = [Self.hero(Self.assistant)]
        #expect(Self.configuration(roomInfo, members: [Self.member(Self.me), Self.member(Self.human)]).scope == .direct)

        // An assistant that has only been invited is nobody to answer.
        roomInfo.heroes = []
        roomInfo.joinedMembersCount = 1
        #expect(Self.configuration(roomInfo, members: [Self.member(Self.me), Self.member(Self.assistant, membership: .invite)]).scope == .direct)
    }

    @Test
    func theCallsOtherMembersAreTheJoinedOnesOnceMembersLoad() {
        let members = [Self.member(Self.me), Self.member(Self.assistant), Self.member(Self.human, membership: .leave)]
        #expect(NativeCallConfiguration.otherMemberIDs(members: members, ownUserID: Self.me, heroIDs: [Self.human], joinedMembersCount: 2) == [Self.assistant])
        #expect(NativeCallConfiguration.otherMemberIDs(members: [], ownUserID: Self.me, heroIDs: [Self.human], joinedMembersCount: 2) == [Self.human])
        // A partial list (the store's members, before the full load) is not the room's.
        #expect(NativeCallConfiguration.otherMemberIDs(members: [Self.member(Self.me)], ownUserID: Self.me, heroIDs: [Self.human], joinedMembersCount: 2) == [Self.human])
    }

    private nonisolated static let me = "@walkb:localhost"
    private nonisolated static let assistant = "@assistant-walkb:localhost"
    private nonisolated static let human = "@walkowner:localhost"
    private nonisolated static let humansAgent = "@assistant-walkowner:localhost"

    private static func hero(_ userID: String) -> RoomHero {
        RoomHero(userId: userID, displayName: nil, avatarUrl: nil, status: nil, call: nil)
    }

    private static func member(_ userID: String, membership: MembershipState = .join) -> RoomMemberProxyMock {
        RoomMemberProxyMock(with: .init(userID: userID, membership: membership))
    }

    /// A DM of two joined members without member hints.
    private static func dm() -> RoomInfoProxyMock {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.isDirect = true
        roomInfo.isDM = true
        roomInfo.isSpace = false
        roomInfo.joinedMembersCount = 2
        roomInfo.invitedMembersCount = 0
        roomInfo.activeServiceMembersCount = 0
        roomInfo.serviceMembers = []
        roomInfo.joinRule = .invite
        return roomInfo
    }

    private static func configuration(_ roomInfo: RoomInfoProxyMock, members: [RoomMemberProxyMock] = []) -> NativeCallConfiguration {
        NativeCallConfiguration(media: .audio, roomInfo: roomInfo, members: members, ownUserID: me)
    }

    /// Whom a call set up so is with, as its screen's first frame knows it.
    private static func party(_ configuration: NativeCallConfiguration, ownAgents: SpiralOwnAgents) -> NativeCallParty {
        let rtcSession = MatrixRTCSessionMock()
        rtcSession.underlyingOwnIdentity = "\(me):DEVICE"
        rtcSession.underlyingUpdates = Empty().eraseToAnyPublisher()
        return NativeCallSession(rtcSession: rtcSession, isRoomEncrypted: false, notifyRoom: true, configuration: configuration, ownAgents: ownAgents,
                                 transport: NativeCallScreen_Previews.makePreviewTransport(), endToneDuration: .zero).party
    }

    /// ADR-0079 D3: every room is native; the room's shape only decides
    /// whether a FRESH call rings every phone or posts a silent notification.
    @Test
    func aFreshCallRingsSmallPrivateRoomsAndNotifiesTheRest() {
        #expect(NativeCallConfiguration.freshCallNotification(isDM: true, isSpace: false, isPrivate: true, joinedMembersCount: 2) == .ring)
        // A DM rings whatever else is true of it.
        #expect(NativeCallConfiguration.freshCallNotification(isDM: true, isSpace: false, isPrivate: nil, joinedMembersCount: 2) == .ring)
        #expect(NativeCallConfiguration.freshCallNotification(isDM: false, isSpace: false, isPrivate: true, joinedMembersCount: 8) == .ring)
        // Public: never ring every phone in the room.
        #expect(NativeCallConfiguration.freshCallNotification(isDM: false, isSpace: false, isPrivate: false, joinedMembersCount: 3) == .notification)
        // Unknown join rule reads as public.
        #expect(NativeCallConfiguration.freshCallNotification(isDM: false, isSpace: false, isPrivate: nil, joinedMembersCount: 3) == .notification)
        #expect(NativeCallConfiguration.freshCallNotification(isDM: false, isSpace: true, isPrivate: true, joinedMembersCount: 3) == .notification)
        #expect(NativeCallConfiguration.freshCallNotification(isDM: false, isSpace: false, isPrivate: true, joinedMembersCount: 9) == .notification)
    }

    @Test
    func aDirectTaggedRoomWithThreeMembersUsesGroupCallSemantics() {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.isDirect = true
        roomInfo.isDM = false
        roomInfo.isSpace = false
        roomInfo.joinedMembersCount = 3
        roomInfo.activeServiceMembersCount = 0
        roomInfo.serviceMembers = []
        roomInfo.joinRule = .invite

        let configuration = Self.configuration(roomInfo)
        #expect(configuration.scope == .group)
        #expect(configuration.freshCallNotification == .ring)
    }

    @Test
    func serviceMembersDoNotCountTowardTheRingLimit() {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.isDirect = false
        roomInfo.isDM = false
        roomInfo.isSpace = false
        roomInfo.joinedMembersCount = 9
        roomInfo.invitedMembersCount = 0
        roomInfo.activeServiceMembersCount = 2
        roomInfo.serviceMembers = ["@assistant-a:localhost", "@agent-acme-1:localhost"]
        roomInfo.joinRule = .invite
        let people = [Self.member(Self.me)] + (1...6).map { Self.member("@person-\($0):localhost") }
        let members = people + [Self.member("@assistant-a:localhost"), Self.member("@agent-acme-1:localhost")]

        #expect(Self.configuration(roomInfo, members: members).freshCallNotification == .ring)
        // Before the members load a group takes no hinted agent off (lane BA).
        #expect(Self.configuration(roomInfo).freshCallNotification == .notification)

        roomInfo.activeServiceMembersCount = 0
        roomInfo.serviceMembers = []
        #expect(Self.configuration(roomInfo, members: members).freshCallNotification == .notification)

        // People who name themselves in the hints still count (defect 4, adjacent).
        roomInfo.activeServiceMembersCount = 2
        roomInfo.serviceMembers = ["@bob:localhost", "@carol:localhost"]
        let withBobAndCarol = people + [Self.member("@bob:localhost"), Self.member("@carol:localhost")]
        #expect(Self.configuration(roomInfo, members: withBobAndCarol).freshCallNotification == .notification)
    }

    @Test
    func encryptedMediaRequiresAnActiveMembershipAndKey() {
        let bob = MatrixRTCParticipant(userID: "@bob:matrix.org",
                                       deviceID: "BOB",
                                       identity: "opaque-bob-identity")
        let memberships = [bob.identity: bob]

        func authorized(memberships: [String: MatrixRTCParticipant],
                        keys: Set<String>,
                        encrypted: Bool) -> Bool {
            NativeCallStateDerivation.isMediaAuthorized(identity: bob.identity,
                                                        membershipsByIdentity: memberships,
                                                        identitiesWithKeys: keys,
                                                        isRoomEncrypted: encrypted)
        }

        // No membership: never authorized, encrypted or not.
        #expect(!authorized(memberships: [:], keys: [], encrypted: false))
        #expect(!authorized(memberships: [:], keys: [bob.identity], encrypted: true))
        // Membership alone is enough in an unencrypted room.
        #expect(authorized(memberships: memberships, keys: [], encrypted: false))
        // An encrypted room additionally needs the media key to have arrived.
        #expect(!authorized(memberships: memberships, keys: [], encrypted: true))
        #expect(authorized(memberships: memberships, keys: [bob.identity], encrypted: true))
    }

    @Test
    func anUnknownTransportIdentityIsNeverAuthorized() {
        let bob = MatrixRTCParticipant(userID: "@bob:matrix.org",
                                       deviceID: "BOB",
                                       identity: "opaque-bob-identity")
        // A key can arrive for an identity that holds no membership; it must
        // never authorize media on its own.
        let unknownIdentity = "unknown-livekit-identity"
        for encrypted in [false, true] {
            #expect(!NativeCallStateDerivation.isMediaAuthorized(identity: unknownIdentity,
                                                                 membershipsByIdentity: [bob.identity: bob],
                                                                 identitiesWithKeys: [unknownIdentity],
                                                                 isRoomEncrypted: encrypted))
        }
    }

    @Test
    func stoppingLeavesTheMatrixSession() async throws {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true)

        viewModel.start()
        try await waitForJoin(on: rtcSession)

        viewModel.stop()
        try await waitFor { rtcSession.leaveCalled }

        #expect(rtcSession.leaveCalled)
    }

    @Test
    func hangingUpDismissesTheScreen() {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true)

        var actions: [NativeCallScreenViewModelAction] = []
        let cancellable = viewModel.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }

        viewModel.context.send(viewAction: .hangUp)

        #expect(actions.count == 1)
    }

    @Test
    func outgoingCallRingsBeforeTheTransportConnects() async {
        let rtcSession = makeSession()
        let session = makeNativeSession(rtcSession: rtcSession)
        let delegate = NativeCallSessionDelegateSpy()
        session.delegate = delegate

        await session.start()

        // Transport authorization fails in this environment, so the call ends —
        // but it must have rung first. Entering `ringing` only after the
        // transport connected left a window where a fast callee (the voice
        // agent answers in ~2s) joined while the state was still `connecting`,
        // so the answer callback found no `ringing` to promote and the call
        // rang at a peer who was already listening.
        let ringingIndex = delegate.states.firstIndex(of: .ringing)
        let endedIndex = delegate.states.firstIndex {
            if case .ended = $0 { true } else { false }
        }

        #expect(ringingIndex != nil)
        #expect(endedIndex != nil)

        if let ringingIndex, let endedIndex {
            #expect(ringingIndex < endedIndex)
        }
    }

    @Test
    func answeringAnIncomingCallNeverRings() async {
        let rtcSession = makeSession()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: true,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .direct), endToneDuration: .zero)
        let delegate = NativeCallSessionDelegateSpy()
        session.delegate = delegate

        await session.start()

        #expect(!delegate.states.contains(.ringing))
    }

    @Test
    func losingTheConnectionShowsTheOutcomeBeforeDismissing() async throws {
        let rtcSession = makeSession()
        let clock = CallTestClock()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, clock: clock.callClock)

        var actions: [NativeCallScreenViewModelAction] = []
        let cancellable = viewModel.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }

        viewModel.nativeCallSession(makeNativeSession(rtcSession: rtcSession),
                                    didChangeState: .ended(reason: .connectionLost))

        #expect(viewModel.context.viewState.callState == .ended(status: UntranslatedL10n.screenNativeCallStatusConnectionLost))
        // The status stays visible before the screen goes away.
        clock.advance(by: .milliseconds(1400))
        try await Task.sleep(for: .milliseconds(50))
        #expect(actions.isEmpty)
        clock.advance(by: .milliseconds(100))
        try await waitFor(attempts: 400) { !actions.isEmpty }
    }

    @Test
    func systemHangUpDismissesTheScreen() {
        let service = CallKitServiceMock(.init())
        let serviceActions = PassthroughSubject<CallKitServiceAction, Never>()
        service.actions = serviceActions.eraseToAnyPublisher()
        let viewModel = makeViewModel(rtcSession: makeSession(), isRoomEncrypted: true, callKitService: service)

        var actions: [NativeCallScreenViewModelAction] = []
        let cancellable = viewModel.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }

        serviceActions.send(.endCall(roomID: "!room:matrix.org"))

        #expect(actions.count == 1)
    }

    @Test
    func theParticipantSnapshotIsMembershipDrivenWithRolesAndMediaState() {
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: true,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group), endToneDuration: .zero)

        let bob = MatrixRTCParticipant(userID: "@bob:matrix.org",
                                       deviceID: "BOB",
                                       identity: "bob-identity")
        let agent = MatrixRTCParticipant(userID: "@agent-acme-1:matrix.org",
                                         deviceID: "AGENT",
                                         identity: "agent-identity")
        updates.send(.participantsChanged([bob, agent]))

        // A published membership is enough to appear in the snapshot — before
        // any transport exists the participant renders as connecting.
        let remotes = session.participants.filter { !$0.isLocal }
        #expect(remotes.count == 2)
        #expect(remotes.allSatisfy { $0.mediaState == .connecting })
        #expect(remotes.first { $0.userID == "@agent-acme-1:matrix.org" }?.role == .agent)
        #expect(remotes.first { $0.userID == "@bob:matrix.org" }?.role == .human)
        #expect(session.participants.first?.isLocal == true)
        #expect(session.participants.first?.role == .human)

        // A media key alone doesn't connect anyone: without a transport the
        // participant stays in the connecting state.
        updates.send(.encryptionKeyReceived(.init(participantIdentity: "bob-identity",
                                                  index: 0,
                                                  key: Data(repeating: 1, count: 32))))
        #expect(session.participants.first { $0.userID == "@bob:matrix.org" }?.mediaState == .connecting)

        // Leaving removes the membership and with it the snapshot entry.
        updates.send(.participantsChanged([agent]))
        #expect(session.participants.filter { !$0.isLocal }.map(\.userID) == ["@agent-acme-1:matrix.org"])
    }

    /// Bug S2: the SDK takes a kicked assistant's membership out, while its runtime is still on the SFU. The
    /// assistant leaves the roster at once, and its lingering agent kind does not bring it back.
    @Test
    func aKickedAssistantLeavesTheRosterThoughItsMediaLingers() {
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.remoteParticipants = [.init(identity: "@bob:matrix.org:BOB", isSpeaking: false, isAudioEnabled: true),
                                        .init(identity: "@assistant-b:matrix.org:AGENT", isSpeaking: true, isAudioEnabled: true, isAgent: true)]
        transport.remoteTracks = []
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)
        defer { withExtendedLifetime(session) { } }
        let bob = MatrixRTCParticipant(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")
        let assistant = MatrixRTCParticipant(userID: "@assistant-b:matrix.org", deviceID: "AGENT", identity: "@assistant-b:matrix.org:AGENT")

        updates.send(.participantsChanged([bob, assistant]))
        #expect(session.participants.filter { !$0.isLocal }.map(\.userID) == ["@assistant-b:matrix.org", "@bob:matrix.org"])

        updates.send(.participantsChanged([bob]))
        #expect(session.participants.filter { !$0.isLocal }.map(\.userID) == ["@bob:matrix.org"])

        // Added back: its membership returns and it is in the call again.
        updates.send(.participantsChanged([bob, assistant]))
        #expect(session.participants.filter { !$0.isLocal }.map(\.userID) == ["@assistant-b:matrix.org", "@bob:matrix.org"])
    }

    @Test
    func ourRotatedKeyMovesTheSendersToItsIndexAfterInstallingIt() {
        // Device day run 4 (2026-09-12): a rotation announced at a NEW ring
        // index is gapless only if the senders follow it — and only after the
        // key sits in that slot, or frames get tagged with an empty one.
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.remoteParticipants = []
        transport.remoteTracks = []
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        var order = [String]()
        transport.setEncryptionKeyIndexIdentityClosure = { _, index, identity in order.append("key \(identity) @\(index)") }
        transport.setSenderKeyIndexClosure = { index in order.append("senders @\(index)") }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: true,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)
        defer { withExtendedLifetime(session) { } }

        updates.send(.ownEncryptionKeyChanged(.init(participantIdentity: "@alice:matrix.org:DEVICE", index: 3, key: Data(repeating: 7, count: 32))))
        #expect(order == ["key @alice:matrix.org:DEVICE @3", "senders @3"])

        // A peer's key never moves OUR senders.
        updates.send(.encryptionKeyReceived(.init(participantIdentity: "bob-identity",
                                                  index: 5,
                                                  key: Data(repeating: 1, count: 32))))
        #expect(order == ["key @alice:matrix.org:DEVICE @3", "senders @3", "key bob-identity @5"])
    }

    @Test
    func anAgentAttachedMidCallIsBadgedAsAnAgentByItsID() {
        // Brief 0064 defect: the roster used the creation-time member-hints
        // snapshot, so an agent added via the Agent Center mid-call rendered
        // as a human. One of this server's agents is an agent by its ID alone
        // (the call no longer reads the hints, defect 4), so it is badged the
        // moment its membership lands, and another server's look-alike isn't.
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()
        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group), endToneDuration: .zero)

        let bob = MatrixRTCParticipant(userID: "@bob:matrix.org", deviceID: "BOB", identity: "bob-identity")
        updates.send(.participantsChanged([bob]))
        #expect(session.participants.first { $0.userID == "@bob:matrix.org" }?.role == .human)

        let agent = MatrixRTCParticipant(userID: "@assistant-bob:matrix.org",
                                         deviceID: "AGENT",
                                         identity: "agent-identity")
        let stranger = MatrixRTCParticipant(userID: "@assistant-bob:elsewhere.org",
                                            deviceID: "AGENT",
                                            identity: "stranger-identity")
        updates.send(.participantsChanged([bob, agent, stranger]))
        #expect(session.participants.first { $0.userID == "@assistant-bob:matrix.org" }?.role == .agent)
        #expect(session.participants.first { $0.userID == "@assistant-bob:elsewhere.org" }?.role == .human)
    }

    @Test
    func aRemoteMuteReachesTheRosterOnItsOwnEvent() {
        // Operator defect: muting on one device did not update the other
        // until the WATCHER toggled their own microphone. A mute publishes
        // no track and starts no speech, so it only reaches the roster if
        // its own transport event re-reads the snapshot (LiveKit's
        // `didUpdateIsMuted`, which the transport had no hook for).
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()

        let transportEvents = PassthroughSubject<NativeCallTransportEvent, Never>()
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = transportEvents.eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.remoteParticipants = [.init(identity: "@bob:matrix.org:BOB", isSpeaking: false, isAudioEnabled: true)]
        transport.remoteTracks = []
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)

        updates.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")]))
        #expect(session.participants.first { $0.userID == "@bob:matrix.org" }?.isAudioEnabled == true)

        // Bob mutes. The ONLY thing that happens is the mute event.
        transport.remoteParticipants = [.init(identity: "@bob:matrix.org:BOB", isSpeaking: false, isAudioEnabled: false)]
        transportEvents.send(.participantsUpdated)
        #expect(session.participants.first { $0.userID == "@bob:matrix.org" }?.isAudioEnabled == false)

        // And back — no local action in between.
        transport.remoteParticipants = [.init(identity: "@bob:matrix.org:BOB", isSpeaking: false, isAudioEnabled: true)]
        transportEvents.send(.participantsUpdated)
        #expect(session.participants.first { $0.userID == "@bob:matrix.org" }?.isAudioEnabled == true)
    }

    @Test
    func theListeningPickerDisappearsWhenTheDepartingAgentTakesItsTranslations() {
        // Brief 0063 Slice 4 defect: the produced-language union only
        // recomputed on subscribe/update events, so removing the agent
        // left a dead listening picker on screen.
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()

        let transportEvents = PassthroughSubject<NativeCallTransportEvent, Never>()
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = transportEvents.eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        // ADR-0094 A.6: the lane is heard because the agent's own document lists it.
        let document = #"{"v":6,"agent":true,"lifecycle":"live","functions":[{"kind":"translation","active":true,"for_language":"en","style":"simultaneous","lanes":[{"speaker":"@bob:matrix.org","input":"voice","language":"en"}]}]}"#
        transport.remoteParticipants = [.init(identity: "agent-identity",
                                              isSpeaking: false,
                                              isAudioEnabled: true,
                                              attributes: [spiralAgentStateAttribute(): document])]
        transport.remoteTracks = [.init(identity: "agent-identity",
                                        name: "lt:en:@bob:matrix.org",
                                        isSubscribed: true)]
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)

        transportEvents.send(.participantsUpdated)
        #expect(session.listening.producedLanguages == ["en"])

        // The agent leaves: its publications vanish from the snapshot and
        // the disconnect event must recompute the union.
        transport.remoteParticipants = []
        transport.remoteTracks = []
        transportEvents.send(.participantDidDisconnect)
        #expect(session.listening.producedLanguages.isEmpty)
    }

    /// Brief 0066 rev. 2 — the DOCUMENT is the ducking order. With no lane
    /// published at all, a Live agent covering Bob marks him translated in
    /// the roster and sends the transport a duck for every device of his,
    /// synchronously; the listener's switch to the original voices lifts
    /// it the same way. The eyes and the ears agree, from the first word.
    @Test
    func aCoveringDocumentDucksTheSpeakerBeforeAnyLaneExists() {
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()

        let transportEvents = PassthroughSubject<NativeCallTransportEvent, Never>()
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = transportEvents.eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        let lane = #"{"speaker":"@bob:matrix.org","input":"voice","language":"en"}"#
        let document = #"{"v":6,"agent":true,"lifecycle":"live","functions":[{"kind":"translation","active":true,"for_language":"en","style":"simultaneous","lanes":[\#(lane)]}]}"#
        transport.remoteParticipants = [.init(identity: "@bob:matrix.org:BOB", isSpeaking: false, isAudioEnabled: true),
                                        .init(identity: "@agent:matrix.org:AGENT", isSpeaking: false, isAudioEnabled: true,
                                              attributes: [spiralAgentStateAttribute(): document])]
        transport.remoteTracks = [.init(identity: "@bob:matrix.org:BOB", name: "", isSubscribed: true, trackID: "TR_bob")]
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }
        transport.setTrackGainsClosure = { _ in }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)
        session.setListeningChoice(.language("en"))

        let bob = MatrixRTCParticipant(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")
        let agent = MatrixRTCParticipant(userID: "@agent:matrix.org", deviceID: "AGENT", identity: "@agent:matrix.org:AGENT")
        updates.send(.participantsChanged([bob, agent]))
        transportEvents.send(.participantsUpdated)

        #expect(session.listening.channel == "en")
        #expect(session.listening.covered == ["@bob:matrix.org": "en"])
        #expect(session.participants.first { $0.userID == "@bob:matrix.org" }?.isTranslated == true)
        #expect(session.participants.first { $0.userID == "@agent:matrix.org" }?.isTranslated == false)
        #expect(transport.setTrackGainsReceivedGains == ["TR_bob": 0.15])

        // Original voices: nobody is translated or ducked any more.
        session.setListeningChoice(.original)
        #expect(session.listening.channel == nil)
        #expect(session.participants.allSatisfy { !$0.isTranslated })
        #expect(transport.setTrackGainsReceivedGains == ["TR_bob": 1])
    }

    @Test
    func theAgentStateDocumentIsTheLiveTranslationTruthPerAgent() {
        // Operator reports, both directions. (1) Disabling translation left
        // the picker/header ON because stale `lt:` publications outlive the
        // disable — the agent's `spiral.agent.state` document must win for
        // participants that publish one. (2) The controls API is
        // owner-gated, so a NON-OWNER has no REST truth at all; the state
        // document rides LiveKit attributes identically on every device.
        // (3) Pre-merge review: a participant without one is no truth at
        // all — a track name anyone can publish proves nothing.
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()

        let transportEvents = PassthroughSubject<NativeCallTransportEvent, Never>()
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = transportEvents.eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.remoteParticipants = [.init(identity: "@agent:matrix.org:DEVICE", isSpeaking: false, isAudioEnabled: true),
                                        .init(identity: "@other-agent:matrix.org:DEVICE", isSpeaking: false, isAudioEnabled: true)]
        transport.remoteTracks = [.init(identity: "@agent:matrix.org:DEVICE",
                                        name: "lt:en:@bob:matrix.org",
                                        isSubscribed: true)]
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)

        func agentDocument(languages: [String]?) -> [String: String] {
            guard let languages else { return [:] }
            let targets = languages.map { "\"\($0)\"" }.joined(separator: ",")
            let lanes = languages.map { #"{"speaker":"@bob:matrix.org","input":"voice","language":"\#($0)"}"# }.joined(separator: ",")
            let functions = languages.isEmpty
                ? "[]"
                : #"[{"kind":"translation","active":true,"pocket":[\#(targets)],"style":"consecutive","lanes":[\#(lanes)]}]"#
            return [spiralAgentStateAttribute(): #"{"v":6,"agent":true,"lifecycle":"live","functions":\#(functions)}"#]
        }
        func setAgentAttributes(_ agent: [String: String], other: [String: String] = [:]) {
            transport.remoteParticipants = [.init(identity: "@agent:matrix.org:DEVICE", isSpeaking: false, isAudioEnabled: true, attributes: agent),
                                            .init(identity: "@other-agent:matrix.org:DEVICE", isSpeaking: false, isAudioEnabled: true, attributes: other)]
            transportEvents.send(.participantsUpdated)
        }

        // No state document: the English track alone produces nothing.
        transportEvents.send(.participantsUpdated)
        #expect(session.listening.producedLanguages.isEmpty)

        // The document says translation is OFF: the picker empties even
        // though the stale publication is still on the SFU.
        setAgentAttributes(agentDocument(languages: []))
        #expect(session.listening.producedLanguages.isEmpty)

        // The document says Ukrainian: it wins over the English-only track
        // snapshot for the agent that published it.
        setAgentAttributes(agentDocument(languages: ["uk"]))
        #expect(session.listening.producedLanguages == ["uk"])

        // Two agents, one document: only the documented agent contributes.
        setAgentAttributes([:], other: agentDocument(languages: ["uk"]))
        #expect(session.listening.producedLanguages == ["uk"])

        // Malformed document: no truth, nothing produced.
        setAgentAttributes([spiralAgentStateAttribute(): "not json"])
        #expect(session.listening.producedLanguages.isEmpty)
    }

    @Test
    func aTransportPeerWaitsForKeysUntilTheirMediaKeyArrives() {
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()

        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.remoteParticipants = [.init(identity: "bob-identity",
                                              isSpeaking: false,
                                              isAudioEnabled: true)]
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: true,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)

        let bob = MatrixRTCParticipant(userID: "@bob:matrix.org",
                                       deviceID: "BOB",
                                       identity: "bob-identity")
        updates.send(.participantsChanged([bob]))

        // The transport is up but the room is encrypted and no key arrived:
        // nothing bob sends can be decrypted yet.
        #expect(session.participants.first { !$0.isLocal }?.mediaState == .waitingForKeys)

        updates.send(.encryptionKeyReceived(.init(participantIdentity: "bob-identity",
                                                  index: 0,
                                                  key: Data(repeating: 1, count: 32))))

        #expect(session.participants.first { !$0.isLocal }?.mediaState == .connected)
        #expect(transport.setEncryptionKeyIndexIdentityCalled)
    }

    @Test
    func recordingIsDictaphoneNotAToggle() {
        // Live: armed and not stopped.
        let live = SpiralAgentCenterArtifact(isEnabled: true, isStopped: false, revision: 1, delivery: .pending)
        #expect(live.isLive)
        // Stopped keeps `isEnabled` true on purpose — the captured part still
        // gets published. A toggle bound to `isEnabled` can never turn off;
        // `isLive` is what the UI must render and act on.
        let stopped = SpiralAgentCenterArtifact(isEnabled: true, isStopped: true, revision: 2, delivery: .pending)
        #expect(!stopped.isLive)
        #expect(stopped.isEnabled)
        let off = SpiralAgentCenterArtifact(isEnabled: false, isStopped: false, revision: 0, delivery: .notArmed)
        #expect(!off.isLive)
    }

    // MARK: - Phase 2 (G3): member profile names

    /// Matrix profile names feed the Agent Center's foreign rows; a member
    /// list update lands in the view state without any REST involvement.
    @Test
    func memberProfilesReachTheViewState() async throws {
        let profiles = CurrentValueSubject<[String: NativeCallMemberProfile], Never>([:])
        let viewModel = makeViewModel(rtcSession: makeSession(),
                                      isRoomEncrypted: true,
                                      memberProfiles: profiles.eraseToAnyPublisher())

        profiles.send(["@assistant-marta:spiral.md": .init(displayName: "Marta's Assistant")])

        try await waitFor {
            viewModel.context.viewState.memberProfiles["@assistant-marta:spiral.md"]?.displayName == "Marta's Assistant"
        }
    }

    @Test
    func roomNameAndAvatarStayLiveDuringTheCall() async throws {
        let initialAvatar = RoomAvatar.room(id: "!room:matrix.org", name: "Before", avatarURL: nil)
        let updatedAvatar = RoomAvatar.room(id: "!room:matrix.org", name: "After", avatarURL: .mockMXCAvatar)
        let presentation = CurrentValueSubject<NativeCallRoomPresentation, Never>(.init(name: "Before", avatar: initialAvatar))
        let viewModel = makeViewModel(rtcSession: makeSession(),
                                      isRoomEncrypted: true,
                                      roomPresentation: presentation.eraseToAnyPublisher())

        presentation.send(.init(name: "After", avatar: updatedAvatar))

        try await waitFor {
            viewModel.context.viewState.roomName == "After"
                && viewModel.context.viewState.roomAvatar == updatedAvatar
        }
    }

    // MARK: - Helpers

    private func makeSession() -> MatrixRTCSessionMock {
        let rtcSession = MatrixRTCSessionMock()
        rtcSession.underlyingOwnIdentity = "@alice:matrix.org:DEVICE"
        rtcSession.underlyingUpdates = Empty().eraseToAnyPublisher()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .success(())
        rtcSession.setMediaReturnValue = .success(())
        rtcSession.rtcNotificationEventIDReturnValue = "$ring:matrix.org"
        // Transport authorization is expected to fail in the test environment;
        // what matters here is whether it is attempted at all.
        rtcSession.transportCredentialsReturnValue = .failure(.roomInvalid)
        rtcSession.leaveReturnValue = .success(())
        rtcSession.membershipsReturnValue = .success([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")])
        return rtcSession
    }

    private func makeNativeSession(rtcSession: MatrixRTCSessionMock,
                                   isRoomEncrypted: Bool = true,
                                   media: NativeCallMedia = .audio,
                                   scope: NativeCallScope = .direct) -> NativeCallSession {
        NativeCallSession(rtcSession: rtcSession,
                          isRoomEncrypted: isRoomEncrypted,
                          notifyRoom: true,
                          configuration: .init(media: media, scope: scope), endToneDuration: .zero)
    }

    /// A transport that connects, publishes and reports nothing of its own —
    /// the neutral background the microphone and teardown tests act against.
    private func makeTransportMock() -> NativeCallTransportMock {
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.remoteParticipants = []
        transport.remoteTracks = []
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }
        return transport
    }

    /// Start and teardown bounds small enough for a test to wait them out — the
    /// shipped ones are seconds, sized for a slow network rather than a wedge.
    private func makeBoundedSession(rtcSession: MatrixRTCSessionMock,
                                    transport: NativeCallTransportProtocol,
                                    notifyRoom: Bool = false,
                                    isAnswer: Bool = false) -> NativeCallSession {
        NativeCallSession(rtcSession: rtcSession,
                          isRoomEncrypted: false,
                          notifyRoom: notifyRoom,
                          isAnswer: isAnswer,
                          configuration: .init(media: .audio, scope: .direct),
                          transport: transport,
                          joinCeiling: .milliseconds(50),
                          startReadTimeout: .milliseconds(50),
                          credentialsTimeout: .milliseconds(50),
                          transportConnectTimeout: .milliseconds(50),
                          mediaPublishTimeout: .milliseconds(50),
                          leaveTimeout: .milliseconds(50),
                          transportDisconnectTimeout: .milliseconds(50), endToneDuration: .zero)
    }

    private func makeViewModel(rtcSession: MatrixRTCSessionMock,
                               isRoomEncrypted: Bool,
                               notifyRoom: Bool = true,
                               isVideoCall: Bool = false,
                               callKitService: CallKitServiceProtocol = CallKitServiceMock(.init()),
                               transport: NativeCallTransportProtocol? = nil,
                               appMediator: AppMediatorProtocol = AppMediatorMock(.init()),
                               haptics: NativeCallHaptics = .none,
                               memberProfiles: AnyPublisher<[String: NativeCallMemberProfile], Never> = Empty().eraseToAnyPublisher(),
                               roomPresentation: AnyPublisher<NativeCallRoomPresentation, Never> = Empty().eraseToAnyPublisher(),
                               scope: NativeCallScope = .direct,
                               ownUserID: String? = nil,
                               refusedCallNotification: RefusedCallNotification? = nil,
                               clock: SpiralCallClock = .real,
                               setAsideRingRefusal: @escaping (NativeCallRingRefusal) async -> Bool = { _ in false }) -> NativeCallScreenViewModel {
        NativeCallScreenViewModel(session: NativeCallSession(rtcSession: rtcSession,
                                                             isRoomEncrypted: isRoomEncrypted,
                                                             notifyRoom: notifyRoom,
                                                             configuration: .init(media: isVideoCall ? .video : .audio, scope: scope),
                                                             transport: transport, endToneDuration: .zero),
                                  callKitService: callKitService,
                                  agentCenter: NativeAgentCenterController(agentPlatformService: nil,
                                                                           roomID: "!room:matrix.org",
                                                                           room: .none),
                                  appMediator: appMediator,
                                  haptics: haptics, clock: clock,
                                  isVideoCall: isVideoCall,
                                  roomID: "!room:matrix.org", ownUserID: ownUserID,
                                  roomName: "Native call",
                                  scope: scope,
                                  memberProfiles: memberProfiles,
                                  roomPresentation: roomPresentation,
                                  myLanguageStore: .onDevice(of: nil),
                                  refusedCallNotification: refusedCallNotification,
                                  setAsideRingRefusal: setAsideRingRefusal)
    }

    /// A transport that refuses a subscription walk must be walked again:
    /// recording the plan as applied over a failed UNsubscribe keeps
    /// playing media the policy revoked (fail-closed needs the retry).
    @Test
    func aFailedSubscriptionWalkIsRetriedUntilTheTransportAccepts() async throws {
        let rtcSession = makeSession()
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()

        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.remoteParticipants = [.init(identity: "@bob:matrix.org:BOB", isSpeaking: false, isAudioEnabled: true)]
        transport.remoteTracks = []
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }
        // The FIRST walk fails, every later one succeeds.
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { [weak transport] _, _, _ in
            await MainActor.run { (transport?.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedCallsCount ?? 0) > 1 }
        }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)

        updates.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")]))

        try await waitFor(attempts: 400) { transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedCallsCount >= 2 }
        // Brief 0066: the track gains ride EVERY walk, the refused one
        // included — gating it on `applied` held a covered microphone at
        // unity under a speaking lane for the whole backoff.
        #expect(transport.setTrackGainsCallsCount >= 2)
        withExtendedLifetime(session) { }
    }

    private func waitForJoin(on rtcSession: MatrixRTCSessionMock) async throws {
        try await waitFor { rtcSession.joinEncryptMediaNotificationMediaLanguageCalled }
    }

    private func waitFor(attempts: Int = 200, _ condition: @escaping () -> Bool) async throws {
        for _ in 0..<attempts {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }

        Issue.record("Timed out waiting for the expected state")
    }
}

// MARK: - Who is on the 1:1 stage (decision 342)

extension NativeCallScreenViewModelTests {
    private enum Peer {
        case gone, connected, cameraOn, picture, droppedTrack
        case mediaLost(NativeCallParticipant.MediaState)
    }

    /// Long enough never to pass inside a test.
    private static let neverSettles = Duration.seconds(60)

    /// The answered video call: the peer's microphone lands before their camera, and their track after it.
    @Test
    func anAnsweredVideoCallGoesStraightFromOurCameraToThePeer() {
        let viewModel = makeStageViewModel(peerSettleDuration: Self.neverSettles)

        let stages = send([.gone, .mediaLost(.waitingForKeys), .connected, .cameraOn, .picture], to: viewModel)

        #expect(stages == ["own", "picture"])
    }

    @Test
    func aPeerWhoseCameraStaysOffFillsTheStageOnceSettled() async throws {
        let viewModel = makeStageViewModel(peerSettleDuration: .milliseconds(10))

        #expect(send([.gone, .connected], to: viewModel) == ["own"])
        try await waitForPeerToSettle(viewModel)

        #expect(stage(of: viewModel) == "portrait")
    }

    @Test
    func aCameraComingOnStopsTheWaitForThePortrait() async throws {
        let viewModel = makeStageViewModel(peerSettleDuration: .milliseconds(10))

        _ = send([.connected, .cameraOn], to: viewModel)
        try await Task.sleep(for: .milliseconds(100))

        #expect(stage(of: viewModel) == "own")
    }

    /// The first camera-on in a call: the portrait stays until the track renders.
    @Test
    func aCameraComingOnGoesStraightFromThePortraitToThePicture() async throws {
        let viewModel = makeStageViewModel(peerSettleDuration: .milliseconds(10))
        _ = send([.connected], to: viewModel)
        try await waitForPeerToSettle(viewModel)

        let stages = send([.cameraOn, .picture], to: viewModel)

        #expect(stages == ["portrait", "picture"])
    }

    @Test
    func aCameraGoingOffGoesStraightFromThePictureToThePortrait() {
        let viewModel = makeStageViewModel(peerSettleDuration: Self.neverSettles)

        let stages = send([.picture, .connected], to: viewModel)

        #expect(stages == ["picture", "portrait"])
    }

    @Test(arguments: [NativeCallParticipant.MediaState.connecting, .waitingForKeys])
    func thePortraitStaysThroughABlipInThePeersMedia(mediaState: NativeCallParticipant.MediaState) async throws {
        let viewModel = makeStageViewModel(peerSettleDuration: .milliseconds(10))
        _ = send([.connected], to: viewModel)
        try await waitForPeerToSettle(viewModel)

        let stages = send([.mediaLost(mediaState)], to: viewModel)
        #expect(stages == ["portrait"])

        let peer = viewModel.context.viewState.videoStage.large
        #expect(peer?.stageFacts.state == UntranslatedL10n.screenNativeCallParticipantReconnecting)
    }

    @Test
    func theStageGoesBackToOurCameraWhenThePeerLeaves() {
        let viewModel = makeStageViewModel(peerSettleDuration: Self.neverSettles)

        let stages = send([.picture, .gone, .connected], to: viewModel)

        #expect(stages == ["picture", "own"])
    }

    /// Decision 341 and question 383: a tap on the corner tile swaps the pictures, a second tap swaps them back, and the
    /// camera flips only from its own control.
    @Test
    func aTapOnTheCornerTileSwapsThePicturesAndBack() {
        let viewModel = makeStageViewModel(peerSettleDuration: Self.neverSettles)
        #expect(!viewModel.context.isSelfVideoLarge)

        viewModel.context.send(viewAction: .swapVideos)
        #expect(viewModel.context.isSelfVideoLarge, "our picture is large")

        viewModel.context.send(viewAction: .swapVideos)
        #expect(!viewModel.context.isSelfVideoLarge, "and back")
    }

    /// A person joining the call with one's assistant ends the page, and a swap made on it, camera or not.
    @Test
    func aPersonJoiningTheAssistantsCallEndsTheSwap() {
        let viewModel = makeStageViewModel(peerSettleDuration: Self.neverSettles, scope: .assistant)
        let session = makeNativeSession(rtcSession: makeSession(), scope: .assistant)
        let me = NativeCallParticipant(id: "@alice:matrix.org:ALICE", userID: "@alice:matrix.org", role: .human,
                                       mediaState: .connected, isSpeaking: false, isAudioEnabled: true, isLocal: true)
        let assistant = NativeCallParticipant(id: "@assistant-alice:matrix.org:A", userID: "@assistant-alice:matrix.org", role: .agent,
                                              mediaState: .connected, isSpeaking: false, isAudioEnabled: true, isLocal: false)
        let bob = NativeCallParticipant(id: "@bob:matrix.org:BOB", userID: "@bob:matrix.org", role: .human,
                                        mediaState: .connected, isSpeaking: false, isAudioEnabled: true, isLocal: false)

        viewModel.nativeCallSession(session, didChangeParticipants: [me, assistant])
        viewModel.context.send(viewAction: .swapVideos)
        #expect(viewModel.context.isSelfVideoLarge)

        viewModel.nativeCallSession(session, didChangeParticipants: [me, assistant, bob])
        #expect(!viewModel.context.isSelfVideoLarge, "the page ended with bob's arrival, camera off")
    }

    /// A group's stage starts on the first person and turns to someone else only once they have held the floor for a
    /// sustained turn, re-checked by the view model on its own (question 383).
    @Test
    func aGroupsStageTurnsToASustainedSpeaker() async throws {
        let viewModel = makeStageViewModel(peerSettleDuration: Self.neverSettles, scope: .group)
        let session = makeNativeSession(rtcSession: makeSession(), scope: .group)
        func person(_ name: String, isLocal: Bool = false, isSpeaking: Bool = false) -> NativeCallParticipant {
            NativeCallParticipant(id: "@\(name):matrix.org:\(name.uppercased())", userID: "@\(name):matrix.org", role: .human,
                                  mediaState: .connected, isSpeaking: isSpeaking, isAudioEnabled: true, isLocal: isLocal)
        }

        viewModel.nativeCallSession(session, didChangeParticipants: [person("alice", isLocal: true), person("bob"), person("carol")])
        #expect(viewModel.context.viewState.groupFocusUserID == "@bob:matrix.org", "the first remote person before anyone speaks")

        viewModel.nativeCallSession(session, didChangeParticipants: [person("alice", isLocal: true), person("bob"), person("carol", isSpeaking: true)])
        #expect(viewModel.context.viewState.groupFocusUserID == "@bob:matrix.org", "a sound is not yet a turn")

        let deadline = ContinuousClock.now + .seconds(3)
        while viewModel.context.viewState.groupFocusUserID != "@carol:matrix.org", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(viewModel.context.viewState.groupFocusUserID == "@carol:matrix.org", "a sustained turn moves the stage without a new update")
    }

    /// While VoiceOver runs the stage holds still, so the reader's focus isn't reset on every turn; it moves on only
    /// when the person on it leaves (question 383).
    @Test
    func aGroupsStageHoldsStillUnderVoiceOver() async throws {
        let viewModel = makeStageViewModel(peerSettleDuration: Self.neverSettles, scope: .group)
        let session = makeNativeSession(rtcSession: makeSession(), scope: .group)
        func person(_ name: String, isLocal: Bool = false, isSpeaking: Bool = false) -> NativeCallParticipant {
            NativeCallParticipant(id: "@\(name):matrix.org:\(name.uppercased())", userID: "@\(name):matrix.org", role: .human,
                                  mediaState: .connected, isSpeaking: isSpeaking, isAudioEnabled: true, isLocal: isLocal)
        }
        viewModel.context.send(viewAction: .voiceOverStatusChanged(isRunning: true))

        viewModel.nativeCallSession(session, didChangeParticipants: [person("alice", isLocal: true), person("bob"), person("carol")])
        viewModel.nativeCallSession(session, didChangeParticipants: [person("alice", isLocal: true), person("bob"), person("carol", isSpeaking: true)])
        try await Task.sleep(for: .milliseconds(1300))
        viewModel.nativeCallSession(session, didChangeParticipants: [person("alice", isLocal: true), person("bob"), person("carol", isSpeaking: true)])
        #expect(viewModel.context.viewState.groupFocusUserID == "@bob:matrix.org", "a sustained turn doesn't move a held stage")

        viewModel.nativeCallSession(session, didChangeParticipants: [person("alice", isLocal: true), person("carol", isSpeaking: true)])
        #expect(viewModel.context.viewState.groupFocusUserID == "@carol:matrix.org", "the person on it left")
    }

    @Test
    func aSwapEndsWhenThePeersCameraComesOn() async throws {
        let viewModel = makeStageViewModel(peerSettleDuration: .milliseconds(10))
        _ = send([.connected], to: viewModel)
        try await waitForPeerToSettle(viewModel)
        viewModel.context.isSelfVideoLarge = true

        _ = send([.cameraOn], to: viewModel)
        #expect(viewModel.context.isSelfVideoLarge, "no picture yet")

        _ = send([.picture], to: viewModel)
        #expect(!viewModel.context.isSelfVideoLarge)
    }

    @Test
    func aSwapEndsOnceThePeersPictureHasStayedAway() async throws {
        let viewModel = makeStageViewModel(peerSettleDuration: .milliseconds(10))
        _ = send([.picture], to: viewModel)
        viewModel.context.isSelfVideoLarge = true

        _ = send([.connected], to: viewModel)
        #expect(viewModel.context.isSelfVideoLarge, "it may yet come back")

        let deadline = ContinuousClock.now + .seconds(5)
        while viewModel.context.isSelfVideoLarge, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!viewModel.context.isSelfVideoLarge)
        #expect(stage(of: viewModel) == "portrait")
    }

    @Test(arguments: [Peer.connected, .droppedTrack])
    private func aSwapHoldsThroughABlipInThePeersPicture(blip: Peer) {
        let viewModel = makeStageViewModel(peerSettleDuration: Self.neverSettles)
        _ = send([.picture], to: viewModel)
        viewModel.context.isSelfVideoLarge = true

        _ = send([blip, .picture], to: viewModel)

        #expect(viewModel.context.isSelfVideoLarge)
    }

    /// Whose the agent is may be known only once the list is read, in the middle of the call: its page begins and ends with that,
    /// and a swap of the pictures doesn't outlive the page.
    @Test
    func theAssistantsPageBeginsAndEndsWithWhomTheCallIsWith() {
        let role = "@agent-0f3c:matrix.org"
        let viewModel = makeStageViewModel(peerSettleDuration: Self.neverSettles, scope: .assistant)
        let session = makeNativeSession(rtcSession: makeSession())
        viewModel.nativeCallSession(session, didChangeParty: .init(agents: [role]))
        #expect(!viewModel.context.viewState.isAssistantPage)

        viewModel.nativeCallSession(session, didChangeParty: .init(agents: [role], areOwn: true))
        #expect(viewModel.context.viewState.isAssistantPage)
        viewModel.context.isSelfVideoLarge = true
        viewModel.nativeCallSession(session, didChangeParty: .init(agents: [role, "@assistant-alice:matrix.org"], areOwn: true))
        #expect(viewModel.context.isSelfVideoLarge, "the page goes on")

        viewModel.nativeCallSession(session, didChangeParty: .init(agents: ["@assistant-zoe:matrix.org"]))
        #expect(!viewModel.context.viewState.isAssistantPage)
        #expect(!viewModel.context.isSelfVideoLarge)
    }

    private func makeStageViewModel(peerSettleDuration: Duration, scope: NativeCallScope = .direct) -> NativeCallScreenViewModel {
        NativeCallScreenViewModel(session: NativeCallSession(rtcSession: makeSession(),
                                                             isRoomEncrypted: false,
                                                             notifyRoom: true,
                                                             configuration: .init(media: .video, scope: scope,
                                                                                  chat: .init(joined: ["@alice:matrix.org", "@assistant-alice:matrix.org"], hinted: [])), endToneDuration: .zero),
                                  callKitService: CallKitServiceMock(.init()),
                                  agentCenter: NativeAgentCenterController(agentPlatformService: nil,
                                                                           roomID: "!room:matrix.org",
                                                                           room: .none),
                                  appMediator: AppMediatorMock(.init()),
                                  haptics: .none,
                                  peerSettleDuration: peerSettleDuration,
                                  isVideoCall: true,
                                  roomID: "!room:matrix.org",
                                  roomName: "Native call",
                                  scope: scope,
                                  myLanguageStore: .onDevice(of: nil))
    }

    /// Plays the peer's states in order and gives back the stages they showed, each once for as long as it lasted.
    private func send(_ peers: [Peer], to viewModel: NativeCallScreenViewModel) -> [String] {
        let session = makeNativeSession(rtcSession: makeSession())
        return peers.reduce(into: [String]()) { stages, peer in
            viewModel.nativeCallSession(session, didChangeVideoTiles: videoTiles(peer))
            let current = stage(of: viewModel)
            if stages.last != current {
                stages.append(current)
            }
        }
    }

    private func stage(of viewModel: NativeCallScreenViewModel) -> String {
        guard let large = viewModel.context.viewState.videoStage.large, !large.participant.isLocal else { return "own" }
        return large.source == nil ? "portrait" : "picture"
    }

    private func waitForPeerToSettle(_ viewModel: NativeCallScreenViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !viewModel.context.viewState.isPeerSettled, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(viewModel.context.viewState.isPeerSettled)
    }

    private func videoTiles(_ peer: Peer) -> [NativeCallVideoTile] {
        func person(_ userID: String,
                    isLocal: Bool = false,
                    mediaState: NativeCallParticipant.MediaState = .connected,
                    isVideoEnabled: Bool = false) -> NativeCallParticipant {
            var person = NativeCallParticipant(id: "\(userID):DEVICE",
                                               userID: userID,
                                               role: .human,
                                               mediaState: mediaState,
                                               isSpeaking: false,
                                               isAudioEnabled: true,
                                               isLocal: isLocal)
            person.isVideoEnabled = isVideoEnabled
            return person
        }
        let local = NativeCallVideoTile(participant: person("@alice:matrix.org", isLocal: true, isVideoEnabled: true),
                                        source: .init(identity: "@alice:matrix.org:DEVICE", trackID: "", isLocal: true))
        let bob = "@bob:matrix.org"
        return switch peer {
        case .gone:
            [local]
        case .connected:
            [NativeCallVideoTile(participant: person(bob), source: nil), local]
        case .cameraOn, .droppedTrack:
            [NativeCallVideoTile(participant: person(bob, isVideoEnabled: true), source: nil), local]
        case .picture:
            [NativeCallVideoTile(participant: person(bob, isVideoEnabled: true),
                                 source: .init(identity: "\(bob):DEVICE", trackID: "track", isLocal: false)),
             local]
        case .mediaLost(let mediaState):
            [NativeCallVideoTile(participant: person(bob, mediaState: mediaState), source: nil), local]
        }
    }
}

// MARK: - Question 407: a call with one's own assistant starts on the speaker

extension NativeCallScreenViewModelTests {
    @Test
    func aCallWithOnesOwnAssistantStartsOnTheSpeaker() {
        let viewModel = makeRoutedViewModel(scope: .assistant, routing: NativeCallAudioRoutingRecorder())

        #expect(viewModel.context.viewState.isSpeakerEnabled, "the «Звук» button shows the speaker from the first frame")
    }

    @Test(arguments: [NativeCallScope.direct, .group])
    func anAudioCallWithPeopleStartsOnTheEarpiece(scope: NativeCallScope) {
        let viewModel = makeRoutedViewModel(scope: scope, routing: NativeCallAudioRoutingRecorder())

        #expect(!viewModel.context.viewState.isSpeakerEnabled)
    }

    @Test
    func headphonesKeepACallWithOnesOwnAssistantOffTheSpeaker() {
        let routing = NativeCallAudioRoutingRecorder()
        routing.hasExternalOutput = true
        let viewModel = makeRoutedViewModel(scope: .assistant, routing: routing)

        #expect(!viewModel.context.viewState.isSpeakerEnabled)
        #expect(routing.speakerRequests.isEmpty)
    }

    /// A car kit or mono headset that does hands-free only is no output before the call's category: it counts by its input.
    @Test(arguments: [true, false])
    func aHandsFreeOnlyDeviceKeepsTheCallOffTheSpeakerFromTheFirstFrame(isVideoCall: Bool) {
        let routing = NativeCallAudioRoutingRecorder()
        routing.hasHandsFreeInput = true
        let viewModel = makeRoutedViewModel(scope: .assistant, routing: routing, isVideoCall: isVideoCall)

        #expect(!viewModel.context.viewState.isSpeakerEnabled)
    }

    /// The speaker changed outside the screen — a default gave way to a car at activation, a held call resumed with its
    /// own: «Звук» follows at once, not on the next video change.
    @Test
    func aSpeakerChangeOutsideTheScreenReachesIt() {
        let routing = NativeCallAudioRoutingRecorder()
        let viewModel = makeRoutedViewModel(scope: .assistant, routing: routing)
        #expect(viewModel.context.viewState.isSpeakerEnabled)

        routing.speakerChanges.send(false)
        #expect(!viewModel.context.viewState.isSpeakerEnabled)

        routing.speakerChanges.send(true)
        #expect(viewModel.context.viewState.isSpeakerEnabled)
    }

    /// AirPods arriving mid-call: the system's route change reaches the audio, whose speaker «Звук» then follows.
    @Test
    func aDeviceRouteChangeReachesTheAudio() async throws {
        let routing = NativeCallAudioRoutingRecorder()
        let viewModel = makeRoutedViewModel(scope: .assistant, routing: routing)

        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification,
                                        object: nil,
                                        userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])

        try await waitFor { routing.routeChangeReasons.contains(.newDeviceAvailable) }
        withExtendedLifetime(viewModel) { }
    }

    /// A held call waits for its resume (operator, 2026-11-12): a device that goes meanwhile doesn't move the route of
    /// the call in use from its screen. Once resumed, the screen passes route changes on again.
    @Test
    func aHeldCallsScreenLeavesTheDeviceToTheCallInUse() async throws {
        let routing = NativeCallAudioRoutingRecorder()
        let viewModel = makeRoutedViewModel(scope: .assistant, routing: routing)
        let session = makeNativeSession(rtcSession: makeSession(), scope: .assistant)
        viewModel.nativeCallSession(session, didChangeState: .connected)
        viewModel.nativeCallSession(session, didChangeState: .onHold)

        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification,
                                        object: nil,
                                        userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        // The screen hears route changes on the main queue: drain it while the call is still held.
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        viewModel.nativeCallSession(session, didChangeState: .connected)
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification,
                                        object: nil,
                                        userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.routeConfigurationChange.rawValue])

        try await waitFor { routing.routeChangeReasons.contains(.routeConfigurationChange) }
        #expect(!routing.routeChangeReasons.contains(.oldDeviceUnavailable))
    }

    /// What the session applies at start and the screen shows from its first frame: one rule.
    @Test
    func theStartRouteRule() {
        #expect(NativeCallSpeakerPolicy.startsOnSpeaker(media: .audio, scope: .assistant, hasExternalRoute: false))
        #expect(NativeCallSpeakerPolicy.startsOnSpeaker(media: .video, scope: .direct, hasExternalRoute: false))
        #expect(!NativeCallSpeakerPolicy.startsOnSpeaker(media: .audio, scope: .direct, hasExternalRoute: false))
        #expect(!NativeCallSpeakerPolicy.startsOnSpeaker(media: .audio, scope: .group, hasExternalRoute: false))
        #expect(!NativeCallSpeakerPolicy.startsOnSpeaker(media: .audio, scope: .assistant, hasExternalRoute: true))
        #expect(!NativeCallSpeakerPolicy.startsOnSpeaker(media: .video, scope: .assistant, hasExternalRoute: true))
    }

    /// Before `.playAndRecord` a hands-free-only device is an available input, not an output; it still counts as the
    /// call's route. A car's CarPlay, a wired headset and USB audio do too; the phone's own microphone doesn't.
    @Test
    func aHandsFreeOnlyDeviceCountsAsAnExternalRoute() {
        let speaker = NativeCallAudioPort(type: .builtInSpeaker, name: "Speaker", uid: "Speaker")
        let microphone = NativeCallAudioPort(type: .builtInMic, name: "iPhone Microphone", uid: "Built-In Microphone")
        let carKit = NativeCallAudioPort(type: .bluetoothHFP, name: "Car kit", uid: "00:11:22:33:44:55-tsco")

        #expect(!NativeCallAudioRoutes.hasExternalOutput(activeOutputs: [speaker]))
        #expect(NativeCallAudioRoutes.hasExternalRoute(activeOutputs: [speaker], availableInputs: [microphone, carKit]))
        #expect(!NativeCallAudioRoutes.hasExternalRoute(activeOutputs: [speaker], availableInputs: [microphone]))
        for type in [AVAudioSession.Port.carAudio, .headsetMic, .usbAudio] {
            #expect(NativeCallAudioRoutes.hasExternalRoute(activeOutputs: [speaker], availableInputs: [.init(type: type, name: "External", uid: "external")]))
        }
        #expect(NativeCallAudioRoutes.hasExternalRoute(activeOutputs: [.init(type: .bluetoothA2DP, name: "AirPods", uid: "airpods")], availableInputs: []))
    }

    /// At activation a speaker that came from the default gives way to an external route; the person's own pick doesn't.
    @Test
    func onlyADefaultSpeakerGivesWayAtActivation() {
        #expect(!NativeCallSpeakerPolicy.keepsSpeakerAtActivation(isSpeakerEnabled: true, isDefaulted: true, hasExternalRoute: true))
        #expect(NativeCallSpeakerPolicy.keepsSpeakerAtActivation(isSpeakerEnabled: true, isDefaulted: false, hasExternalRoute: true))
        #expect(NativeCallSpeakerPolicy.keepsSpeakerAtActivation(isSpeakerEnabled: true, isDefaulted: true, hasExternalRoute: false))
        #expect(!NativeCallSpeakerPolicy.keepsSpeakerAtActivation(isSpeakerEnabled: false, isDefaulted: false, hasExternalRoute: false))
    }

    private func makeRoutedViewModel(scope: NativeCallScope,
                                     routing: NativeCallAudioRoutingRecorder,
                                     isVideoCall: Bool = false) -> NativeCallScreenViewModel {
        let rtcSession = makeSession()
        return NativeCallScreenViewModel(session: makeNativeSession(rtcSession: rtcSession, media: isVideoCall ? .video : .audio, scope: scope),
                                         callKitService: CallKitServiceMock(.init()),
                                         agentCenter: NativeAgentCenterController(agentPlatformService: nil,
                                                                                  roomID: "!room:matrix.org",
                                                                                  room: .none),
                                         appMediator: AppMediatorMock(.init()),
                                         haptics: .none,
                                         audioRouting: routing.routing,
                                         isVideoCall: isVideoCall,
                                         roomID: "!room:matrix.org",
                                         roomName: "Native call",
                                         scope: scope,
                                         myLanguageStore: .onDevice(of: nil))
    }
}

/// The route the call screen asks for, recorded; the phone's two outputs unless a test plugs headphones in.
@MainActor
final class NativeCallAudioRoutingRecorder {
    var hasExternalOutput = false
    /// A hands-free-only Bluetooth device (a car kit): an input before the session activates, not yet an output.
    var hasHandsFreeInput = false
    private(set) var speakerRequests: [Bool] = []
    private(set) var routeChangeReasons: [AVAudioSession.RouteChangeReason] = []
    let speakerChanges = PassthroughSubject<Bool, Never>()

    var routing: NativeCallAudioRouting {
        NativeCallAudioRouting(availableRoutes: { NativeCallAudioRoutes.build(activeOutputs: [], availableInputs: []) },
                               hasExternalRoute: { [weak self] in (self?.hasExternalOutput ?? false) || (self?.hasHandsFreeInput ?? false) },
                               setSpeakerEnabled: { [weak self] in self?.speakerRequests.append($0) },
                               selectRoute: { [weak self] in self?.speakerRequests.append($0 == NativeCallAudioRoute.speakerID) },
                               followRouteChange: { [weak self] in self?.routeChangeReasons.append($0) },
                               speakerChanges: speakerChanges.eraseToAnyPublisher())
    }
}

/// Records the session's state transitions in order so tests can assert on the
/// sequence, not just the final value.
@MainActor
private final class NativeCallSessionDelegateSpy: NativeCallSessionDelegate {
    private(set) var states: [NativeCallSessionState] = []
    private(set) var ringNotificationIDs: [String] = []
    private(set) var activeVideoStates: [Bool] = []
    private(set) var agentStateChanges = 0
    private(set) var agents: [NativeCallAgents] = []

    func nativeCallSession(_ session: NativeCallSession, didChangeState state: NativeCallSessionState) {
        states.append(state)
    }

    func nativeCallSession(_ session: NativeCallSession, didChangeVideoTiles tiles: [NativeCallVideoTile]) { }

    func nativeCallSession(_ session: NativeCallSession,
                           didChangeActiveVideo hasActiveVideo: Bool,
                           isSpeakerEnabled: Bool) {
        activeVideoStates.append(hasActiveVideo)
    }

    func nativeCallSession(_ session: NativeCallSession, didChangeParticipants participants: [NativeCallParticipant]) { }

    func nativeCallSession(_ session: NativeCallSession, didSendRingNotification eventID: String) {
        ringNotificationIDs.append(eventID)
    }

    func nativeCallSession(_ session: NativeCallSession, didChangeListening listening: SpiralCallListening) { }

    func nativeCallSession(_ session: NativeCallSession, didChangeConnectionQuality quality: NativeCallConnectionQuality) { }

    func nativeCallSessionDidChangeAgentState(_ session: NativeCallSession) {
        agentStateChanges += 1
    }

    func nativeCallSession(_ session: NativeCallSession, didChangeAgents agents: NativeCallAgents) {
        self.agents.append(agents)
    }
}

struct MatrixRTCSessionProxyTests {
    @Test
    func silentAudioJoinAdvertisesItsIntent() async throws {
        let session = MatrixRtcSessionSpy()
        let proxy = MatrixRTCSessionProxy(session: session)

        let result = await proxy.join(encryptMedia: true, notification: nil, media: .audio, language: "zh-Hans")

        _ = try result.get()
        let configuration = try #require(session.joinConfiguration)
        #expect(configuration.callIntent == .audio)
        // ADR-0094 A.1: "my language" rides the join's membership, the catalog's exact code.
        #expect(configuration.language == "zh-Hans")
        if configuration.notificationType != nil {
            Issue.record("A silent join must not notify the room again")
        }
    }

    @Test
    func mediaIntentCanChangeAfterJoining() async throws {
        let session = MatrixRtcSessionSpy()
        let proxy = MatrixRTCSessionProxy(session: session)

        _ = try await proxy.setMedia(.video).get()

        #expect(session.updatedCallIntent == .video)
    }

    /// The ring bound: Rust's member read and its ring start are the connection's, the rest the SDK's.
    @Test
    func aJoinThatCouldNotReachTheRoomIsTheConnections() async {
        for (error, isConnection) in [(MatrixRtcJoinError.MembersUnavailable, true), (.TimedOut, true),
                                      (.Client(source: .Generic(msg: "refused", details: nil)), false)] {
            let session = MatrixRtcSessionSpy()
            session.joinError = error
            let proxy = MatrixRTCSessionProxy(session: session)

            let result = await proxy.join(encryptMedia: true, notification: .ring, media: .audio, language: nil)

            switch result {
            case .failure(.joinConnection): #expect(isConnection, "\(error)")
            case .failure(.sdkError(let source)):
                #expect(!isConnection, "\(error)")
                #expect(source as? ClientError == .Generic(msg: "refused", details: nil))
            default: Issue.record("\(error) became \(result)")
            }
        }
    }

    /// ADR-0094 A.1, row 9: a new language republishes the membership through the SDK.
    @Test
    func theLanguageCanChangeAfterJoining() async throws {
        let session = MatrixRtcSessionSpy()
        let proxy = MatrixRTCSessionProxy(session: session)

        _ = try await proxy.updateLanguage("pt-BR").get()

        #expect(session.updatedLanguages == ["pt-BR"])
    }
}

private final class MatrixRtcSessionSpy: MatrixRustSDK.MatrixRtcSessionProtocol, @unchecked Sendable {
    var joinConfiguration: MatrixRtcJoinConfiguration?
    var joinError: Error?
    var updatedCallIntent: MatrixRtcCallIntent?

    func isJoined() async -> Bool {
        false
    }

    func join(configuration: MatrixRtcJoinConfiguration) async throws {
        joinConfiguration = configuration
        if let joinError { throw joinError }
    }

    func updateCallIntent(callIntent: MatrixRtcCallIntent) async throws {
        updatedCallIntent = callIntent
    }

    var updatedLanguages: [String?] = []

    func updateLanguage(language: String?) async throws {
        updatedLanguages.append(language)
    }

    func leave() async throws { }

    func memberships() async throws -> [MatrixRtcMembership] {
        []
    }

    func ownIdentity() -> String {
        "@alice:example.org:DEVICE"
    }

    func rtcNotificationEventId() async -> String? {
        nil
    }

    func subscribe(listener: MatrixRtcSessionListener) -> TaskHandle {
        TaskHandleSpy()
    }

    func transportCredentials() async throws -> MatrixRtcTransportCredentials {
        .init(url: "wss://rtc.example.org", token: "token", identity: ownIdentity())
    }
}

private final nonisolated class TaskHandleSpy: TaskHandle, @unchecked Sendable {
    required init(unsafeFromHandle handle: UInt64) {
        super.init(unsafeFromHandle: handle)
    }

    init() {
        super.init(noHandle: .init())
    }

    override func cancel() { }
}

// MARK: - Lifecycle regressions (pre-merge audit, 2026-08-19)

extension NativeCallScreenViewModelTests {
    /// `@CancellableTask` cancels on assignment, and the timeout bodies call
    /// `stop` themselves — clearing the handle from inside its own task
    /// cancelled that task, so the busy cadence was cut off within
    /// microseconds and the Matrix leave ran under cancellation.
    @Test
    func anUnansweredTimeoutTearsDownWithoutCancellingItself() async throws {
        let rtcSession = makeSession()
        // The call has to reach `ringing` for the timeout to be the thing that
        // ends it, so the transport handshake must succeed here.
        rtcSession.transportCredentialsReturnValue = .success(.init(url: "https://sfu.example.com",
                                                                    token: "token",
                                                                    identity: "@alice:matrix.org:DEVICE"))
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport,
                                        unansweredRingDuration: .milliseconds(1), endToneDuration: .zero)

        await session.start()
        try await waitFor(attempts: 1000) { session.state == .ended(reason: .unanswered) }

        // The teardown ran to completion: leaving is what the peer observes,
        // and it must not be skipped by a cancelled task.
        #expect(session.state == .ended(reason: .unanswered))
        #expect(rtcSession.leaveCallsCount >= 1)
    }

    /// A late `didReconnect` must not resurrect a call that already ended,
    /// and must never promote a ringing call on the peer's behalf.
    @Test
    func aLateReconnectNeitherResurrectsNorAnswersTheCall() async {
        let rtcSession = makeSession()
        let transportEvents = PassthroughSubject<NativeCallTransportEvent, Never>()
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = transportEvents.eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport, endToneDuration: .zero)

        await session.stop(reason: .userHungUp)
        #expect(session.state == .ended(reason: .userHungUp))

        transportEvents.send(.didReconnect)
        #expect(session.state == .ended(reason: .userHungUp), "an ended call must stay ended")
    }

    /// Every `start` failure must release the CallKit audio preparation:
    /// `prepareForCallKit` disables LiveKit's automatic configuration
    /// process-wide, so a leaked one silences every later call.
    @Test
    func aFailedStartLeavesTheMatrixSessionAndReleasesAudio() async {
        let rtcSession = makeSession()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .failure(.roomInvalid)
        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = Empty().eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { _, _, _ in true }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: true,
                                        configuration: .init(media: .audio, scope: .direct),
                                        transport: transport, endToneDuration: .zero)
        await session.start()

        guard case .ended(.failed) = session.state else {
            Issue.record("a failed join must end the call, got \(session.state)")
            return
        }
        // The join failed, so there is nothing connected to disconnect — but
        // the Matrix session must still be left rather than abandoned.
        #expect(rtcSession.leaveCallsCount == 1)
    }

    // MARK: - CallKit mute results
    // A change made before the call has a microphone is the start's to carry out, so these wait for one.

    private func makeConnectableSession() -> MatrixRTCSessionMock {
        let rtcSession = makeSession()
        rtcSession.transportCredentialsReturnValue = .success(.init(url: "https://sfu.example.com",
                                                                    token: "token",
                                                                    identity: "@alice:matrix.org:DEVICE"))
        return rtcSession
    }

    @Test("While a video call connects its buttons say what the start will do, and a camera turned off there stays off")
    func controlsWhileConnecting() async throws {
        let transport = makeTransportMock()
        transport.underlyingIsMicrophoneEnabled = false
        var isLetIn = false
        transport.connectUrlTokenClosure = { _, _ in
            while !isLetIn { try await Task.sleep(for: .milliseconds(5)) }
        }
        transport.setMicrophoneEnabledClosure = { transport.underlyingIsMicrophoneEnabled = $0 }
        transport.setCameraEnabledClosure = { transport.underlyingIsCameraEnabled = $0 }
        let viewModel = makeViewModel(rtcSession: makeConnectableSession(), isRoomEncrypted: false, isVideoCall: true, transport: transport)
        viewModel.start()
        try await waitFor { transport.connectUrlTokenCallsCount == 1 }
        #expect(viewModel.context.viewState.isMicrophoneEnabled)
        #expect(viewModel.context.viewState.isCameraEnabled)

        viewModel.context.send(viewAction: .toggleCamera)
        try await waitFor { !viewModel.context.viewState.isCameraEnabled }
        isLetIn = true
        try await waitFor { transport.isMicrophoneEnabled }
        try await Task.sleep(for: .milliseconds(100))

        #expect(viewModel.context.viewState.isMicrophoneEnabled)
        #expect(!viewModel.context.viewState.isCameraEnabled)
        #expect(!transport.setCameraEnabledReceivedInvocations.contains(true))
        viewModel.stop()
    }

    @Test("The buttons say the same before the session has begun to start, whoever is in the call already")
    func controlsBeforeTheStart() {
        let rtcSession = makeConnectableSession()
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()
        let transport = makeTransportMock()
        transport.underlyingIsMicrophoneEnabled = false
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: false, isVideoCall: true, transport: transport)
        viewModel.start()

        updates.send(.participantsChanged([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")]))

        #expect(viewModel.context.viewState.isMicrophoneEnabled)
        #expect(viewModel.context.viewState.isCameraEnabled)
        viewModel.stop()
    }

    /// A mute the media engine REFUSES has to reach CallKit as a failure.
    /// Fulfilling the action regardless left the system call UI showing
    /// "muted" over a microphone that was still publishing.
    @Test
    func aRefusedCallKitMuteAnswersWithFailure() async throws {
        let rtcSession = makeConnectableSession()
        let transport = makeTransportMock()

        let serviceActions = PassthroughSubject<CallKitServiceAction, Never>()
        let callKitService = CallKitServiceMock(.init())
        callKitService.actions = serviceActions.eraseToAnyPublisher()

        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      callKitService: callKitService,
                                      transport: transport)
        viewModel.start()
        try await waitFor { transport.setMicrophoneEnabledCalled }
        transport.setMicrophoneEnabledClosure = { _ in
            throw NativeCallTransportError.microphoneUnavailable("the device is busy")
        }

        var outcomes: [Bool] = []
        serviceActions.send(.setAudioEnabled(false,
                                             roomID: "!room:matrix.org",
                                             reply: .init { outcomes.append($0) }))

        try await waitFor { !outcomes.isEmpty }
        #expect(outcomes == [false])
        // ...and the in-app control still says what the engine does.
        #expect(viewModel.context.viewState.isMicrophoneEnabled)
        viewModel.stop()
    }

    @Test
    func anAcceptedCallKitMuteAnswersWithSuccess() async throws {
        let rtcSession = makeConnectableSession()
        let transport = makeTransportMock()

        let serviceActions = PassthroughSubject<CallKitServiceAction, Never>()
        let callKitService = CallKitServiceMock(.init())
        callKitService.actions = serviceActions.eraseToAnyPublisher()

        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      callKitService: callKitService,
                                      transport: transport)
        viewModel.start()
        try await waitFor { transport.setMicrophoneEnabledCalled }
        transport.setMicrophoneEnabledClosure = { enabled in
            transport.underlyingIsMicrophoneEnabled = enabled
        }

        var outcomes: [Bool] = []
        serviceActions.send(.setAudioEnabled(false,
                                             roomID: "!room:matrix.org",
                                             reply: .init { outcomes.append($0) }))

        try await waitFor { !outcomes.isEmpty }
        #expect(outcomes == [true])
        #expect(!viewModel.context.viewState.isMicrophoneEnabled)
        viewModel.stop()
    }

    /// The in-app button follows the same rule: a refused mute must leave the
    /// control showing a live microphone, never a muted one.
    @Test
    func aRefusedInAppMuteLeavesTheControlShowingALiveMicrophone() async throws {
        let rtcSession = makeConnectableSession()
        let transport = makeTransportMock()

        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: false, transport: transport)
        viewModel.start()
        try await waitFor { transport.setMicrophoneEnabledCalled }
        transport.setMicrophoneEnabledClosure = { _ in
            throw NativeCallTransportError.microphoneUnavailable("the device is busy")
        }

        viewModel.context.send(viewAction: .toggleMicrophone)

        try await waitFor { transport.setMicrophoneEnabledCallsCount == 2 }
        #expect(viewModel.context.viewState.isMicrophoneEnabled)
        viewModel.stop()
    }

    /// Audit 2026-09-05 (P2): the in-app button goes through CallKit when
    /// CallKit will carry it — the change then comes back as
    /// `.setAudioEnabled` — so the system UI never shows a state the
    /// microphone does not have. The screen must not ALSO apply it: that
    /// would be two writes racing for one microphone.
    @Test
    func anInAppMuteCallKitAcceptsIsNotAppliedTwice() async throws {
        let rtcSession = makeSession()
        let transport = makeTransportMock()
        let callKitService = CallKitServiceMock(.init())
        callKitService.requestAudioEnabledRoomIDReturnValue = true
        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      callKitService: callKitService,
                                      transport: transport)

        viewModel.context.send(viewAction: .toggleMicrophone)

        try await waitFor { callKitService.requestAudioEnabledRoomIDCalled }
        let request = try #require(callKitService.requestAudioEnabledRoomIDReceivedArguments)
        #expect(request.enabled == false, "the button asked for a mute")
        #expect(request.roomID == "!room:matrix.org")
        try await Task.sleep(for: .milliseconds(50))
        #expect(!transport.setMicrophoneEnabledCalled,
                "CallKit carries the change; it arrives through the action, not from the button")
    }

    /// When CallKit will not carry it (no live CallKit call, a refused
    /// transaction, the simulator), the button still mutes — directly.
    @Test
    func anInAppMuteCallKitDeclinesIsAppliedDirectly() async throws {
        let rtcSession = makeConnectableSession()
        let transport = makeTransportMock()
        let callKitService = CallKitServiceMock(.init())
        callKitService.requestAudioEnabledRoomIDReturnValue = false
        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      callKitService: callKitService,
                                      transport: transport)
        viewModel.start()
        try await waitFor { transport.setMicrophoneEnabledCalled }
        transport.setMicrophoneEnabledClosure = { enabled in
            transport.underlyingIsMicrophoneEnabled = enabled
        }

        viewModel.context.send(viewAction: .toggleMicrophone)

        try await waitFor { transport.setMicrophoneEnabledCallsCount == 2 }
        #expect(transport.setMicrophoneEnabledReceivedEnabled == false)
        #expect(!viewModel.context.viewState.isMicrophoneEnabled)
        viewModel.stop()
    }

    // MARK: - REC (G2; 1.0.5, SDK spiral.12)

    /// REC is what the recorders say, from the call's first look, also while it isn't known which assistants are the
    /// person's own; whose recording covers theirs waits for that. A recorder still in the call whose document a reconnect
    /// took keeps it on.
    @Test
    func recFollowsTheRecordersFromTheFirstLook() {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: false)
        let session = makeNativeSession(rtcSession: rtcSession)
        let recorder = NativeCallParticipant(id: "@assistant-mira:matrix.org:A", userID: "@assistant-mira:matrix.org", role: .agent, mediaState: .connected,
                                             isSpeaking: false, isAudioEnabled: true, isLocal: false)
        #expect(!viewModel.context.viewState.isRecording)

        viewModel.nativeCallSession(session, didChangeAgents: .make(participants: [recorder], documents: [recorder.userID: .make(recording: true)]))
        #expect(viewModel.context.viewState.isRecording)
        #expect(viewModel.context.viewState.recordingCover == nil, "it may be the person's own")

        viewModel.nativeCallSession(session, didChangeAgents: .make(participants: [recorder]))
        #expect(viewModel.context.viewState.isRecording, "nothing says that it stopped")

        viewModel.nativeCallSession(session, didChangeAgents: .make(participants: [recorder], documents: [recorder.userID: .make()]))
        #expect(!viewModel.context.viewState.isRecording)
    }

    /// The call ends in the middle of a reconnect, its recorder still in the last look: REC goes with the call, and no look
    /// after it brings it back.
    @Test
    func recEndsWithTheCall() {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: false)
        let session = makeNativeSession(rtcSession: rtcSession)
        let recorder = NativeCallParticipant(id: "@assistant-mira:matrix.org:A", userID: "@assistant-mira:matrix.org", role: .agent, mediaState: .connected,
                                             isSpeaking: false, isAudioEnabled: true, isLocal: false)
        viewModel.nativeCallSession(session, didChangeState: .connected)
        viewModel.nativeCallSession(session, didChangeAgents: .make(participants: [recorder], documents: [recorder.userID: .make(recording: true)]))
        viewModel.nativeCallSession(session, didChangeState: .reconnecting)
        #expect(viewModel.context.viewState.isRecording)

        viewModel.nativeCallSession(session, didChangeState: .ended(reason: .connectionLost))
        #expect(!viewModel.context.viewState.isRecording)

        viewModel.nativeCallSession(session, didChangeParticipants: [recorder])
        #expect(!viewModel.context.viewState.isRecording)
    }

    // MARK: - Haptics (Brief 0068 Slice 3)

    /// One tap on connect, one on end — and reconnecting does not tap again.
    @Test
    func theCallTapsOnceOnConnectAndOnceOnEnd() {
        var connects = 0
        var ends = 0
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      haptics: NativeCallHaptics(connected: { connects += 1 }, ended: { ends += 1 }))
        let session = makeNativeSession(rtcSession: rtcSession)

        viewModel.nativeCallSession(session, didChangeState: .connected)
        viewModel.nativeCallSession(session, didChangeState: .reconnecting)
        viewModel.nativeCallSession(session, didChangeState: .connected)
        #expect(connects == 1)
        #expect(ends == 0)

        viewModel.nativeCallSession(session, didChangeState: .ended(reason: .userHungUp))
        #expect(ends == 1)
    }

    // MARK: - Call waiting (Brief 0068 Slice 2)

    /// An outgoing call still ringing cannot be held — its ringback would
    /// keep the engine parked and the other call silent. Being held while
    /// ringing means the user answered somebody else: the ring ends.
    @Test
    func beingHeldWhileRingingEndsTheOutgoingRing() async throws {
        let rtcSession = makeSession()
        let serviceActions = PassthroughSubject<CallKitServiceAction, Never>()
        let callKitService = CallKitServiceMock(.init())
        callKitService.actions = serviceActions.eraseToAnyPublisher()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: false, callKitService: callKitService)
        let session = makeNativeSession(rtcSession: rtcSession)
        viewModel.nativeCallSession(session, didChangeState: .ringing)

        var dismissed = false
        let cancellable = viewModel.actions.sink { if case .dismiss = $0 { dismissed = true } }
        serviceActions.send(.setCallHeld(true, roomID: "!room:matrix.org"))
        try await waitFor { dismissed }
        _ = cancellable
    }

    /// The active screen names the parked call; the parked screen never
    /// shows itself as "held".
    @Test
    func theHeldCallPillNamesTheOtherCallOnly() async throws {
        let held = CurrentValueSubject<CallKitHeldCall?, Never>(nil)
        let callKitService = CallKitServiceMock(.init())
        callKitService.heldCallPublisher = held.asCurrentValuePublisher()
        let active = makeViewModel(rtcSession: makeSession(), isRoomEncrypted: false, callKitService: callKitService)

        held.send(CallKitHeldCall(roomID: "!other:matrix.org", displayName: "Other"))
        try await waitFor { active.context.viewState.heldCall?.displayName == "Other" }

        // The parked screen's own room in the held slot: nothing to show.
        held.send(CallKitHeldCall(roomID: "!room:matrix.org", displayName: "Me"))
        try await waitFor { active.context.viewState.heldCall == nil }

        active.context.send(viewAction: .swapCalls)
        try await waitFor { callKitService.swapCallsCalled }
    }

    // MARK: - Idle timer (screen stays awake while video is live)

    /// 2026-09-06: a video call dimmed and locked the phone on the system
    /// timeout, and iOS then stopped the camera. The WebView stack had kept
    /// the screen awake as a side effect; the native one must do it on
    /// purpose — and let go on every exit.
    @Test
    func aVideoCallHoldsTheIdleTimerAndReleasesItWhenVideoStops() {
        let appMediator = AppMediatorMock(.init())
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession,
                                      isRoomEncrypted: false,
                                      isVideoCall: true,
                                      appMediator: appMediator)
        let session = makeNativeSession(rtcSession: rtcSession)

        // An outgoing video call holds the screen from its connecting preview.
        #expect(appMediator.setIdleTimerDisabledReceivedInvocations == [true])

        // All cameras dark → audio stage → the screen may sleep again.
        viewModel.nativeCallSession(session, didChangeActiveVideo: false, isSpeakerEnabled: true)
        #expect(appMediator.setIdleTimerDisabledReceivedInvocations == [true, false])

        // A camera returns → held again; a repeat report changes nothing.
        viewModel.nativeCallSession(session, didChangeActiveVideo: true, isSpeakerEnabled: true)
        viewModel.nativeCallSession(session, didChangeActiveVideo: true, isSpeakerEnabled: true)
        #expect(appMediator.setIdleTimerDisabledReceivedInvocations == [true, false, true])
    }

    @Test
    func anAudioCallNeverHoldsTheIdleTimer() {
        let appMediator = AppMediatorMock(.init())
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: false, appMediator: appMediator)
        let session = makeNativeSession(rtcSession: rtcSession)
        viewModel.nativeCallSession(session, didChangeState: .connected)

        #expect(appMediator.setIdleTimerDisabledReceivedInvocations.isEmpty,
                "an audio call dims like the Phone app; CallKit keeps it alive")
    }

    /// Every exit releases the flag: the ended state, `stop()`, and the
    /// view model going away. A flag left standing is a screen that never
    /// sleeps after the call.
    @Test
    func theIdleTimerIsReleasedOnEveryExit() {
        let appMediator = AppMediatorMock(.init())
        let rtcSession = makeSession()
        let session = makeNativeSession(rtcSession: rtcSession)

        var viewModel: NativeCallScreenViewModel? = makeViewModel(rtcSession: rtcSession,
                                                                  isRoomEncrypted: false,
                                                                  isVideoCall: true,
                                                                  appMediator: appMediator)
        viewModel?.nativeCallSession(session, didChangeState: .ended(reason: .userHungUp))
        #expect(appMediator.setIdleTimerDisabledReceivedInvocations.last == false, "ended releases")

        viewModel = makeViewModel(rtcSession: rtcSession,
                                  isRoomEncrypted: false,
                                  isVideoCall: true,
                                  appMediator: appMediator)
        #expect(appMediator.setIdleTimerDisabledReceivedInvocations.last == true)
        viewModel?.stop()
        #expect(appMediator.setIdleTimerDisabledReceivedInvocations.last == false, "stop releases")

        viewModel = makeViewModel(rtcSession: rtcSession,
                                  isRoomEncrypted: false,
                                  isVideoCall: true,
                                  appMediator: appMediator)
        #expect(appMediator.setIdleTimerDisabledReceivedInvocations.last == true)
        viewModel = nil
        #expect(appMediator.setIdleTimerDisabledReceivedInvocations.last == false, "deinit releases")
    }

    // MARK: - Bounded teardown

    /// `stop` used to await the Matrix leave with no bound. One wedged leave
    /// left `isStopping` true and the state short of `.ended` forever: the
    /// screen never dismissed, the CallKit call stayed live and no further
    /// call could be started.
    /// Audit wave 8 — a leave that FAILS is as bad for peers as one that
    /// wedges, and it used to be invisible.
    ///
    /// `leave()` returned `Void` and swallowed its error, and the bound around
    /// it reports false only on a TIMEOUT — so a fast failure read as a clean
    /// hang-up. The membership then stood for its whole expiry while every
    /// peer kept rendering this device in a call it had left, and a group call
    /// whose last human left never ended for the agents still in it.
    @Test
    func aFailedMatrixLeaveStillEndsTheCall() async {
        let rtcSession = makeSession()
        rtcSession.leaveReturnValue = .failure(.roomInvalid)

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock())

        await session.stop(reason: .userHungUp)

        // The call must still end locally: the user hung up, and refusing to
        // let go of the screen because the server said no is worse than the
        // standing membership.
        guard case .ended = session.state else {
            Issue.record("a failed leave must not strand the call: \(session.state)")
            return
        }
        #expect(rtcSession.leaveCallsCount == 1)
    }

    @Test
    func aWedgedMatrixLeaveStillEndsTheCall() async {
        let rtcSession = makeSession()
        rtcSession.leaveClosure = {
            try? await Task.sleep(for: .seconds(30))
            return .success(())
        }

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock())

        await session.stop(reason: .userHungUp)

        #expect(session.state == .ended(reason: .userHungUp))
    }

    /// The same for the transport half, which runs after the leave — a wedge
    /// there stranded the call just as completely.
    @Test
    func aWedgedTransportDisconnectStillEndsTheCall() async {
        let rtcSession = makeSession()
        rtcSession.transportCredentialsReturnValue = .success(.init(url: "https://sfu.example.com",
                                                                    token: "token",
                                                                    identity: "@alice:matrix.org:DEVICE"))
        let transport = makeTransportMock()
        transport.disconnectClosure = { try? await Task.sleep(for: .seconds(30)) }

        let session = makeBoundedSession(rtcSession: rtcSession, transport: transport)

        await session.start()
        await session.stop(reason: .userHungUp)

        #expect(session.state == .ended(reason: .userHungUp))
        #expect(rtcSession.leaveCallsCount == 1)
    }

    /// `failStart` carries the same risk: a wedged leave there left the screen
    /// on "connecting" with no alert, no dismissal and no way out.
    @Test
    func aWedgedMatrixLeaveStillFailsTheStart() async {
        let rtcSession = makeSession()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .failure(.roomInvalid)
        rtcSession.leaveClosure = {
            try? await Task.sleep(for: .seconds(30))
            return .success(())
        }

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock())

        await session.start()

        guard case .ended(.failed) = session.state else {
            Issue.record("a wedged leave must still fail the start, got \(session.state)")
            return
        }
    }

    // MARK: - Bounded start

    // Bounding teardown alone was not enough: `failStart` is only reachable
    // once the start's own external awaits have returned, so a wedge in any of
    // them left the screen on "connecting" forever — no alert, no dismissal, no
    // way out. Each step below now fails the call the ordinary way instead.

    // MARK: - A ring that couldn't be placed (AGENT-PLATFORM 1.0.5, SDK spiral.5/.6)

    /// Rust names one person; a refusal naming nobody, like a key that couldn't be shared, is the keys'.
    @Test
    func aRefusedRingNamesThePersonRustNamed() async {
        let cases: [(MatrixRtcJoinError, NativeCallRingRefusal?)] = [
            (.RingRefused(problem: .init(changedIdentityUsers: ["@bob:matrix.org"], unsignedDevices: [:])),
             NativeCallRingRefusal(userID: "@bob:matrix.org", insecureDevices: nil)),
            (.RingRefused(problem: .init(changedIdentityUsers: [], unsignedDevices: ["@carol:matrix.org": ["CAROLPHONE"]])),
             NativeCallRingRefusal(userID: "@carol:matrix.org", insecureDevices: ["CAROLPHONE"])),
            (.RingRefused(problem: .init(changedIdentityUsers: [], unsignedDevices: [:])), nil),
            (.RingKeyShareFailed, nil)
        ]
        for (error, named) in cases {
            let session = MatrixRtcSessionSpy()
            session.joinError = error
            let result = await MatrixRTCSessionProxy(session: session).join(encryptMedia: true, notification: .ring, media: .audio, language: nil)

            switch result {
            case .failure(.ringRefused(let refusal)): #expect(refusal == named, "\(error)")
            case .failure(.ringKeysNotShared): #expect(named == nil, "\(error)")
            default: Issue.record("\(error) became \(result)")
            }
        }
    }

    /// The call ends with the refusal, which the screen words: nobody was rung, and nothing more is started.
    @Test
    func aRefusedRingEndsTheStartWithItsPerson() async {
        let refusal = NativeCallRingRefusal(userID: "@bob:matrix.org", insecureDevices: ["BOBPHONE"])
        for (error, failure) in [(MatrixRTCSessionError.ringRefused(refusal), NativeCallFailure.ringRefused(refusal)),
                                 (.ringKeysNotShared, .ringKeysNotShared)] {
            let rtcSession = makeSession()
            rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .failure(error)
            let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock(), notifyRoom: true)

            await session.start()

            #expect(session.state == .ended(reason: .failed(failure)))
            #expect(!rtcSession.rtcNotificationEventIDCalled)
            #expect(!rtcSession.transportCredentialsCalled)
        }
    }

    /// A 1:1's person by the call's title; their reset identity is offered «Withdraw verification and call»; the
    /// alert waits for a tap.
    @Test
    func aRefusedIdentityInADirectCallNamesTheCallAndWaits() async throws {
        let rtcSession = makeSession()
        let clock = CallTestClock()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, ownUserID: "@alice:matrix.org", clock: clock.callClock)
        var actions: [NativeCallScreenViewModelAction] = []
        let cancellable = viewModel.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }

        viewModel.nativeCallSession(makeNativeSession(rtcSession: rtcSession),
                                    didChangeState: .ended(reason: .failed(.ringRefused(.init(userID: "@bob:matrix.org", insecureDevices: nil)))))

        let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
        #expect(alert.title == UntranslatedL10n.screenNativeCallErrorTitle)
        #expect(alert.message == UntranslatedL10n.screenNativeCallRingRefusedIdentity("Native call"))
        #expect(alert.primaryButton.title == UntranslatedL10n.screenNativeCallRingRefusedWithdrawAndCall)
        #expect(alert.secondaryButton?.title == L10n.actionClose)
        clock.advance(by: .seconds(3.5))
        try await Task.sleep(for: .milliseconds(100))
        #expect(actions.isEmpty, "it waits for Close or the button")

        alert.secondaryButton?.action?()
        #expect(actions.count == 1)
        guard case .dismiss = actions.first else { Issue.record("Close dismisses"); return }
    }

    /// A group's person by the room's name for them; their unverified device is offered «Call anyway», which sets
    /// them aside, then calls again.
    @Test
    func aRefusedDeviceInAGroupCallsAgainOnceSetAside() async throws {
        let rtcSession = makeSession()
        var setAside: [NativeCallRingRefusal] = []
        let refusal = NativeCallRingRefusal(userID: "@carol:matrix.org", insecureDevices: ["CAROLPHONE"])
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true,
                                      memberProfiles: Just(["@carol:matrix.org": NativeCallMemberProfile(displayName: "Carol")]).eraseToAnyPublisher(),
                                      scope: .group, ownUserID: "@alice:matrix.org") {
            setAside.append($0)
            return true
        }
        var actions: [NativeCallScreenViewModelAction] = []
        let cancellable = viewModel.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }

        viewModel.nativeCallSession(makeNativeSession(rtcSession: rtcSession), didChangeState: .ended(reason: .failed(.ringRefused(refusal))))

        let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
        #expect(alert.message == UntranslatedL10n.screenNativeCallRingRefusedDevice("Carol"))
        #expect(alert.primaryButton.title == UntranslatedL10n.screenNativeCallRingRefusedCallAnyway)
        alert.primaryButton.action?()
        try await waitFor(attempts: 100) { !actions.isEmpty }
        #expect(setAside == [refusal])
        guard case .callAgain = actions.first else { Issue.record("\(actions)"); return }
    }

    /// One's own device, or one's own reset identity: nothing to accept from here, only the page the device can be removed on.
    @Test
    func theOwnUserRefusedIsTheOwnDeviceWithItsPage() throws {
        for refusal in [NativeCallRingRefusal(userID: "@alice:matrix.org", insecureDevices: ["OTHER"]),
                        NativeCallRingRefusal(userID: "@alice:matrix.org", insecureDevices: nil)] {
            let rtcSession = makeSession()
            let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, ownUserID: "@alice:matrix.org")

            viewModel.nativeCallSession(makeNativeSession(rtcSession: rtcSession), didChangeState: .ended(reason: .failed(.ringRefused(refusal))))

            let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
            #expect(alert.message == UntranslatedL10n.screenNativeCallRingRefusedOwnDevice)
            #expect(alert.primaryButton.title == UntranslatedL10n.screenSettingsDevicesTitle)
            #expect(alert.secondaryButton?.title == L10n.actionClose)

            var actions: [NativeCallScreenViewModelAction] = []
            let cancellable = viewModel.actions.sink { actions.append($0) }
            defer { cancellable.cancel() }
            alert.primaryButton.action?()
            #expect(actions.count == 1)
            guard case .showDevices = actions.first else { Issue.record("\(actions)"); return }
        }
    }

    /// Nobody sees the screen of a call placed from Recents with the phone locked: a notification says the same words.
    @Test
    func aRefusalInTheBackgroundIsSaidInANotification() async throws {
        let center = UserNotificationCenterMock()
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, ownUserID: "@alice:matrix.org",
                                      refusedCallNotification: .init(userID: "@alice:matrix.org", roomID: "!room:matrix.org", notificationCenter: center) { .background })

        viewModel.nativeCallSession(makeNativeSession(rtcSession: rtcSession),
                                    didChangeState: .ended(reason: .failed(.ringRefused(.init(userID: "@bob:matrix.org", insecureDevices: ["B"])))))

        try await waitFor(attempts: 100) { center.addCalled }
        #expect(center.addReceivedRequest?.content.body == viewModel.context.viewState.bindings.alertInfo?.message)
        #expect(center.addReceivedRequest?.content.agentPlatformTap?.route
            == .refusedCall(.init(roomID: "!room:matrix.org", isVoiceCall: true, reason: .device, name: "Native call")))
    }

    /// A person that couldn't be set aside: the alert becomes the could-not-connect failure, which closes by itself.
    @Test
    func aSetAsideThatFailsSaysSoAndCloses() async throws {
        let rtcSession = makeSession()
        let clock = CallTestClock()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, ownUserID: "@alice:matrix.org", clock: clock.callClock) { _ in false }
        var actions: [NativeCallScreenViewModelAction] = []
        let cancellable = viewModel.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }

        viewModel.nativeCallSession(makeNativeSession(rtcSession: rtcSession),
                                    didChangeState: .ended(reason: .failed(.ringRefused(.init(userID: "@bob:matrix.org", insecureDevices: ["B"])))))
        try #require(viewModel.context.viewState.bindings.alertInfo).primaryButton.action?()

        try await waitFor(attempts: 100) {
            viewModel.context.viewState.bindings.alertInfo?.message == NativeCallFailure.couldNotConnectToCall.localizedDescription
        }
        #expect(actions.isEmpty, "long enough to read")
        clock.advance(by: .seconds(3))
        try await waitFor(attempts: 400) { !actions.isEmpty }
        guard case .dismiss = actions.first else { Issue.record("\(actions)"); return }
    }

    /// Keys that couldn't be shared: Close only. Minimised, the alert would be unseen behind the bar, so the screen
    /// comes back to full screen for it rather than ending the call without saying why.
    @Test
    func theKeysAlertHasCloseOnlyAndAMinimisedCallComesBackForIt() async throws {
        let rtcSession = makeSession()
        let clock = CallTestClock()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, clock: clock.callClock)
        var actions: [NativeCallScreenViewModelAction] = []
        let cancellable = viewModel.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }

        viewModel.nativeCallSession(makeNativeSession(rtcSession: rtcSession), didChangeState: .ended(reason: .failed(.ringKeysNotShared)))

        let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
        #expect(alert.message == UntranslatedL10n.screenNativeCallRingRefusedKeys)
        #expect(alert.primaryButton.title == L10n.actionClose)
        #expect(alert.secondaryButton == nil)
        #expect(actions.isEmpty)

        viewModel.setIsFullScreen(false)
        #expect(actions.count == 1)
        guard case .expand = actions.first else { Issue.record("\(actions)"); return }
        clock.advance(by: .seconds(3.5))
        try await Task.sleep(for: .milliseconds(100))
        #expect(actions.count == 1, "it waits for a tap; nothing ends the call")
    }

    /// A ring refused while the call is minimised (or the app is in the background): the screen comes back to say
    /// whom it names and offer the way on.
    @Test
    func aRingRefusedWhileMinimisedBringsTheScreenBack() async throws {
        let rtcSession = makeSession()
        let clock = CallTestClock()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, ownUserID: "@alice:matrix.org", clock: clock.callClock)
        var actions: [NativeCallScreenViewModelAction] = []
        let cancellable = viewModel.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }
        viewModel.setIsFullScreen(false)

        viewModel.nativeCallSession(makeNativeSession(rtcSession: rtcSession),
                                    didChangeState: .ended(reason: .failed(.ringRefused(.init(userID: "@bob:matrix.org", insecureDevices: ["B"])))))

        #expect(viewModel.context.viewState.bindings.alertInfo?.primaryButton.title == UntranslatedL10n.screenNativeCallRingRefusedCallAnyway)
        guard case .expand = actions.first else { Issue.record("\(actions)"); return }
        clock.advance(by: .seconds(3.5))
        try await Task.sleep(for: .milliseconds(100))
        #expect(actions.count == 1, "no dismiss")
    }

    /// The trust-lowering step is never the alert's default: Close is the cancel button, which the system draws as
    /// the default, and the step has no role of its own.
    @Test
    func theSetAsideStepIsNotTheDefault() throws {
        let rtcSession = makeSession()
        let viewModel = makeViewModel(rtcSession: rtcSession, isRoomEncrypted: true, ownUserID: "@alice:matrix.org")

        viewModel.nativeCallSession(makeNativeSession(rtcSession: rtcSession),
                                    didChangeState: .ended(reason: .failed(.ringRefused(.init(userID: "@bob:matrix.org", insecureDevices: nil)))))

        let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
        #expect(alert.primaryButton.role == nil)
        #expect(alert.secondaryButton?.title == L10n.actionClose)
        #expect(alert.secondaryButton?.role == .cancel)
    }

    /// Whom the alert names: the person's own name in the room; a 1:1's title only when it is theirs.
    @Test
    func aRefusalNamesThePersonNotTheRoomWhenTheyDiffer() {
        let name = NativeCallScreenViewModel.ringRefusalName
        #expect(name("@bob:matrix.org", .direct, "@alice:matrix.org", [:], "Bob") == "Bob")
        #expect(name("@bob:matrix.org", .direct, "@alice:matrix.org", ["@bob:matrix.org": .init(displayName: "Bobby")], "Bob") == "Bobby")
        // An assistant in the 1:1 is not the 1:1's title.
        #expect(name("@assistant-x:matrix.org", .direct, "@alice:matrix.org",
                     ["@bob:matrix.org": .init(displayName: "Bob"), "@alice:matrix.org": .init(displayName: "Alice")], "Bob")
            == NativeCallFallbackName.make(mxid: "@assistant-x:matrix.org"))
        #expect(name("@carol:matrix.org", .group, "@alice:matrix.org", [:], "Weekend trip") == NativeCallFallbackName.make(mxid: "@carol:matrix.org"))
    }

    /// The MatrixRTC join: Rust bounds it, and a join the SDK doesn't answer past the ceiling is the connection's.
    @Test
    func aWedgedJoinFailsTheStartInsteadOfHangingOnConnecting() async {
        let rtcSession = makeSession()
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            try? await Task.sleep(for: .seconds(30))
            return .success(())
        }

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock(), notifyRoom: true)

        await session.start()

        #expect(session.state == .ended(reason: .failed(.couldNotConnectToCall)))
        #expect(rtcSession.leaveCallsCount == 1)
    }

    /// The ring bound: a join whose member read or ring start timed out in Rust says to check the connection.
    @Test
    func aJoinThatCouldNotReachTheRoomSaysToCheckTheConnection() async {
        let rtcSession = makeSession()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .failure(.joinConnection)

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock(), notifyRoom: true)

        await session.start()

        #expect(session.state == .ended(reason: .failed(.couldNotConnectToCall)))
        #expect(NativeCallFailure.couldNotConnectToCall.localizedDescription == UntranslatedL10n.screenNativeCallFailureJoinConnection)
        #expect(!rtcSession.rtcNotificationEventIDCalled)
    }

    /// The person joined a call already running, or answered a ring: they started nothing, so the words are the
    /// joiner's, not «Couldn't start the call».
    @Test
    func aJoinerWhoseJoinCouldNotReachTheRoomIsToldTheyCouldNotJoin() async {
        for isAnswer in [false, true] {
            let rtcSession = makeSession() // Bob is in the room's call: a join, not a fresh call.
            rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .failure(.joinConnection)

            let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock(), isAnswer: isAnswer)

            await session.start()

            #expect(session.state == .ended(reason: .failed(.couldNotConnectToJoin)), "answer: \(isAnswer)")
        }
        #expect(NativeCallFailure.couldNotConnectToJoin.localizedDescription == UntranslatedL10n.screenNativeCallFailureJoiningConnection)
        #expect(UntranslatedL10n.screenNativeCallFailureJoiningConnection != UntranslatedL10n.screenNativeCallFailureJoinConnection)
    }

    /// The room's call is only this device's own lingering membership, so the join becomes a fresh call: the
    /// person started it, and a join that couldn't reach the room gets the starter's words.
    @Test
    func aFreshCallFromAJoinWhoseJoinCouldNotReachTheRoomIsToldItCouldNotStart() async {
        let rtcSession = makeSession()
        rtcSession.membershipsReturnValue = .success([.init(userID: "@alice:matrix.org", deviceID: "DEVICE", identity: "@alice:matrix.org:DEVICE")])
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .failure(.joinConnection)

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock(), notifyRoom: false)

        await session.start()

        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.notification != nil, "the join became a fresh call")
        #expect(session.state == .ended(reason: .failed(.couldNotConnectToCall)))
    }

    /// A joiner silent past the ceiling is told the same.
    @Test
    func aJoinerPastTheCeilingIsToldTheyCouldNotJoin() async {
        let rtcSession = makeSession()
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            try? await Task.sleep(for: .seconds(30))
            return .success(())
        }

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock())

        await session.start()

        #expect(session.state == .ended(reason: .failed(.couldNotConnectToJoin)))
        #expect(rtcSession.leaveCallsCount == 1)
    }

    /// A hang-up while the join was out, which then failed for the connection: the reason on screen is the hang-up's.
    @Test
    func aHangUpDuringAJoinThatThenFailsKeepsTheHangUpsReason() async {
        let rtcSession = makeSession()
        // Inside the 50 ms ceiling, so the join's own failure is what the start reads.
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            try? await Task.sleep(for: .milliseconds(20))
            return .failure(.joinConnection)
        }
        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock(), notifyRoom: true)

        async let started: Void = session.start()
        while !rtcSession.joinEncryptMediaNotificationMediaLanguageCalled {
            await Task.yield()
        }
        await session.stop(reason: .userHungUp)
        await started

        #expect(session.state == .ended(reason: .userHungUp))
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 1)
    }

    /// Any other failed join is still one that couldn't join.
    @Test
    func anotherFailedJoinStillCouldNotJoin() async {
        let rtcSession = makeSession()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .failure(.sdkError(MatrixRTCTestError.refused))

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock())

        await session.start()

        #expect(session.state == .ended(reason: .failed(.couldNotJoin)))
    }

    /// CG's finding: a join the start gave up on and left answers later. Rust published and rang nothing (the leave
    /// made its join return without joining); nothing here may act as if it had.
    @Test
    func nothingIsRungOrPublishedAfterTheStartGaveUpOnTheJoin() async throws {
        let rtcSession = makeSession()
        rtcSession.updateLanguageReturnValue = .success(())
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            try? await Task.sleep(for: .milliseconds(300))
            return .success(())
        }
        let delegate = NativeCallSessionDelegateSpy()
        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock(), notifyRoom: true)
        session.delegate = delegate

        await session.start()
        #expect(session.state == .ended(reason: .failed(.couldNotConnectToCall)))
        #expect(rtcSession.leaveCallsCount == 1)

        // The join's late success lands.
        try await Task.sleep(for: .milliseconds(600))
        // A membership the start thought published would be republished with a new language.
        await session.setLanguage("de")

        #expect(!rtcSession.updateLanguageCalled)
        #expect(!rtcSession.rtcNotificationEventIDCalled)
        #expect(delegate.ringNotificationIDs.isEmpty)
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 1)
        #expect(rtcSession.leaveCallsCount == 1)
        #expect(session.state == .ended(reason: .failed(.couldNotConnectToCall)))
    }

    /// The SFU authorization round trip.
    @Test
    func aWedgedCredentialsRequestFailsTheStart() async {
        let rtcSession = makeSession()
        rtcSession.transportCredentialsClosure = {
            try? await Task.sleep(for: .seconds(30))
            return .failure(.roomInvalid)
        }

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock())

        await session.start()

        #expect(session.state == .ended(reason: .failed(.serverUnreachable)))
    }

    /// Reaching the SFU: signalling, then ICE and DTLS.
    @Test
    func aWedgedTransportConnectFailsTheStart() async {
        let rtcSession = makeSession()
        rtcSession.transportCredentialsReturnValue = .success(.init(url: "https://sfu.example.com",
                                                                    token: "token",
                                                                    identity: "@alice:matrix.org:DEVICE"))
        let transport = makeTransportMock()
        transport.connectUrlTokenClosure = { _, _ in try? await Task.sleep(for: .seconds(30)) }

        let session = makeBoundedSession(rtcSession: rtcSession, transport: transport)

        await session.start()

        #expect(session.state == .ended(reason: .failed(.couldNotConnect)))
    }

    /// Publishing the microphone. The transport is connected by now, so the
    /// failure path also has to disconnect it — a room left connected is a
    /// ghost membership on the SFU.
    @Test
    func aWedgedMicrophonePublishFailsTheStartAndDisconnects() async {
        let rtcSession = makeSession()
        rtcSession.transportCredentialsReturnValue = .success(.init(url: "https://sfu.example.com",
                                                                    token: "token",
                                                                    identity: "@alice:matrix.org:DEVICE"))
        let transport = makeTransportMock()
        transport.setMicrophoneEnabledClosure = { _ in try? await Task.sleep(for: .seconds(30)) }

        let session = makeBoundedSession(rtcSession: rtcSession, transport: transport)

        await session.start()

        #expect(session.state == .ended(reason: .failed(.couldNotConnect)))
        #expect(transport.disconnectCalled)
        #expect(rtcSession.leaveCallsCount == 1)
    }

    /// A start step that wedges past the user's patience must not re-end the
    /// call they already hung up: the reason on screen belongs to whoever ended
    /// it first.
    @Test
    func aStartFailureLandingAfterTheUserHungUpLeavesTheEndReasonAlone() async {
        let rtcSession = makeSession()
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            try? await Task.sleep(for: .seconds(30))
            return .success(())
        }

        let session = makeBoundedSession(rtcSession: rtcSession, transport: makeTransportMock())

        async let started: Void = session.start()
        await session.stop(reason: .userHungUp)
        await started

        #expect(session.state == .ended(reason: .userHungUp))
    }
}

// MARK: - Subscription plan convergence (audit B8)

extension NativeCallScreenViewModelTests {
    /// A plan arriving while the previous one is being applied used to cancel
    /// the in-flight walk, while the session had ALREADY recorded that walk as
    /// applied — so the transport kept half the old subscriptions and the
    /// guard skipped every correction afterwards. An unsubscribe that never
    /// happens keeps media audible that the listener asked to mute, so the
    /// worker must converge on the newest plan instead.
    @Test
    func rapidPlanChangesConvergeOnTheNewestPlan() async throws {
        let updates = PassthroughSubject<MatrixRTCSessionUpdate, Never>()
        let transportEvents = PassthroughSubject<NativeCallTransportEvent, Never>()
        let rtcSession = makeSession()
        rtcSession.underlyingUpdates = updates.eraseToAnyPublisher()

        let transport = NativeCallTransportMock()
        transport.underlyingLink = .up
        transport.underlyingEvents = transportEvents.eraseToAnyPublisher()
        transport.localIdentity = "@alice:matrix.org:DEVICE"
        transport.underlyingIsLocalSpeaking = false
        transport.underlyingLocalConnectionQuality = .unknown
        transport.underlyingIsMicrophoneEnabled = true
        transport.underlyingIsCameraEnabled = false
        transport.setEncryptionKeyIndexIdentityClosure = { _, _, _ in }

        // Every application is slow enough for the next plan to land mid-walk.
        let applied = RecordingBox<[Set<String>]>([])
        transport.setSubscriptionsAuthorizedIdentitiesStagedVideoIdentitiesIsTrackExcludedClosure = { identities, _, _ in
            try? await Task.sleep(for: .milliseconds(20))
            applied.value.append(identities)
            return true
        }

        let session = NativeCallSession(rtcSession: rtcSession,
                                        isRoomEncrypted: false,
                                        notifyRoom: false,
                                        configuration: .init(media: .audio, scope: .group),
                                        transport: transport, endToneDuration: .zero)

        // Three plans in quick succession: one peer, then two, then three.
        // Media authorization needs the membership, so both sides grow.
        for count in 1...3 {
            updates.send(.participantsChanged((1...count).map {
                .init(userID: "@peer\($0):matrix.org", deviceID: "D\($0)", identity: "@peer\($0):matrix.org:D\($0)")
            }))
            transport.remoteParticipants = (1...count).map {
                .init(identity: "@peer\($0):matrix.org:D\($0)", isSpeaking: false, isAudioEnabled: true)
            }
            transportEvents.send(.participantsUpdated)
        }

        try await Task.sleep(for: .milliseconds(400))

        // Whatever the intermediate walks were, the LAST application must be
        // the newest plan — the transport is never left on a stale one.
        let last = try #require(applied.value.last)
        #expect(last.count == 3, "the worker must converge on the newest plan, got \(last)")
    }
}

/// Minimal box so a `@Sendable` transport closure can record what it saw.
private final class RecordingBox<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) {
        self.value = value
    }
}

// MARK: - Bug S2: removing an assistant already out of the room

@MainActor
struct RoomRemovalTests {
    /// The second tap on «Убрать» met the server's "not in the room" and showed «Не удалось изменить».
    @Test
    func removingSomeoneAlreadyOutOfTheRoomIsARemoval() async {
        for state in [MembershipState.leave, .ban] {
            let roomProxy = JoinedRoomProxyMock(.init())
            roomProxy.kickUserReasonReturnValue = .failure(.eventNotFound)
            roomProxy.membershipOfReturnValue = state

            let result = await roomProxy.removeFromRoom("@assistant-b:example.org")

            #expect((try? result.get()) != nil, "already out as \(state)")
            #expect(roomProxy.kickUserReasonCallsCount == 1)
            #expect(roomProxy.membershipOfReceivedUserID == "@assistant-b:example.org")
        }
    }

    @Test
    func aRefusedRemovalOfAMemberStillFails() async {
        for state in [MembershipState.join, .custom(value: "away"), nil] {
            let roomProxy = JoinedRoomProxyMock(.init())
            roomProxy.kickUserReasonReturnValue = .failure(.eventNotFound)
            roomProxy.membershipOfReturnValue = state

            let result = await roomProxy.removeFromRoom("@assistant-b:example.org")

            #expect((try? result.get()) == nil, "still in, or the membership could not be read")
        }
    }

    @Test
    func aRemovalThatLandsReadsNothingMore() async {
        let roomProxy = JoinedRoomProxyMock(.init())
        roomProxy.kickUserReasonReturnValue = .success(())

        let result = await roomProxy.removeFromRoom("@assistant-b:example.org")

        #expect((try? result.get()) != nil)
        #expect(!roomProxy.membershipOfCalled)
    }
}

// MARK: - Only joined agents make an assistant call (operator, 2026-11-29)

extension NativeCallScreenViewModelTests {
    /// Operator, 2026-11-29 («Лише приєднаних»): only a joined agent makes a call an assistant call. In Alice and Bob's
    /// DM with Alice's assistant only invited, the loaded members say it hasn't joined: Bob's call. Before they load the
    /// SDK counts the invite among the active hinted members, which can't be told apart from a joined one; the DM waits
    /// for its members there (`NativeCallMemberWaitTests`), and the count stays the SDK's.
    @Test
    func anInvitedAgentDoesNotMakeTheCallAnAssistantCall() {
        let roomInfo = Self.dm()
        roomInfo.invitedMembersCount = 1
        roomInfo.activeServiceMembersCount = 1
        roomInfo.serviceMembers = [Self.assistant]
        roomInfo.heroes = [Self.hero(Self.human)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: [], ownUserID: Self.me) == 1)

        let members = [Self.member(Self.me), Self.member(Self.human), Self.member(Self.assistant, membership: .invite)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members, ownUserID: Self.me) == 0)
        #expect(Self.configuration(roomInfo, members: members).scope == .direct)
    }

    /// The same agent once it joined: with only me beside it, the call is with the assistant, before the members load
    /// and after.
    @Test
    func aJoinedAgentMakesTheCallAnAssistantCall() {
        let roomInfo = Self.dm()
        roomInfo.activeServiceMembersCount = 1
        roomInfo.serviceMembers = [Self.assistant]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: [], ownUserID: Self.me) == 1)
        #expect(Self.configuration(roomInfo).scope == .assistant)

        let members = [Self.member(Self.me), Self.member(Self.assistant)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members, ownUserID: Self.me) == 1)
        #expect(Self.configuration(roomInfo, members: members).scope == .assistant)

        // Beside Bob it only attaches: Bob answers.
        roomInfo.joinedMembersCount = 3
        roomInfo.heroes = [Self.hero(Self.human)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: [], ownUserID: Self.me) == 1)
        #expect(Self.configuration(roomInfo).scope == .direct)
    }

    /// Whose the assistant is decides the call's screen (question 383, 1.0.5): one's own by its ID or by the agents last
    /// read, somebody else's not, and not one that neither names. Before the members load the hints name it.
    @Test
    func aCallIsWithOnesOwnAssistantOnlyWhereItsStartKnowsIt() {
        func isWithOwn(_ agent: String, ownAgents: SpiralOwnAgents = .notRead, membersAreLoaded: Bool = true) -> Bool {
            let roomInfo = Self.dm()
            if !membersAreLoaded {
                roomInfo.activeServiceMembersCount = 1
                roomInfo.serviceMembers = [agent]
            }
            let configuration = Self.configuration(roomInfo, members: membersAreLoaded ? [Self.member(Self.me), Self.member(agent)] : [])
            #expect(configuration.scope == .assistant)
            #expect(configuration.chat?.joined == (membersAreLoaded ? [Self.me, agent] : nil), "whole or not at all")
            let party = Self.party(configuration, ownAgents: ownAgents)
            #expect(party.agents == [agent])
            return party.areOwn
        }
        let own = Self.assistant
        let role = "@agent-0f3c:localhost"

        #expect(isWithOwn(own))
        #expect(isWithOwn(own, membersAreLoaded: false))
        #expect(!isWithOwn("@assistant-walkowner:localhost"))
        // Names may hold «-»: walkb-2 is somebody else, whose assistant stays removable.
        #expect(!isWithOwn("@assistant-walkb-2:localhost"))
        #expect(!isWithOwn("@assistant-walkowner:localhost", membersAreLoaded: false))
        #expect(!isWithOwn(role), "nobody says whose it is")
        #expect(!isWithOwn(role, ownAgents: .kept(agents: [own])), "nor does a list that may be older than it")
        #expect(isWithOwn(role, ownAgents: .kept(agents: [role])))
        #expect(isWithOwn(role, ownAgents: .read(agents: [role])))
        #expect(!isWithOwn(role, ownAgents: .read(agents: [])), "the list was read, and it isn't there")
        #expect(Self.configuration(Self.dm(), members: [Self.member(Self.me), Self.member(Self.human)]).chat == nil, "a call with a person")
    }

    /// Bringing one's own assistant to a call with somebody else's agent makes it a member of that chat. The next call there
    /// is still with the other one: one's own neither answers it nor is its page. Without another agent it is the peer again.
    @Test(arguments: [true, false])
    func onesOwnAssistantBesideSomebodyElsesAgentIsNotThePeer(membersAreLoaded: Bool) {
        let other = "@assistant-walkowner:localhost"
        let roomInfo = Self.dm()
        roomInfo.joinedMembersCount = 3
        roomInfo.activeServiceMembersCount = 2
        roomInfo.serviceMembers = [Self.assistant, other]
        let members = membersAreLoaded ? [Self.member(Self.me), Self.member(Self.assistant), Self.member(other)] : []

        let configuration = Self.configuration(roomInfo, members: members)
        #expect(configuration.scope == .assistant)
        #expect(Self.party(configuration, ownAgents: .notRead) == .init(agents: [other], areOwn: false))

        let role = "@agent-0f3c:localhost"
        roomInfo.serviceMembers = [Self.assistant, role]
        let ownRole = Self.party(Self.configuration(roomInfo, members: membersAreLoaded ? [Self.member(Self.me), Self.member(Self.assistant), Self.member(role)] : []),
                                 ownAgents: .kept(agents: [Self.assistant, role]))
        #expect(Set(ownRole.agents) == [Self.assistant, role])
        #expect(ownRole.areOwn)
    }

    /// review, 2026-11-30: someone else's pending invite says nothing about the agent. A joined assistant beside an
    /// invited Bob is still counted, before the members load and after.
    @Test
    func aJoinedAgentBesideSomeoneElsesInviteIsCounted() {
        let roomInfo = Self.dm()
        roomInfo.invitedMembersCount = 1
        roomInfo.activeServiceMembersCount = 1
        roomInfo.serviceMembers = [Self.assistant]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: [], ownUserID: Self.me) == 1)
        #expect(Self.configuration(roomInfo).scope == .assistant)

        let members = [Self.member(Self.me), Self.member(Self.assistant), Self.member(Self.human, membership: .invite)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members, ownUserID: Self.me) == 1)
        #expect(Self.configuration(roomInfo, members: members).scope == .assistant)
    }

    /// review, 2026-11-30: a hinted person who left takes no agent off the count. Their hint stays, the SDK counts only
    /// the joined assistant: an assistant call, before the members load and after.
    @Test
    func aHintedPersonWhoLeftBesideAJoinedAgentTakesNoAgentOff() {
        let roomInfo = Self.dm()
        roomInfo.activeServiceMembersCount = 1
        roomInfo.serviceMembers = [Self.assistant, Self.human]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: [], ownUserID: Self.me) == 1)
        #expect(Self.configuration(roomInfo).scope == .assistant)

        let members = [Self.member(Self.me), Self.member(Self.assistant), Self.member(Self.human, membership: .leave)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members, ownUserID: Self.me) == 1)
        #expect(Self.configuration(roomInfo, members: members).scope == .assistant)
    }

    /// review, 2026-11-28: a stale hint for an agent that left, with Bob naming himself, made one active hinted member
    /// and one hinted agent: an assistant call. Once the members load (the DM waits for them, `NativeCallMemberWaitTests`)
    /// the agent that left is no agent.
    @Test
    func aStaleHintFromAnAgentThatLeftIsNotCounted() {
        let roomInfo = Self.dm()
        roomInfo.activeServiceMembersCount = 1
        roomInfo.serviceMembers = [Self.assistant, Self.human]
        roomInfo.heroes = [Self.hero(Self.human)]

        let members = [Self.member(Self.me), Self.member(Self.human), Self.member(Self.assistant, membership: .leave)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members, ownUserID: Self.me) == 0)
        #expect(Self.configuration(roomInfo, members: members).scope == .direct)
    }

    /// The ring limit counts joined people. Before the members load no hinted agent comes off it (lane BA): an
    /// invited agent can't be told from a joined one, nor from a made-up id. Once they load, the invited agents aren't
    /// joined either: 9 joined people beside 2 invited agents are past the limit.
    @Test
    func anInvitedAgentTakesNoOneOffTheRingLimitOnceMembersLoad() {
        let roomInfo = Self.group(joined: 9, invited: 2)
        roomInfo.activeServiceMembersCount = 2
        roomInfo.serviceMembers = ["@assistant-a:localhost", "@agent-acme-1:localhost"]
        #expect(Self.configuration(roomInfo).freshCallNotification == .notification)

        let people = (1...8).map { Self.member("@person-\($0):localhost") }
        let members = [Self.member(Self.me)] + people
            + [Self.member("@assistant-a:localhost", membership: .invite), Self.member("@agent-acme-1:localhost", membership: .invite)]
        #expect(Self.configuration(roomInfo, members: members).freshCallNotification == .notification)
    }

    /// Someone else's pending invite takes no agent off the ring limit: 10 joined with 2 agents are 8 people, a ring.
    @Test
    func aPendingInviteKeepsTheJoinedAgentsOffTheRingLimit() {
        let roomInfo = Self.group(joined: 10, invited: 1)
        roomInfo.activeServiceMembersCount = 2
        roomInfo.serviceMembers = ["@assistant-a:localhost", "@agent-acme-1:localhost"]
        let members = [Self.member(Self.me)] + (1...7).map { Self.member("@person-\($0):localhost") }
            + [Self.member("@assistant-a:localhost"), Self.member("@agent-acme-1:localhost"),
               Self.member("@person-invited:localhost", membership: .invite)]
        #expect(Self.configuration(roomInfo, members: members).freshCallNotification == .ring)
    }
}

// MARK: - The ring fallback trusts no hinted id outside DMs (lane BA)

extension NativeCallScreenViewModelTests {
    /// Lane BA (review on the Android twin, 2026-12-05): since SDK spiral.8 a hinted id without a stored member event
    /// counts as active, so a moderator who names made-up agents in a 10-person private group's hint would take them
    /// off the ring limit while the members can't be read, and ring everyone. Outside DMs that fallback counts none:
    /// it rings too few, never too many.
    @Test
    func madeUpAgentsInAGroupsHintTakeNoOneOffTheRingLimitWhileMembersCantBeRead() {
        let roomInfo = Self.group(joined: 10, invited: 0)
        roomInfo.serviceMembers = ["@agent-madeup-1:localhost", "@agent-madeup-2:localhost", "@assistant-madeup:localhost"]
        roomInfo.activeServiceMembersCount = 3

        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: [], ownUserID: Self.me) == 0)
        #expect(Self.configuration(roomInfo).freshCallNotification == .notification)

        // A partial first list (`membersNoSync`, just me) is no read of the members either.
        let partial = [Self.member(Self.me)]
        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: partial, ownUserID: Self.me) == 0)
        #expect(Self.configuration(roomInfo, members: partial).freshCallNotification == .notification)
    }

    /// The same group once its members are read: only the hinted agents that joined come off, not the made-up one.
    /// 10 joined with 2 agents are 8 people, a ring.
    @Test
    func aGroupWithItsMembersReadTakesOnlyTheJoinedAgentsOff() {
        let roomInfo = Self.group(joined: 10, invited: 0)
        roomInfo.serviceMembers = ["@assistant-a:localhost", "@agent-acme-1:localhost", "@agent-madeup-1:localhost"]
        roomInfo.activeServiceMembersCount = 3
        let members = [Self.member(Self.me)] + (1...7).map { Self.member("@person-\($0):localhost") }
            + [Self.member("@assistant-a:localhost"), Self.member("@agent-acme-1:localhost")]

        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: members, ownUserID: Self.me) == 2)
        #expect(Self.configuration(roomInfo, members: members).freshCallNotification == .ring)
    }

    /// A DM keeps the SDK's count held to the hinted agents before its members load: a made-up id leaves it
    /// ambiguous, and a call dialled from a profile waits longer for the members (lane AZ). A DM always rings.
    @Test
    func aDMKeepsTheSDKsCountWhileMembersCantBeRead() {
        let roomInfo = Self.dm()
        roomInfo.heroes = [Self.hero(Self.human)]
        roomInfo.serviceMembers = ["@agent-madeup-1:localhost"]
        roomInfo.activeServiceMembersCount = 1

        #expect(NativeCallConfiguration.activeAgentHintsCount(roomInfo: roomInfo, members: [], ownUserID: Self.me) == 1)
        #expect(NativeCallConfiguration.isAgentCountAmbiguousBeforeMembersLoad(roomInfo: roomInfo, ownUserID: Self.me))
        #expect(Self.configuration(roomInfo).freshCallNotification == .ring)
    }

    private static func group(joined: Int, invited: Int) -> RoomInfoProxyMock {
        let roomInfo = RoomInfoProxyMock()
        roomInfo.isDirect = false
        roomInfo.isDM = false
        roomInfo.isSpace = false
        roomInfo.joinedMembersCount = joined
        roomInfo.invitedMembersCount = invited
        roomInfo.joinRule = .invite
        return roomInfo
    }
}

private enum MatrixRTCTestError: Error {
    case refused
}
