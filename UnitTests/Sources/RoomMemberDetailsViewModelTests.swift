//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
@testable import Spiral
import Testing

@MainActor
struct RoomMemberDetailsViewModelTests {
    var viewModel: RoomMemberDetailsScreenViewModelProtocol!
    var roomProxyMock: JoinedRoomProxyMock!
    var roomMemberProxyMock: RoomMemberProxyMock!
    var context: RoomMemberDetailsScreenViewModelType.Context {
        viewModel.context
    }
    
    @Test
    mutating func initialState() async throws {
        setup(roomMemberProxyMock: .mockAlice)
        
        let waitForMemberToLoad = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await waitForMemberToLoad.fulfill()
        
        #expect(context.viewState.memberDetails == RoomMemberDetails(withProxy: roomMemberProxyMock))
        #expect(context.ignoreUserAlert == nil)
        #expect(context.alertInfo == nil)
    }
    
    @Test
    mutating func ignoreSuccess() async throws {
        setup(roomMemberProxyMock: .mockAlice)
        
        let waitForMemberToLoad = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await waitForMemberToLoad.fulfill()
        
        context.send(viewAction: .showIgnoreAlert)
        #expect(context.ignoreUserAlert == .init(action: .ignore))
        context.send(viewAction: .ignoreConfirmed)
        let deferred = deferFulfillment(context.$viewState) { state in
            state.memberDetails?.isIgnored == true
        }
        try await deferred.fulfill()
        
        let memberDetails = try #require(context.viewState.memberDetails,
                                         "Member details should be loaded at this point")
        #expect(memberDetails.isIgnored)
        #expect(!context.viewState.isProcessingIgnoreRequest)
        try await Task.sleep(for: .milliseconds(100))
        #expect(roomProxyMock.updateMembersCalled)
    }
    
    @Test
    mutating func ignoreFailure() async throws {
        let clientProxy = ClientProxyMock(.init())
        clientProxy.ignoreUserReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        setup(roomMemberProxyMock: .mockAlice, clientProxy: clientProxy)
        
        let waitForMemberToLoad = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await waitForMemberToLoad.fulfill()
        
        context.send(viewAction: .showIgnoreAlert)
        #expect(context.ignoreUserAlert == .init(action: .ignore))
        context.send(viewAction: .ignoreConfirmed)
        let deferred = deferFulfillment(context.$viewState) { state in
            state.bindings.alertInfo != nil
        }
        try await deferred.fulfill()
        
        let memberDetails = try #require(context.viewState.memberDetails,
                                         "Member details should be loaded at this point")
        #expect(!memberDetails.isIgnored)
        #expect(context.alertInfo != nil)
        
        try await Task.sleep(for: .milliseconds(100))
        #expect(!roomProxyMock.updateMembersCalled)
    }
    
    @Test
    mutating func unignoreSuccess() async throws {
        setup(roomMemberProxyMock: .mockIgnored)
        
        let waitForMemberToLoad = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await waitForMemberToLoad.fulfill()
        
        context.send(viewAction: .showUnignoreAlert)
        #expect(context.ignoreUserAlert == .init(action: .unignore))
        context.send(viewAction: .unignoreConfirmed)
        let deferred = deferFulfillment(context.$viewState) { state in
            state.memberDetails?.isIgnored == false
        }
        try await deferred.fulfill()
        
        let memberDetails = try #require(context.viewState.memberDetails,
                                         "Member details should be loaded at this point")
        #expect(!memberDetails.isIgnored)
        
        try await Task.sleep(for: .milliseconds(100))
        #expect(roomProxyMock.updateMembersCalled)
    }
    
    @Test
    mutating func unignoreFailure() async throws {
        let clientProxy = ClientProxyMock(.init())
        clientProxy.unignoreUserReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        setup(roomMemberProxyMock: .mockIgnored, clientProxy: clientProxy)
        
        let waitForMemberToLoad = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await waitForMemberToLoad.fulfill()
        
        context.send(viewAction: .showUnignoreAlert)
        #expect(context.ignoreUserAlert == .init(action: .unignore))
        context.send(viewAction: .unignoreConfirmed)
        let deferred = deferFulfillment(context.$viewState) { state in
            state.bindings.alertInfo != nil
        }
        try await deferred.fulfill()
        
        let memberDetails = try #require(context.viewState.memberDetails,
                                         "Member details should be loaded at this point")
        #expect(memberDetails.isIgnored)
        #expect(context.alertInfo != nil)
        
        try await Task.sleep(for: .milliseconds(100))
        #expect(!roomProxyMock.updateMembersCalled)
    }
    
    @Test
    mutating func initialStateAccountOwner() async throws {
        setup(roomMemberProxyMock: .mockMe)
        
        let waitForMemberToLoad = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await waitForMemberToLoad.fulfill()
        
        #expect(context.viewState.memberDetails == RoomMemberDetails(withProxy: roomMemberProxyMock))
        #expect(context.ignoreUserAlert == nil)
        #expect(context.alertInfo == nil)
    }
    
    @Test
    mutating func initialStateIgnoredUser() async throws {
        setup(roomMemberProxyMock: .mockIgnored)
        
        let waitForMemberToLoad = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await waitForMemberToLoad.fulfill()
        
        #expect(context.viewState.memberDetails == RoomMemberDetails(withProxy: roomMemberProxyMock))
        #expect(context.ignoreUserAlert == nil)
        #expect(context.alertInfo == nil)
    }
    
    // MARK: - History Sharing
    
    @Test
    mutating func inviteConfirmationFetchesIdentity() async throws {
        let clientProxy = ClientProxyMock(.init())
        setup(roomMemberProxyMock: .mockBob, clientProxy: clientProxy)
        
        let waitForMemberToLoad = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await waitForMemberToLoad.fulfill()
        
        clientProxy.directRoomForUserIDReturnValue = .success(nil)
        clientProxy.userIdentityForFallBackToServerReturnValue = .success(UserIdentityProxyMock(.init(verificationState: .notVerified)))
        
        // The user identity becomes known, i.e. not unknown.
        let deferred = deferFulfillment(viewModel.context.$viewState.compactMap(\.bindings.inviteConfirmationUser)) {
            !$0.isUnknown
        }
        context.send(viewAction: .openDirectChat)
        try await deferred.fulfill()
        
        #expect(clientProxy.userIdentityForFallBackToServerCalled)
    }
    
    @Test
    mutating func inviteConfirmationFallsBackToUnknownIdentityOnFailure() async throws {
        let clientProxy = ClientProxyMock(.init())
        setup(roomMemberProxyMock: .mockBob, clientProxy: clientProxy)
        
        let waitForMemberToLoad = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await waitForMemberToLoad.fulfill()
        
        clientProxy.directRoomForUserIDReturnValue = .success(nil)
        clientProxy.userIdentityForFallBackToServerReturnValue = .failure(.forbiddenAccess)
        
        // The user identity is always unknown, i.e. never not unknown.
        let deferred = deferFailure(viewModel.context.$viewState.compactMap(\.bindings.inviteConfirmationUser), timeout: .milliseconds(300)) {
            !$0.isUnknown
        }
        context.send(viewAction: .openDirectChat)
        try await deferred.fulfill()
        
        #expect(clientProxy.userIdentityForFallBackToServerCalled)
    }
    
    // AGENT-PLATFORM (1.0.4, lane BA): calling a member starts the call at once and shows no loader of its own: the
    // flow waits for the DM's members under its loader (`UserSessionFlowCoordinator.presentCallScreenOnceMembersLoad`).
    @Test
    mutating func callingLeavesTheMembersWaitToTheFlow() async throws {
        let indicators = UserIndicatorControllerMock()
        let clientProxy = ClientProxyMock(.init())
        let dm = JoinedRoomProxyMock(.init(id: "!dm:spiral.md"))
        clientProxy.roomForIdentifierClosure = { _ in .joined(dm) }
        setup(roomMemberProxyMock: .mockAlice, clientProxy: clientProxy, userIndicatorController: indicators)
        let loaded = deferFulfillment(context.$viewState) { $0.memberDetails != nil }
        try await loaded.fulfill()

        let started = deferFulfillment(viewModel.actions) { action in
            if case .startCall = action { true } else { false }
        }
        context.send(viewAction: .startCall(roomID: "!dm:spiral.md", isVoiceCall: true))
        try await started.fulfill()

        #expect(!indicators.submitIndicatorDelayReceivedInvocations.contains { $0.indicator.id == "startCallLoadingIndicator" })
    }

    // MARK: - «Message» on the person's own agent (AGENT-PLATFORM, operator 2026-11-30, «Так, і в профілі»)
    
    /// The member's profile follows the agent's page as the user profile does (`OwnAgentDM`, covered in full by
    /// `UserProfileScreenViewModelTests`): while the owner DM can't reach the person, Message re-invites and the other
    /// DM never opens.
    @Test
    func messageWhileTheOwnAgentsDMIsUnreachableReinvitesAndNeverOpensAnotherDM() async throws {
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: false)
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!other-dm:spiral.md") }
        member.service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .join))
        
        try await member.message(opens: "!owner-dm:spiral.md")
        
        #expect(member.service.inviteOwnerToAgentDMAgentIDReceivedInvocations == [AgentProfileMock.assistant.agentID])
        #expect(member.openedRooms == ["!owner-dm:spiral.md"], "the other DM never opens")
    }
    
    /// While the owner DM reaches the person, Message opens the agent's DM as before.
    @Test
    func messageWhileTheOwnAgentsDMIsReachableOpensItsDMAsBefore() async throws {
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: true)
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        
        try await member.message(opens: "!dm:spiral.md")
        
        #expect(member.openedRooms == ["!dm:spiral.md"])
        #expect(!member.service.inviteOwnerToAgentDMAgentIDCalled)
    }
    
    /// Someone else's agent: Message opens the DM on the device and asks the platform nothing.
    @Test
    func messageOnSomeoneElsesAgentOpensItsDMAsBefore() async throws {
        let member = try await AgentMember(AgentProfileMock.othersAgent, ownerDMReachable: false)
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        
        try await member.message(opens: "!dm:spiral.md")
        
        #expect(member.openedRooms == ["!dm:spiral.md"])
        #expect(!member.service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!member.service.fetchAgentReadModelAgentIDCalled)
    }
    
    /// The re-invite fails: nothing opens, and the person gets the usual toast.
    @Test
    func aReinviteThatFailsOpensNothingAndSaysWhy() async throws {
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: false)
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!other-dm:spiral.md") }
        member.service.inviteOwnerToAgentDMAgentIDReturnValue = .failure(.serverError(status: 503))
        let titles = PassthroughSubject<String, Never>()
        member.indicators.submitIndicatorDelayClosure = { indicator, _ in titles.send(indicator.title) }
        let toastShown = deferFulfillment(titles) { $0 == UntranslatedL10n.screenFeedAuthorChatFailed }
        
        member.viewModel.context.send(viewAction: .openDirectChat)
        try await toastShown.fulfill()
        
        #expect(member.service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(member.openedRooms.isEmpty, "the other DM doesn't open")
    }
    
    /// While the owner DM reaches the person, a pending invite from the agent opens before another DM they joined.
    @Test
    func aPendingInviteFromTheOwnAgentOpensBeforeAnotherDM() async throws {
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: true)
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!other-dm:spiral.md") }
        member.clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: "!owner-dm:spiral.md", name: "Anna", joinRequestType: .invite(inviter: AgentProfileMock.member(AgentProfileMock.assistant)),
                  isDirect: true, isJoined: false, membership: .invited)
        ])))
        
        try await member.message(opens: "!owner-dm:spiral.md")
        
        #expect(member.openedRooms == ["!owner-dm:spiral.md"])
        #expect(!member.service.inviteOwnerToAgentDMAgentIDCalled)
    }
    
    /// No DM with the person's own agent on the device: the platform gives it back, and the app makes none.
    @Test
    func noDMWithTheOwnAgentAsksThePlatformAndMakesNone() async throws {
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: true)
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        member.service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .join))
        
        try await member.message(opens: "!owner-dm:spiral.md")
        
        #expect(member.service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(member.viewModel.context.viewState.bindings.inviteConfirmationUser == nil)
        #expect(!member.clientProxy.createRoomCalled)
    }
    
    /// A second tap while Message is on its way is ignored: one re-invite, one room.
    @Test
    func aSecondTapWhileMessageIsOnItsWayIsIgnored() async throws {
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: false)
        let invite = RequestGate()
        member.service.inviteOwnerToAgentDMAgentIDClosure = { _ in
            await invite.wait()
            return .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .join))
        }
        
        member.viewModel.context.send(viewAction: .openDirectChat)
        let task = try #require(member.viewModel.agentDMOpening)
        try await member.waitUntil { member.service.inviteOwnerToAgentDMAgentIDCallsCount == 1 }
        member.viewModel.context.send(viewAction: .openDirectChat)
        #expect(member.viewModel.agentDMOpening == task, "the second tap starts nothing")
        invite.open()
        await task.value
        
        #expect(member.service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(member.openedRooms == ["!owner-dm:spiral.md"])
    }
    
    /// Leaving the member's details cancels Message on its way: nothing opens afterwards and the indicator goes.
    @Test
    func leavingTheMemberDetailsCancelsMessage() async throws {
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: false)
        let invite = RequestGate()
        member.service.inviteOwnerToAgentDMAgentIDClosure = { _ in
            await invite.wait()
            return .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .join))
        }
        
        member.viewModel.context.send(viewAction: .openDirectChat)
        let task = try #require(member.viewModel.agentDMOpening)
        try await member.waitUntil { member.service.inviteOwnerToAgentDMAgentIDCallsCount == 1 }
        member.viewModel.stop()
        #expect(member.indicators.retractIndicatorWithIdReceivedInvocations.contains(RoomMemberDetailsScreenViewModel.agentDMLoadingIndicatorID))
        invite.open()
        await task.value
        
        #expect(task.isCancelled)
        #expect(member.openedRooms.isEmpty)
    }
    
    /// Message tapped while whose the agent is is still on its way waits for the answer, and the person's own agent
    /// never gets the stock path's offer of a new DM.
    @Test
    func aTapWhileOwnershipIsOnItsWayWaitsAndTakesTheOwnPath() async throws {
        let spaces = RequestGate()
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: true, spacesGate: spaces)
        #expect(member.viewModel.context.viewState.agentOwnership == .unknown(isReading: true))
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        member.service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .join))
        let opened = deferFulfillment(member.viewModel.actions) { action in
            if case .openDirectChat(let roomID) = action { roomID == "!owner-dm:spiral.md" } else { false }
        }
        
        member.viewModel.context.send(viewAction: .openDirectChat)
        spaces.open()
        try await opened.fulfill()
        
        #expect(member.service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(member.viewModel.context.viewState.bindings.inviteConfirmationUser == nil, "no offer of a new DM")
        #expect(!member.clientProxy.createRoomCalled)
    }
    
    /// Whose the agent is doesn't come within the wait: the DM on the device opens, and nothing is asked of the platform.
    @Test
    func anOwnershipWaitThatRunsOutOpensTheDMOnTheDevice() async throws {
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: true, spacesGate: RequestGate())
        member.viewModel.agentOwnershipWait = .milliseconds(50)
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        
        try await member.message(opens: "!dm:spiral.md")
        
        #expect(!member.service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!member.service.fetchAgentReadModelAgentIDCalled)
    }
    
    /// Whose the agent is doesn't come within the wait and the device has no DM with it: the person is told the chat
    /// couldn't open, and no new DM is offered.
    @Test
    func anOwnershipWaitThatRunsOutWithNoDMShowsTheAlert() async throws {
        let member = try await AgentMember(AgentProfileMock.member(AgentProfileMock.assistant), ownerDMReachable: true, spacesGate: RequestGate())
        member.viewModel.agentOwnershipWait = .milliseconds(50)
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        let alert = deferFulfillment(member.viewModel.context.$viewState) { $0.bindings.alertInfo != nil }
        
        member.viewModel.context.send(viewAction: .openDirectChat)
        try await alert.fulfill()
        
        #expect(member.viewModel.context.viewState.bindings.alertInfo?.id == .failedOpeningDirectChat)
        #expect(member.viewModel.context.viewState.bindings.inviteConfirmationUser == nil)
        #expect(!member.service.inviteOwnerToAgentDMAgentIDCalled)
    }
    
    /// Whose the agent is comes after the tap and says someone else's: the stock path offers a new DM.
    @Test
    func anOwnershipThatResolvesToSomeoneElsesTakesTheStockPath() async throws {
        let spaces = RequestGate()
        let member = try await AgentMember(AgentProfileMock.othersAgent, ownerDMReachable: true, spacesGate: spaces)
        member.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        let offered = deferFulfillment(member.viewModel.context.$viewState) { $0.bindings.inviteConfirmationUser != nil }
        
        member.viewModel.context.send(viewAction: .openDirectChat)
        spaces.open()
        try await offered.fulfill()
        
        #expect(!member.service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!member.service.fetchAgentReadModelAgentIDCalled)
    }
    
    // MARK: - Helpers
    
    private mutating func setup(roomMemberProxyMock: RoomMemberProxyMock,
                                clientProxy: ClientProxyMock? = nil,
                                userIndicatorController: UserIndicatorControllerMock = UserIndicatorControllerMock()) {
        self.roomMemberProxyMock = roomMemberProxyMock
        roomProxyMock = JoinedRoomProxyMock(.init(name: ""))
        roomProxyMock.getMemberUserIDClosure = { _ in
            .success(roomMemberProxyMock)
        }
        
        // swiftlint:disable:next force_unwrapping
        let userSession = clientProxy != nil ? UserSessionMock(.init(clientProxy: clientProxy!)) : UserSessionMock(.init())
        viewModel = RoomMemberDetailsScreenViewModel(userID: roomMemberProxyMock.userID,
                                                     roomProxy: roomProxyMock,
                                                     userSession: userSession,
                                                     analytics: AnalyticsServiceMock(.init()),
                                                     userIndicatorController: userIndicatorController)
    }
}

// MARK: - An agent's member details

/// An agent's details in a room, with the person's two agents in the store and the assistant's page read.
@MainActor
private final class AgentMember {
    let viewModel: RoomMemberDetailsScreenViewModel
    let clientProxy = ClientProxyMock(.init())
    let indicators = UserIndicatorControllerMock()
    let service: AgentPlatformServiceMock
    private(set) var openedRooms: [String] = []
    private var cancellables = Set<AnyCancellable>()
    
    /// `spacesGate` holds the read of the person's spaces, so whose the agent is stays on its way until it opens.
    init(_ memberProxy: RoomMemberProxyMock, ownerDMReachable: Bool, spacesGate: RequestGate? = nil) async throws {
        clientProxy.directRoomForUserIDReturnValue = .success(nil)
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        service = AgentProfileMock.configure(userSession)
        if let spacesGate {
            service.listMyAgentSpacesClosure = {
                await spacesGate.wait()
                return AgentProfileMock.spaces
            }
        }
        let assistant = AgentProfileMock.assistant
        service.fetchAgentReadModelAgentIDReturnValue = .success(AgentReadModel(agentID: assistant.agentID, matrixUserID: assistant.matrixUserID,
                                                                                displayName: assistant.displayName, avatarMXC: nil,
                                                                                kind: assistant.kind, visibility: assistant.visibility,
                                                                                lifecycleState: assistant.lifecycleState, organizationID: "org-1",
                                                                                roomCount: assistant.roomCount, activeToolCount: assistant.activeToolCount,
                                                                                configVersionNumber: 1, persona: nil,
                                                                                ownerDMReachable: ownerDMReachable))
        service.fetchAgentRoomsAgentIDReturnValue = .success([])
        service.listVerificationsForAgentAgentIDReturnValue = .success([])
        let roomProxy = JoinedRoomProxyMock(.init(name: ""))
        roomProxy.getMemberUserIDClosure = { _ in .success(memberProxy) }
        viewModel = RoomMemberDetailsScreenViewModel(userID: memberProxy.userID,
                                                     roomProxy: roomProxy,
                                                     userSession: userSession,
                                                     analytics: AnalyticsServiceMock(.init()),
                                                     userIndicatorController: indicators)
        viewModel.actions
            .sink { [weak self] action in
                if case .openDirectChat(let roomID) = action {
                    self?.openedRooms.append(roomID)
                }
            }
            .store(in: &cancellables)
        
        let loaded = deferFulfillment(viewModel.context.$viewState) { $0.memberDetails != nil }
        try await loaded.fulfill()
        guard spacesGate == nil else { return }
        let ownershipKnown = deferFulfillment(viewModel.context.$viewState) { state in
            if case .unknown = state.agentOwnership { false } else { true }
        }
        try await ownershipKnown.fulfill()
    }
    
    /// Taps Message and waits for `roomID` to open.
    func message(opens roomID: String) async throws {
        let opened = deferFulfillment(viewModel.actions) { action in
            if case .openDirectChat(let opened) = action { opened == roomID } else { false }
        }
        viewModel.context.send(viewAction: .openDirectChat)
        try await opened.fulfill()
    }
    
    /// Waits, at most a few seconds, until `condition` holds.
    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            try #require(ContinuousClock.now < deadline, "timed out")
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
