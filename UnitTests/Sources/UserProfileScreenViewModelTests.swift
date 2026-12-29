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
struct UserProfileScreenViewModelTests {
    @Test("Another user's profile loads with a permalink")
    func initialState() async throws {
        let userIndicatorController = UserIndicatorControllerMock()
        
        // AGENT-PLATFORM (Brief 0060): Spiral links are minted for our own homeserver.
        let profile = UserProfile(userID: "@alice:spiral.md", displayName: "Alice", avatarURL: .mockMXCAvatar)
        let clientProxy = ClientProxyMock(.init())
        clientProxy.profileForReturnValue = .success(profile)
        
        let viewModel = UserProfileScreenViewModel(userID: profile.id,
                                                   isPresentedModally: false,
                                                   userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                                   analytics: AnalyticsServiceMock(.init()),
                                                   userIndicatorController: userIndicatorController)
        let context = viewModel.context
        
        let waitForMemberToLoad = deferFulfillment(context.observe(\.viewState.userProfile)) { $0 != nil }
        try await waitForMemberToLoad.fulfill()
        
        #expect(!context.viewState.isOwnUser)
        #expect(context.viewState.userProfile == profile)
        #expect(context.viewState.permalink != nil)
    }
    
    @Test("The account owner's profile loads and is marked as their own")
    func initialStateAccountOwner() async throws {
        let userIndicatorController = UserIndicatorControllerMock()
        
        // AGENT-PLATFORM (Brief 0060): links are only minted for our own
        // homeserver, so the account owner has to live on it too.
        let profile = UserProfile(userID: "@me:spiral.md", displayName: "Me", avatarURL: .mockMXCAvatar)
        let clientProxy = ClientProxyMock(.init(userID: profile.id))
        clientProxy.profileForReturnValue = .success(profile)
        
        let viewModel = UserProfileScreenViewModel(userID: profile.id,
                                                   isPresentedModally: false,
                                                   userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                                   analytics: AnalyticsServiceMock(.init()),
                                                   userIndicatorController: userIndicatorController)
        let context = viewModel.context
        
        let waitForMemberToLoad = deferFulfillment(context.observe(\.viewState.userProfile)) { $0 != nil }
        try await waitForMemberToLoad.fulfill()
        
        #expect(context.viewState.isOwnUser)
        #expect(context.viewState.userProfile == profile)
        #expect(context.viewState.permalink != nil)
    }
    
    @Test("Starting a direct chat with a user without a known identity asks to confirm the invite")
    func startingDMWithUnknownUser() async throws {
        let userIndicatorController = UserIndicatorControllerMock()
        
        let profile = UserProfile.mockAlice
        
        let clientProxy = ClientProxyMock(.init())
        clientProxy.directRoomForUserIDReturnValue = .success(nil)
        clientProxy.userIdentityForFallBackToServerReturnValue = .success(nil)
        
        let viewModel = UserProfileScreenViewModel(userID: profile.id,
                                                   isPresentedModally: false,
                                                   userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                                   analytics: AnalyticsServiceMock(.init()),
                                                   userIndicatorController: userIndicatorController)
        
        let context = viewModel.context
        
        let waitForMemberToLoad = deferFulfillment(context.observe(\.viewState.userProfile)) { $0 != nil }
        try await waitForMemberToLoad.fulfill()
        
        let deferred = deferFulfillment(context.observe(\.viewState.bindings.inviteConfirmationUser), timeout: .seconds(5)) { $0?.isUnknown == true }
        
        context.send(viewAction: .openDirectChat)
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (1.0.4, lane BA): calling from a profile starts the call at once and shows no loader of its own:
    // the flow waits for the DM's members under its loader (`UserSessionFlowCoordinator.presentCallScreenOnceMembersLoad`),
    // so a person never sits through two waits, one of them blank.
    @Test
    func callingLeavesTheMembersWaitToTheFlow() async throws {
        let indicators = UserIndicatorControllerMock()
        let clientProxy = ClientProxyMock(.init())
        let roomProxy = JoinedRoomProxyMock(.init(id: "!dm:spiral.md"))
        clientProxy.roomForIdentifierClosure = { _ in .joined(roomProxy) }
        let viewModel = UserProfileScreenViewModel(userID: UserProfile.mockAlice.id,
                                                   isPresentedModally: false,
                                                   userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                                   analytics: AnalyticsServiceMock(.init()),
                                                   userIndicatorController: indicators)
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.userProfile)) { $0 != nil }
        try await loaded.fulfill()
        let loadingID = "UserProfileScreenViewModel-Loading"
        let submittedBefore = indicators.submitIndicatorDelayReceivedInvocations.count { $0.indicator.id == loadingID }

        let started = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .startCall = action { true } else { false }
        }
        viewModel.context.send(viewAction: .startCall(roomID: "!dm:spiral.md", isVoiceCall: true))
        try await started.fulfill()

        #expect(indicators.submitIndicatorDelayReceivedInvocations.count { $0.indicator.id == loadingID } == submittedBefore)
    }

    // AGENT-PLATFORM (Brief 0073): a pending DM invite from this person is what
    // «Message» opens, but it is no room to call into — no call buttons.
    @Test
    func aPendingInviteIsWhereMessageGoesButNotACall() async throws {
        let profile = UserProfile.mockAlice
        let clientProxy = ClientProxyMock(.init())
        clientProxy.directRoomForUserIDReturnValue = .success(nil)
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!invite:spiral.md") }
        
        let viewModel = UserProfileScreenViewModel(userID: profile.id,
                                                   isPresentedModally: false,
                                                   userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                                   analytics: AnalyticsServiceMock(.init()),
                                                   userIndicatorController: UserIndicatorControllerMock())
        let context = viewModel.context
        
        let loaded = deferFulfillment(context.observe(\.viewState.userProfile)) { $0 != nil }
        try await loaded.fulfill()
        #expect(context.viewState.dmRoomID == nil)
        
        let opened = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .openDirectChat(let roomID) = action { roomID == "!invite:spiral.md" } else { false }
        }
        context.send(viewAction: .openDirectChat)
        try await opened.fulfill()
    }
    
    // MARK: - «Message» on the person's own agent (AGENT-PLATFORM, operator 2026-11-30, «Так, і в профілі»)
    
    /// The person left their assistant's DM but shares another DM with it. While the agent's page reads the owner DM
    /// unreachable, Message in the profile asks the platform to invite them back and opens the room it answers; the
    /// other DM never opens.
    @Test
    func messageWhileTheOwnAgentsDMIsUnreachableReinvitesAndNeverOpensAnotherDM() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .unreachable)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!other-dm:spiral.md") }
        profile.service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .invite))
        
        try await profile.message(opens: "!owner-dm:spiral.md")
        
        #expect(profile.service.inviteOwnerToAgentDMAgentIDReceivedInvocations == [AgentProfileMock.assistant.agentID])
        #expect(profile.openedRooms == ["!owner-dm:spiral.md"], "the other DM never opens")
        #expect(profile.clientProxy.roomsToAwait.contains("!owner-dm:spiral.md"), "the room opens once the sync brings it")
        #expect(profile.store.value(.agent(agentID: AgentProfileMock.assistant.agentID))?.agent?.readModel.ownerDMReachable == true,
                "the banner goes")
        #expect(!profile.clientProxy.createRoomCalled)
    }
    
    /// While the owner DM reaches the person, Message opens the agent's DM as before and asks the platform nothing.
    @Test
    func messageWhileTheOwnAgentsDMIsReachableOpensItsDMAsBefore() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .reachable)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        
        try await profile.message(opens: "!dm:spiral.md")
        
        #expect(profile.openedRooms == ["!dm:spiral.md"])
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!profile.clientProxy.createRoomCalled)
    }
    
    /// Someone else's agent: Message opens the DM on the device, whatever the platform says of any agent's DM.
    @Test
    func messageOnSomeoneElsesAgentOpensItsDMAsBefore() async throws {
        let profile = try await AgentProfile(AgentProfileMock.othersAgentID, ownerDM: .unreachable)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        
        try await profile.message(opens: "!dm:spiral.md")
        
        #expect(profile.openedRooms == ["!dm:spiral.md"])
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!profile.service.fetchAgentReadModelAgentIDCalled)
    }
    
    /// The re-invite fails while another DM with the agent exists: nothing opens, and the person gets the toast Message
    /// gives for that failure.
    @Test(arguments: [(AgentPlatformError.serverError(status: 503), UntranslatedL10n.screenFeedAuthorChatFailed),
                      (.agentPaused, UntranslatedL10n.screenFeedAuthorChatAgentPaused),
                      (.rateLimited, UntranslatedL10n.screenFeedAuthorChatRateLimited),
                      (.homeserverRefused, UntranslatedL10n.screenFeedAuthorChatSetupFailed)])
    func aReinviteThatFailsOpensNothingAndSaysWhy(error: AgentPlatformError, toast: String) async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .unreachable)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!other-dm:spiral.md") }
        profile.service.inviteOwnerToAgentDMAgentIDReturnValue = .failure(error)
        let titles = PassthroughSubject<String, Never>()
        profile.indicators.submitIndicatorDelayClosure = { indicator, _ in titles.send(indicator.title) }
        let toastShown = deferFulfillment(titles) { $0 == toast }
        
        profile.viewModel.context.send(viewAction: .openDirectChat)
        try await toastShown.fulfill()
        
        #expect(profile.service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(profile.openedRooms.isEmpty, "the other DM doesn't open")
        #expect(profile.store.value(.agent(agentID: AgentProfileMock.assistant.agentID))?.agent?.readModel.ownerDMReachable == false,
                "the banner stays")
    }
    
    /// A read of the agent's page that fails says nothing of the owner DM: Message opens what is on the device, and a
    /// pending invite from the agent comes before another DM the person joined.
    @Test
    func anUnknownOwnerDMOpensThePendingInviteFromTheAgentBeforeAnotherDM() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .readFails)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!other-dm:spiral.md") }
        let inviter = AgentProfileMock.member(AgentProfileMock.assistant)
        profile.clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: "!owner-dm:spiral.md", name: "Anna", joinRequestType: .invite(inviter: inviter), isDirect: true,
                  isJoined: false, membership: .invited)
        ])))
        
        try await profile.message(opens: "!owner-dm:spiral.md")
        
        #expect(profile.openedRooms == ["!owner-dm:spiral.md"])
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
    }
    
    /// A failed read and no invite from the agent: Message opens the DM on the device.
    @Test
    func anUnknownOwnerDMOpensTheDMOnTheDevice() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .readFails)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        
        try await profile.message(opens: "!dm:spiral.md")
        
        #expect(profile.openedRooms == ["!dm:spiral.md"])
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
    }
    
    /// No DM with the person's own agent on the device: the platform gives it back, as on the agent's page; the app
    /// never makes one.
    @Test
    func noDMWithTheOwnAgentAsksThePlatformAndMakesNone() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .readFails)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        profile.service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .join))
        
        try await profile.message(opens: "!owner-dm:spiral.md")
        
        #expect(profile.service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(profile.viewModel.context.viewState.bindings.inviteConfirmationUser == nil)
        #expect(!profile.clientProxy.createRoomCalled)
    }
    
    /// The page once read the owner DM reachable, and the person left it since, which the backend doesn't tell the app:
    /// Message reads the page anew, so the held «reachable» doesn't open the other DM; the platform re-invites.
    @Test
    func aHeldReachableOwnerDMThatTheFreshReadSaysIsUnreachableReinvites() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .reachable)
        let agentPage = AgentsResource.agent(agentID: AgentProfileMock.assistant.agentID)
        await profile.store.reread(agentPage)
        #expect(profile.store.value(agentPage)?.agent?.readModel.ownerDMReachable == true)
        profile.readTheOwnerDM(reachable: false)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!other-dm:spiral.md") }
        profile.service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .invite))
        
        try await profile.message(opens: "!owner-dm:spiral.md")
        
        #expect(profile.service.inviteOwnerToAgentDMAgentIDReceivedInvocations == [AgentProfileMock.assistant.agentID])
        #expect(profile.openedRooms == ["!owner-dm:spiral.md"], "the other DM never opens")
    }
    
    /// A second tap while Message is on its way is ignored: one re-invite, one room.
    @Test
    func aSecondTapWhileMessageIsOnItsWayIsIgnored() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .unreachable)
        let invite = RequestGate()
        profile.service.inviteOwnerToAgentDMAgentIDClosure = { _ in
            await invite.wait()
            return .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .invite))
        }
        
        profile.viewModel.context.send(viewAction: .openDirectChat)
        let task = try #require(profile.viewModel.agentDMOpening)
        try await profile.waitUntil { profile.service.inviteOwnerToAgentDMAgentIDCallsCount == 1 }
        profile.viewModel.context.send(viewAction: .openDirectChat)
        #expect(profile.viewModel.agentDMOpening == task, "the second tap starts nothing")
        invite.open()
        await task.value
        
        #expect(profile.service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(profile.openedRooms == ["!owner-dm:spiral.md"])
    }
    
    /// Leaving the profile cancels Message on its way: nothing opens afterwards and the loading indicator goes.
    @Test
    func leavingTheProfileCancelsMessage() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .unreachable)
        let invite = RequestGate()
        profile.service.inviteOwnerToAgentDMAgentIDClosure = { _ in
            await invite.wait()
            return .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .invite))
        }
        
        profile.viewModel.context.send(viewAction: .openDirectChat)
        let task = try #require(profile.viewModel.agentDMOpening)
        try await profile.waitUntil { profile.service.inviteOwnerToAgentDMAgentIDCallsCount == 1 }
        profile.viewModel.stop()
        invite.open()
        await task.value
        
        #expect(task.isCancelled)
        #expect(profile.openedRooms.isEmpty)
        #expect(!profile.clientProxy.roomsToAwait.contains("!owner-dm:spiral.md"), "a cancelled wait writes nothing")
        #expect(profile.indicators.retractIndicatorWithIdReceivedInvocations.contains("\(UserProfileScreenViewModel.self)-Loading"))
    }
    
    /// Message tapped while whose the agent is is still on its way waits for the answer, as the Agents tab does, and
    /// the person's own agent never gets the stock path's offer of a new DM.
    @Test
    func aTapWhileOwnershipIsOnItsWayWaitsAndTakesTheOwnPath() async throws {
        let spaces = RequestGate()
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .readFails, spacesGate: spaces)
        #expect(profile.viewModel.context.viewState.agentOwnership == .unknown(isReading: true))
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        profile.service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .invite))
        let opened = deferFulfillment(profile.viewModel.actionsPublisher) { action in
            if case .openDirectChat(let roomID) = action { roomID == "!owner-dm:spiral.md" } else { false }
        }
        
        profile.viewModel.context.send(viewAction: .openDirectChat)
        spaces.open()
        try await opened.fulfill()
        
        #expect(profile.service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(profile.viewModel.context.viewState.bindings.inviteConfirmationUser == nil, "no offer of a new DM")
        #expect(!profile.clientProxy.createRoomCalled)
    }
    
    /// Whose the agent is doesn't come within the wait: the DM on the device opens, and nothing is asked of the platform.
    @Test
    func anOwnershipWaitThatRunsOutOpensTheDMOnTheDevice() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .reachable, spacesGate: RequestGate())
        profile.viewModel.agentOwnershipWait = .milliseconds(50)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        
        try await profile.message(opens: "!dm:spiral.md")
        
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!profile.service.fetchAgentReadModelAgentIDCalled)
    }
    
    /// Whose the agent is doesn't come within the wait and the device has no DM with it: the person is told the chat
    /// couldn't open, and no new DM is offered, since it may be their own agent.
    @Test
    func anOwnershipWaitThatRunsOutWithNoDMShowsTheAlert() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .reachable, spacesGate: RequestGate())
        profile.viewModel.agentOwnershipWait = .milliseconds(50)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        let alert = deferFulfillment(profile.viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        
        profile.viewModel.context.send(viewAction: .openDirectChat)
        try await alert.fulfill()
        
        #expect(profile.viewModel.context.viewState.bindings.alertInfo?.id == .failedOpeningDirectChat)
        #expect(profile.viewModel.context.viewState.bindings.inviteConfirmationUser == nil)
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
    }
    
    /// Whose the agent is comes after the tap and says someone else's: the stock path offers a new DM.
    @Test
    func anOwnershipThatResolvesToSomeoneElsesTakesTheStockPath() async throws {
        let spaces = RequestGate()
        let profile = try await AgentProfile(AgentProfileMock.othersAgentID, ownerDM: .reachable, spacesGate: spaces)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        let offered = deferFulfillment(profile.viewModel.context.observe(\.viewState.bindings.inviteConfirmationUser)) { $0 != nil }
        
        profile.viewModel.context.send(viewAction: .openDirectChat)
        spaces.open()
        try await offered.fulfill()
        
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!profile.service.fetchAgentReadModelAgentIDCalled)
    }
    
    /// Leaving the profile while Message waits for whose the agent is ends the wait at once, and the indicator goes.
    @Test
    func leavingTheProfileDuringTheOwnershipWaitRetractsTheIndicator() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .reachable, spacesGate: RequestGate())
        let loadingID = "\(UserProfileScreenViewModel.self)-Loading"
        
        profile.viewModel.context.send(viewAction: .openDirectChat)
        let task = try #require(profile.viewModel.agentDMOpening)
        try await profile.waitUntil { profile.indicators.submitIndicatorDelayReceivedInvocations.contains { $0.indicator.id == loadingID } }
        let retractsBefore = profile.indicators.retractIndicatorWithIdReceivedInvocations.count
        let start = ContinuousClock.now
        profile.viewModel.stop()
        await task.value
        
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(task.isCancelled)
        #expect(profile.indicators.retractIndicatorWithIdReceivedInvocations.dropFirst(retractsBefore).contains(loadingID))
        #expect(profile.openedRooms.isEmpty)
        #expect(profile.viewModel.context.viewState.bindings.alertInfo == nil)
    }
    
    /// The platform doesn't answer the re-invite within Message's deadline: the indicator goes and the person is told
    /// the chat couldn't open. Its answer after all opens nothing, but the banner goes, since the server did invite them.
    @Test
    func messagesDeadlineRunningOutShowsTheAlertAndALateReinviteOpensNothing() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .unreachable)
        profile.viewModel.agentDMDeadline = .seconds(1)
        let invite = RequestGate()
        profile.service.inviteOwnerToAgentDMAgentIDClosure = { _ in
            await invite.wait()
            return .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .invite))
        }
        let loadingID = "\(UserProfileScreenViewModel.self)-Loading"
        let agentPage = AgentsResource.agent(agentID: AgentProfileMock.assistant.agentID)
        
        profile.viewModel.context.send(viewAction: .openDirectChat)
        let task = try #require(profile.viewModel.agentDMOpening)
        await task.value
        
        #expect(profile.viewModel.context.viewState.bindings.alertInfo?.id == .failedOpeningDirectChat)
        #expect(profile.indicators.retractIndicatorWithIdReceivedInvocations.contains(loadingID))
        #expect(profile.service.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(profile.store.value(agentPage)?.agent?.readModel.ownerDMReachable == false)
        invite.open()
        try await profile.waitUntil { profile.store.value(agentPage)?.agent?.readModel.ownerDMReachable == true }
        #expect(profile.openedRooms.isEmpty)
        #expect(!profile.clientProxy.roomsToAwait.contains("!owner-dm:spiral.md"), "nothing waits for the room")
    }
    
    // MARK: Message opens the owner DM the page names (operator 2026-11-30, «Завжди власний DM»)

    /// The page says the owner DM reaches the person and names its room, which is on the device beside another DM with
    /// the agent: Message in the profile opens the owner DM and asks the platform nothing.
    @Test
    func messageOpensTheOwnerDMThePageNamesNotAnotherDM() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .reachable, ownerDMRoomID: "!owner-dm:spiral.md")
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!other-dm:spiral.md") }
        profile.clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: "!other-dm:spiral.md", name: "Anna", isDirect: true),
            .mock(id: "!owner-dm:spiral.md", name: "Anna", isDirect: true)
        ])))

        try await profile.message(opens: "!owner-dm:spiral.md")

        #expect(profile.openedRooms == ["!owner-dm:spiral.md"], "the other DM never opens")
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
    }

    /// Whose the agent is stays unknown, but the store holds its page (only the person's own agents have one) naming the
    /// owner DM as reaching them: that room opens by the same rule, not the DM on the device (review, 2026-11-30).
    @Test
    func anUnknownOwnershipWithAHeldPageNamingTheOwnerDMOpensIt() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .reachable,
                                             ownerDMRoomID: "!owner-dm:spiral.md", spacesGate: RequestGate())
        await profile.store.reread(.agent(agentID: AgentProfileMock.assistant.agentID))
        profile.viewModel.agentOwnershipWait = .milliseconds(50)
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        profile.clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: "!dm:spiral.md", name: "Anna", isDirect: true),
            .mock(id: "!owner-dm:spiral.md", name: "Anna", isDirect: true)
        ])))

        try await profile.message(opens: "!owner-dm:spiral.md")

        #expect(profile.openedRooms == ["!owner-dm:spiral.md"], "the DM on the device doesn't open")
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
    }

    /// Whose the agent is stays unknown and the held page names the owner DM, but the room never reaches the device: the
    /// platform is asked for it and the room it answers opens once the sync brings it; the DM on the device never opens.
    @Test
    func anUnknownOwnershipWhoseHeldOwnerDMNeverArrivesAsksThePlatform() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .reachable,
                                             ownerDMRoomID: "!owner-dm:spiral.md", spacesGate: RequestGate())
        await profile.store.reread(.agent(agentID: AgentProfileMock.assistant.agentID))
        profile.viewModel.agentOwnershipWait = .milliseconds(50)
        profile.viewModel.agentDMDeadline = .seconds(2) // The owner DM's wait is then under a second.
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        profile.clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: "!dm:spiral.md", name: "Anna", isDirect: true)
        ])))
        profile.service.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "!owner-dm:spiral.md", membership: .join))

        profile.viewModel.context.send(viewAction: .openDirectChat)
        let task = try #require(profile.viewModel.agentDMOpening)
        await task.value

        #expect(profile.service.inviteOwnerToAgentDMAgentIDReceivedInvocations == [AgentProfileMock.assistant.agentID])
        #expect(profile.openedRooms == ["!owner-dm:spiral.md"], "the DM on the device never opens")
        #expect(profile.clientProxy.roomsToAwait.contains("!owner-dm:spiral.md"))
    }

    /// The read of the agent's page runs slow: it gives up within its share of Message's deadline, and the pending
    /// invite from the agent opens rather than the person being told the chat couldn't open.
    @Test
    func aSlowReadOfThePageFallsBackInTimeAndOpensThePendingInvite() async throws {
        let profile = try await AgentProfile(AgentProfileMock.assistant.matrixUserID, ownerDM: .reachable)
        profile.viewModel.agentDMDeadline = .seconds(2)
        let read = RequestGate()
        profile.service.fetchAgentReadModelAgentIDClosure = { _ in
            await read.wait()
            return .failure(.serverError(status: 503))
        }
        profile.clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!other-dm:spiral.md") }
        profile.clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: "!owner-dm:spiral.md", name: "Anna", joinRequestType: .invite(inviter: AgentProfileMock.member(AgentProfileMock.assistant)),
                  isDirect: true, isJoined: false, membership: .invited)
        ])))
        
        try await profile.message(opens: "!owner-dm:spiral.md")
        
        #expect(profile.viewModel.context.viewState.bindings.alertInfo == nil)
        #expect(!profile.service.inviteOwnerToAgentDMAgentIDCalled)
        read.open()
    }
    
    @Test("Stopping the screen closes its open avatar preview at once")
    func stop() async throws {
        let viewModel = UserProfileScreenViewModel(userID: UserProfile.mockAlice.id,
                                                   isPresentedModally: false,
                                                   userSession: UserSessionMock(.init()),
                                                   analytics: AnalyticsServiceMock(.init()),
                                                   userIndicatorController: UserIndicatorControllerMock())
        let mediaPreviewItem = MediaPreviewItem(file: .unmanaged(url: .mockMXCAvatar), title: "Alice")
        viewModel.context.mediaPreviewItem = mediaPreviewItem
        
        let deferred = deferFulfillment(mediaPreviewItem.immediateDismissalPublisher) { _ in true }
        viewModel.stop()
        try await deferred.fulfill()
        
        #expect(viewModel.context.mediaPreviewItem == nil)
    }
}

// MARK: - An agent's profile

/// An agent's profile, with the person's two agents in the store and the agent's page read as `ownerDM` says.
@MainActor
private final class AgentProfile {
    enum OwnerDMRead {
        case reachable
        case unreachable
        case readFails
    }
    
    let viewModel: UserProfileScreenViewModel
    let clientProxy = ClientProxyMock(.init())
    let indicators = UserIndicatorControllerMock()
    let service: AgentPlatformServiceMock
    let store: AgentsStore
    private(set) var openedRooms: [String] = []
    private var cancellables = Set<AnyCancellable>()
    
    /// `spacesGate` holds the read of the person's spaces, so whose the agent is stays on its way until it opens.
    init(_ userID: String, ownerDM: OwnerDMRead, ownerDMRoomID: String? = nil, spacesGate: RequestGate? = nil) async throws {
        clientProxy.profileForReturnValue = .success(UserProfile(userID: userID, displayName: "An agent"))
        clientProxy.directRoomForUserIDReturnValue = .success(nil)
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        service = AgentProfileMock.configure(userSession)
        if let spacesGate {
            service.listMyAgentSpacesClosure = {
                await spacesGate.wait()
                return AgentProfileMock.spaces
            }
        }
        switch ownerDM {
        case .reachable, .unreachable:
            service.fetchAgentReadModelAgentIDReturnValue = .success(Self.assistantReadModel(ownerDMReachable: ownerDM == .reachable,
                                                                                             ownerDMRoomID: ownerDMRoomID))
        case .readFails:
            service.fetchAgentReadModelAgentIDReturnValue = .failure(.serverError(status: 503))
        }
        service.fetchAgentRoomsAgentIDReturnValue = .success([])
        store = try #require(userSession.agentsStore)
        viewModel = UserProfileScreenViewModel(userID: userID,
                                               isPresentedModally: false,
                                               userSession: userSession,
                                               analytics: AnalyticsServiceMock(.init()),
                                               userIndicatorController: indicators)
        viewModel.actionsPublisher
            .sink { [weak self] action in
                if case .openDirectChat(let roomID) = action {
                    self?.openedRooms.append(roomID)
                }
            }
            .store(in: &cancellables)
        
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.userProfile)) { $0 != nil }
        try await loaded.fulfill()
        guard spacesGate == nil else { return }
        let ownershipKnown = deferFulfillment(viewModel.context.observe(\.viewState.agentOwnership)) { ownership in
            if case .unknown = ownership { false } else { true }
        }
        try await ownershipKnown.fulfill()
    }
    
    /// Taps Message and waits for `roomID` to open.
    func message(opens roomID: String) async throws {
        let opened = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .openDirectChat(let opened) = action { opened == roomID } else { false }
        }
        viewModel.context.send(viewAction: .openDirectChat)
        try await opened.fulfill()
    }
    
    /// The server's next reads of the assistant's page say this of the owner DM.
    func readTheOwnerDM(reachable: Bool) {
        service.fetchAgentReadModelAgentIDReturnValue = .success(Self.assistantReadModel(ownerDMReachable: reachable))
    }
    
    /// Waits, at most a few seconds, until `condition` holds.
    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            try #require(ContinuousClock.now < deadline, "timed out")
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    
    private static func assistantReadModel(ownerDMReachable: Bool, ownerDMRoomID: String? = nil) -> AgentReadModel {
        let assistant = AgentProfileMock.assistant
        return AgentReadModel(agentID: assistant.agentID, matrixUserID: assistant.matrixUserID,
                              displayName: assistant.displayName, avatarMXC: nil,
                              kind: assistant.kind, visibility: assistant.visibility,
                              lifecycleState: assistant.lifecycleState, organizationID: "org-1",
                              roomCount: assistant.roomCount, activeToolCount: assistant.activeToolCount,
                              configVersionNumber: 1, persona: nil, ownerDMReachable: ownerDMReachable,
                              ownerDMRoomID: ownerDMRoomID)
    }
}

/// Holds a request until the test opens it.
final class RequestGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false
    
    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }
    
    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}
