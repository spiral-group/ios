//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AsyncAlgorithms
import Combine
import MatrixRustSDK
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct RoomDetailsScreenViewModelTests {
    var viewModel: RoomDetailsScreenViewModel!
    var roomProxyMock: JoinedRoomProxyMock!
    var notificationSettingsProxyMock: NotificationSettingsProxyMock!
    var context: RoomDetailsScreenViewModelType.Context {
        viewModel.context
    }
    
    var cancellables = Set<AnyCancellable>()
    
    init() {
        cancellables.removeAll()
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test"))
        notificationSettingsProxyMock = NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration())
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: notificationSettingsProxyMock,
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 344): the action row offers Join while a call is on, Call and Video otherwise.
    @Test(arguments: [(CallIntent?.some(.audio), true), (CallIntent?.some(.video), false), (nil, false)])
    mutating func anOngoingCallOffersJoin(intent: CallIntent?, isVoiceCall: Bool) async throws {
        try await setUpCallShortcuts(hasOngoingCall: true, intent: intent)
        
        #expect(context.viewState.shortcuts.contains(.joinCall(isVoiceCall: isVoiceCall)))
        #expect(!context.viewState.shortcuts.contains(.voiceCall))
        #expect(!context.viewState.shortcuts.contains(.videoCall))
    }
    
    @Test
    mutating func noCallOffersCallAndVideo() async throws {
        try await setUpCallShortcuts(hasOngoingCall: false)
        
        #expect(context.viewState.shortcuts.contains(.voiceCall))
        #expect(context.viewState.shortcuts.contains(.videoCall))
        #expect(context.viewState.shortcuts.compactMap(\.joinCallIsVoice).isEmpty)
    }
    
    /// The view disables this Join: the call is still shown.
    @Test
    mutating func anOngoingCallStaysShownWithoutThePowerToJoin() async throws {
        try await setUpCallShortcuts(hasOngoingCall: true, canJoinCall: false)
        
        #expect(context.viewState.shortcuts.compactMap(\.joinCallIsVoice) == [false])
        #expect(!context.viewState.canJoinCall)
    }
    
    @Test
    mutating func noCallOffersNothingWithoutThePowerToJoin() async throws {
        try await setUpCallShortcuts(hasOngoingCall: false, canJoinCall: false)
        
        #expect(!context.viewState.shortcuts.contains(.voiceCall))
        #expect(!context.viewState.shortcuts.contains(.videoCall))
        #expect(context.viewState.shortcuts.compactMap(\.joinCallIsVoice).isEmpty)
    }
    
    @Test
    mutating func leaveRoomTappedWhenPublic() async throws {
        let mockedMembers: [RoomMemberProxyMock] = [.mockBob, .mockAlice]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", members: mockedMembers, joinRule: .public))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        let deferred = deferFulfillment(context.observe(\.viewState.bindings.leaveRoomAlertItem)) { $0 != nil }
        
        context.send(viewAction: .processTapLeave)
        try await deferred.fulfill()
        
        #expect(context.viewState.bindings.leaveRoomAlertItem?.state == .public)
        #expect(context.viewState.bindings.leaveRoomAlertItem?.subtitle == L10n.leaveRoomAlertSubtitle)
    }
    
    @Test
    mutating func leaveRoomTappedWhenRoomNotPublic() async throws {
        let mockedMembers: [RoomMemberProxyMock] = [.mockBob, .mockAlice]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", members: mockedMembers))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        let deferred = deferFulfillment(context.observe(\.viewState.bindings.leaveRoomAlertItem)) { $0 != nil }
        
        context.send(viewAction: .processTapLeave)
        
        try await deferred.fulfill()
        
        #expect(context.viewState.bindings.leaveRoomAlertItem?.state == .private)
        #expect(context.viewState.bindings.leaveRoomAlertItem?.subtitle == L10n.leaveRoomAlertPrivateSubtitle)
    }
    
    @Test
    mutating func leaveRoomTappedWithLessThanTwoMembers() {
        let mockedMembers: [RoomMemberProxyMock] = [.mockAlice]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", members: mockedMembers))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        context.send(viewAction: .processTapLeave)
        #expect(context.leaveRoomAlertItem?.state == .empty)
        #expect(context.leaveRoomAlertItem?.subtitle == L10n.leaveRoomAlertEmptySubtitle)
    }
    
    @Test
    func leaveRoomSuccess() async throws {
        roomProxyMock.leaveRoomClosure = {
            .success(())
        }
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            switch action {
            case .leftRoom:
                return true
            default:
                return false
            }
        }
        
        context.send(viewAction: .confirmLeave)
        
        try await deferred.fulfill()
        
        #expect(roomProxyMock.leaveRoomCallsCount == 1)
    }
    
    @Test
    func leaveRoomError() async throws {
        try await confirmation("leaveRoomError") { confirm in
            roomProxyMock.leaveRoomClosure = {
                defer {
                    confirm()
                }
                return .failure(.sdkError(ClientProxyMockError.generic))
            }
            
            let deferred = deferFulfillment(context.observe(\.alertInfo)) { $0 != nil }
            context.send(viewAction: .confirmLeave)
            try await deferred.fulfill()
        }
        
        #expect(roomProxyMock.leaveRoomCallsCount == 1)
    }
    
    @Test
    mutating func initialDMDetailsState() async throws {
        let recipient = RoomMemberProxyMock.mockDan
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, recipient]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: true, isEncrypted: true, members: mockedMembers))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0 != nil }
        
        try await deferred.fulfill()
        
        #expect(context.viewState.dmRecipientInfo?.member == RoomMemberDetails(withProxy: recipient))
    }
    
    @Test
    mutating func dmRecipientUsesRoomHeroInsteadOfLeftAgent() async throws {
        let recipient = RoomMemberProxyMock(with: .init(userID: "@bob:spiral.md",
                                                        displayName: "Bob",
                                                        membership: .join))
        let leftAgent = RoomMemberProxyMock(with: .init(userID: "@assistant-alice:example.org",
                                                        displayName: "Assistant",
                                                        membership: .leave))
        roomProxyMock = JoinedRoomProxyMock(.init(id: "!WHlYHuBYYEXNYFveuw:spiral.md",
                                                  name: "Bob",
                                                  isDirect: true,
                                                  members: [.mockMe, leftAgent, recipient],
                                                  heroes: [recipient]))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock))

        let deferredRecipient = deferFulfillment(context.observe(\.viewState.dmRecipientInfo)) { $0?.member.id == recipient.userID }
        try await deferredRecipient.fulfill()

        #expect(context.viewState.dmRecipientInfo?.member.id == recipient.userID)
        let expectedShareURL = try #require(URL(string: "https://spiral.md/@bob"))
        #expect(context.viewState.shortcuts.contains(.share(link: expectedShareURL)))

        let deferredAction = deferFulfillment(viewModel.actions) { action in
            guard case .requestRecipientDetailsPresentation(let userID) = action else { return false }
            return userID == recipient.userID
        }
        context.send(viewAction: .processTapRecipientProfile)
        try await deferredAction.fulfill()
    }

    @Test
    mutating func dmRecipientFallsBackToOnlyActiveMember() async throws {
        let recipient = RoomMemberProxyMock.mockDan
        let leftAgent = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org",
                                                        membership: .leave))
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Dan",
                                                  isDirect: true,
                                                  members: [.mockMe, leftAgent, recipient]))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock))

        let deferredRecipient = deferFulfillment(context.observe(\.viewState.dmRecipientInfo)) { $0 != nil }
        try await deferredRecipient.fulfill()

        #expect(context.viewState.dmRecipientInfo?.member.id == recipient.userID)
    }

    @Test
    mutating func dmRecipientRemainsNilWhenActiveMembersAreAmbiguous() async throws {
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, .mockAlice, .mockBob]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Ambiguous DM",
                                                  isDirect: true,
                                                  members: mockedMembers))
        let roomInfo = try #require(roomProxyMock.infoPublisher.value as? RoomInfoProxyMock)
        roomInfo.isDM = true
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock))

        let deferredOwner = deferFulfillment(context.observe(\.viewState.accountOwner)) { $0 != nil }
        try await deferredOwner.fulfill()

        #expect(context.viewState.dmRecipientInfo == nil)
    }

    @Test
    mutating func ignoreSuccess() async throws {
        let recipient = RoomMemberProxyMock.mockDan
        
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, recipient]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: true, isEncrypted: true, members: mockedMembers))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferredRecipient = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0 != nil }
        
        try await deferredRecipient.fulfill()
        
        #expect(context.viewState.dmRecipientInfo?.member == RoomMemberDetails(withProxy: recipient))
        
        let deferredIgnored = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0?.member.isIgnored == true }
        
        context.send(viewAction: .ignoreConfirmed)
        
        try await deferredIgnored.fulfill()
    }
    
    @Test
    mutating func ignoreFailure() async throws {
        let recipient = RoomMemberProxyMock.mockDan
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, recipient]
        let clientProxy = ClientProxyMock(.init())
        clientProxy.ignoreUserReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: true, isEncrypted: true, members: mockedMembers))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferredRecipient = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0 != nil }
        
        try await deferredRecipient.fulfill()
        
        #expect(context.viewState.dmRecipientInfo?.member == RoomMemberDetails(withProxy: recipient))
        
        let deferredAlert = deferFulfillment(context.observe(\.alertInfo)) { $0 != nil }
        
        context.send(viewAction: .ignoreConfirmed)
        
        try await deferredAlert.fulfill()
        
        #expect(context.viewState.dmRecipientInfo?.member.isIgnored == false)
        #expect(context.alertInfo != nil)
    }
    
    /// AGENT-PLATFORM (walk F2): a members update read before the block
    /// arrives after it; the row keeps reading "Unblock".
    @Test
    mutating func aMembersUpdateReadBeforeABlockDoesNotUndoIt() async throws {
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([RoomMemberProxyMock.mockMe, RoomMemberProxyMock.mockDan])
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: true, isEncrypted: true, members: [.mockMe, .mockDan]))
        roomProxyMock.membersPublisher = members.asCurrentValuePublisher()
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock))
        try await deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0 != nil }.fulfill()
        
        let deferredProcessing = deferFulfillment(viewModel.context.observe(\.viewState.isProcessingIgnoreRequest),
                                                  transitionValues: [true, false])
        context.send(viewAction: .ignoreConfirmed)
        try await deferredProcessing.fulfill()
        #expect(context.viewState.dmRecipientInfo?.member.isIgnored == true)
        
        let staleDan = RoomMemberProxyMock(with: .init(userID: RoomMemberProxyMock.mockDan.userID, displayName: "Dan, renamed", membership: .join))
        let deferredUpdate = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0?.member.name == "Dan, renamed" }
        members.send([RoomMemberProxyMock.mockMe, staleDan])
        try await deferredUpdate.fulfill()
        
        #expect(context.viewState.dmRecipientInfo?.member.isIgnored == true)
    }
    
    /// AGENT-PLATFORM (walk F2): a block made elsewhere shows here.
    @Test
    mutating func theIgnoredListFlipsTheRow() async throws {
        let ignoredUsers = CurrentValueSubject<[String]?, Never>([])
        let clientProxy = ClientProxyMock(.init())
        clientProxy.ignoredUsersPublisher = ignoredUsers.asCurrentValuePublisher()
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: true, isEncrypted: true, members: [.mockMe, .mockDan]))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock))
        try await deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0 != nil }.fulfill()
        #expect(context.viewState.dmRecipientInfo?.member.isIgnored == false)
        
        let blocked = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0?.member.isIgnored == true }
        ignoredUsers.send([RoomMemberProxyMock.mockDan.userID])
        try await blocked.fulfill()
        
        let unblocked = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0?.member.isIgnored == false }
        ignoredUsers.send([])
        try await unblocked.fulfill()
    }
    
    @Test
    mutating func unignoreSuccess() async throws {
        let recipient = RoomMemberProxyMock.mockIgnored
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, recipient]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: true, isEncrypted: true, members: mockedMembers))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferredRecipient = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0 != nil }
        
        try await deferredRecipient.fulfill()
        
        #expect(context.viewState.dmRecipientInfo?.member == RoomMemberDetails(withProxy: recipient))
        
        let deferredUnignored = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0?.member.isIgnored == false }
        
        context.send(viewAction: .unignoreConfirmed)
        
        try await deferredUnignored.fulfill()
    }
    
    @Test
    mutating func unignoreFailure() async throws {
        let recipient = RoomMemberProxyMock.mockIgnored
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, recipient]
        let clientProxy = ClientProxyMock(.init())
        clientProxy.unignoreUserReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: true, isEncrypted: true, members: mockedMembers))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferredRecipient = deferFulfillment(viewModel.context.observe(\.viewState.dmRecipientInfo)) { $0 != nil }
        
        try await deferredRecipient.fulfill()
        
        #expect(context.viewState.dmRecipientInfo?.member == RoomMemberDetails(withProxy: recipient))
        
        let deferredAlert = deferFulfillment(context.observe(\.alertInfo)) { $0 != nil }
        
        context.send(viewAction: .unignoreConfirmed)
        
        try await deferredAlert.fulfill()
        
        #expect(context.viewState.dmRecipientInfo?.member.isIgnored == true)
        #expect(context.alertInfo != nil)
    }
    
    @Test
    mutating func cannotInvitePeople() async {
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, .mockAlice]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test",
                                                  members: mockedMembers,
                                                  joinRule: .public,
                                                  powerLevelsConfiguration: .init(canUserInvite: false)))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        _ = await context.observe(\.viewState).debounce(for: .milliseconds(100)).first()
        
        #expect(!context.viewState.canInviteUsers)
    }
    
    @Test
    mutating func invitePeople() async {
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, .mockBob, .mockAlice]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", members: mockedMembers, joinRule: .public))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        _ = await context.observe(\.viewState).debounce(for: .milliseconds(100)).first()
        
        #expect(context.viewState.canInviteUsers)
        
        var callbackCorrectlyCalled = false
        viewModel.actions
            .sink { action in
                switch action {
                case .requestInvitePeoplePresentation:
                    callbackCorrectlyCalled = true
                default:
                    callbackCorrectlyCalled = false
                }
            }
            .store(in: &cancellables)
        
        context.send(viewAction: .processTapInvite)
        await Task.yield()
        #expect(callbackCorrectlyCalled)
    }
    
    @Test
    mutating func canEditAvatar() async {
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, .mockBob, .mockAlice]
        
        let configuration = JoinedRoomProxyMockConfiguration(name: "Test",
                                                             isDirect: false,
                                                             members: mockedMembers)
        
        roomProxyMock = JoinedRoomProxyMock(configuration)
        
        let powerLevelsProxyMock = RoomPowerLevelsProxyMock(.init())
        powerLevelsProxyMock.canOwnUserSendStateEventClosure = { event in
            event == .roomAvatar
        }
        
        let roomInfoProxyMock = RoomInfoProxyMock(configuration)
        roomInfoProxyMock.powerLevels = powerLevelsProxyMock
        roomProxyMock.infoPublisher = CurrentValueSubject(roomInfoProxyMock).asCurrentValuePublisher()
        
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        _ = await context.observe(\.viewState).debounce(for: .milliseconds(100)).first()
        
        #expect(context.viewState.canEditRoomAvatar)
        #expect(!context.viewState.canEditRoomName)
        #expect(!context.viewState.canEditRoomTopic)
        #expect(context.viewState.canEditBaseInfo)
    }
    
    @Test
    mutating func canEditName() async {
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, .mockBob, .mockAlice]
        
        let configuration = JoinedRoomProxyMockConfiguration(name: "Test",
                                                             isDirect: false,
                                                             members: mockedMembers)
        
        roomProxyMock = JoinedRoomProxyMock(configuration)
        
        let powerLevelsProxyMock = RoomPowerLevelsProxyMock(.init())
        powerLevelsProxyMock.canOwnUserSendStateEventClosure = { event in
            event == .roomName
        }
        
        let roomInfoProxyMock = RoomInfoProxyMock(configuration)
        roomInfoProxyMock.powerLevels = powerLevelsProxyMock
        roomProxyMock.infoPublisher = CurrentValueSubject(roomInfoProxyMock).asCurrentValuePublisher()
        
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        _ = await context.observe(\.viewState).debounce(for: .milliseconds(100)).first()
        
        #expect(!context.viewState.canEditRoomAvatar)
        #expect(context.viewState.canEditRoomName)
        #expect(!context.viewState.canEditRoomTopic)
        #expect(context.viewState.canEditBaseInfo)
    }
    
    @Test
    mutating func canEditTopic() async {
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, .mockBob, .mockAlice]
        
        let configuration = JoinedRoomProxyMockConfiguration(name: "Test",
                                                             isDirect: false,
                                                             members: mockedMembers)
        
        roomProxyMock = JoinedRoomProxyMock(configuration)
        
        let powerLevelsProxyMock = RoomPowerLevelsProxyMock(.init())
        powerLevelsProxyMock.canOwnUserSendStateEventClosure = { event in
            event == .roomTopic
        }
        
        let roomInfoProxyMock = RoomInfoProxyMock(configuration)
        roomInfoProxyMock.powerLevels = powerLevelsProxyMock
        roomProxyMock.infoPublisher = CurrentValueSubject(roomInfoProxyMock).asCurrentValuePublisher()
        
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        _ = await context.observe(\.viewState).debounce(for: .milliseconds(100)).first()
        
        #expect(!context.viewState.canEditRoomAvatar)
        #expect(!context.viewState.canEditRoomName)
        #expect(context.viewState.canEditRoomTopic)
        #expect(context.viewState.canEditBaseInfo)
    }
    
    @Test
    mutating func cannotEditRoom() async {
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, .mockBob, .mockAlice]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: false, members: mockedMembers))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        _ = await context.observe(\.viewState).debounce(for: .milliseconds(100)).first()
        
        #expect(!context.viewState.canEditRoomAvatar)
        #expect(!context.viewState.canEditRoomName)
        #expect(!context.viewState.canEditRoomTopic)
        #expect(!context.viewState.canEditBaseInfo)
    }
    
    @Test
    mutating func cannotEditDirectRoom() async {
        let mockedMembers: [RoomMemberProxyMock] = [.mockMeAdmin, .mockBob, .mockAlice]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: true, members: mockedMembers))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: NotificationSettingsProxyMock(with: NotificationSettingsProxyMockConfiguration()),
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        _ = await context.observe(\.viewState).debounce(for: .milliseconds(100)).first()
        
        #expect(!context.viewState.canEditBaseInfo)
    }
    
    // MARK: - Notifications
    
    @Test
    mutating func notificationLoadingSettingsFailure() async throws {
        notificationSettingsProxyMock.getNotificationSettingsRoomIdIsEncryptedIsOneToOneThrowableError = NotificationSettingsError.Generic(msg: "error")
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: notificationSettingsProxyMock,
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        var deferred = deferFulfillment(context.observe(\.viewState.notificationSettingsState)) { $0.isError }
        
        try await deferred.fulfill()
        
        notificationSettingsProxyMock.callbacks.send(.settingsDidChange)
        
        deferred = deferFulfillment(context.observe(\.viewState.notificationSettingsState)) { $0.isError }
        
        try await deferred.fulfill()
        
        let expectedAlertInfo = AlertInfo(id: RoomDetailsScreenErrorType.alert,
                                          title: L10n.commonError,
                                          message: L10n.screenRoomDetailsErrorLoadingNotificationSettings)
        #expect(context.viewState.bindings.alertInfo?.id == expectedAlertInfo.id)
        #expect(context.viewState.bindings.alertInfo?.title == expectedAlertInfo.title)
        #expect(context.viewState.bindings.alertInfo?.message == expectedAlertInfo.message)
    }
    
    @Test
    func notificationDefaultMode() async throws {
        notificationSettingsProxyMock.getNotificationSettingsRoomIdIsEncryptedIsOneToOneReturnValue = RoomNotificationSettingsProxyMock(with: .init(mode: .allMessages, isDefault: true))
        
        let deferred = deferFulfillment(context.observe(\.viewState.notificationSettingsState)) { $0.isLoaded }
        
        notificationSettingsProxyMock.callbacks.send(.settingsDidChange)
        try await deferred.fulfill()
        
        #expect(context.viewState.notificationSettingsState.label == "Default")
    }
    
    @Test
    func notificationCustomMode() async throws {
        notificationSettingsProxyMock.getNotificationSettingsRoomIdIsEncryptedIsOneToOneReturnValue = RoomNotificationSettingsProxyMock(with: .init(mode: .allMessages, isDefault: false))
        
        let deferred = deferFulfillment(context.observe(\.viewState.notificationSettingsState)) { $0.isCustom }
        
        notificationSettingsProxyMock.callbacks.send(.settingsDidChange)
        try await deferred.fulfill()
        
        #expect(context.viewState.notificationSettingsState.label == "Custom")
    }
    
    @Test
    func notificationRoomMuted() async throws {
        notificationSettingsProxyMock.getNotificationSettingsRoomIdIsEncryptedIsOneToOneReturnValue = RoomNotificationSettingsProxyMock(with: .init(mode: .mute, isDefault: false))
        
        let deferred = deferFulfillment(context.observe(\.viewState.notificationSettingsState)) { $0.isLoaded }
        
        notificationSettingsProxyMock.callbacks.send(.settingsDidChange)
        try await deferred.fulfill()
        
        _ = await context.observe(\.viewState).debounce(for: .milliseconds(100)).first()
        
        #expect(context.viewState.notificationShortcutButtonTitle == L10n.commonUnmute)
        #expect(context.viewState.notificationShortcutButtonIcon == \.notificationsOff)
    }
    
    @Test
    func notificationRoomNotMuted() async throws {
        notificationSettingsProxyMock.getNotificationSettingsRoomIdIsEncryptedIsOneToOneReturnValue = RoomNotificationSettingsProxyMock(with: .init(mode: .mentionsAndKeywordsOnly, isDefault: false))
        
        let deferred = deferFulfillment(context.observe(\.viewState.notificationSettingsState)) { $0.isLoaded }
        
        notificationSettingsProxyMock.callbacks.send(.settingsDidChange)
        try await deferred.fulfill()
        
        #expect(context.viewState.notificationShortcutButtonTitle == L10n.commonMute)
        #expect(context.viewState.notificationShortcutButtonIcon == \.notifications)
    }
    
    @Test
    func unmuteTappedFailure() async throws {
        try await notificationRoomMuted()
        
        try await confirmation("unmuteTappedFailure") { confirm in
            notificationSettingsProxyMock.unmuteRoomRoomIdIsEncryptedIsOneToOneClosure = { _, _, _ in
                defer {
                    confirm()
                }
                throw NotificationSettingsError.Generic(msg: "unmute error")
            }
            context.send(viewAction: .processToggleMuteNotifications)
            try await deferFulfillment(context.observe(\.alertInfo)) { $0 != nil }.fulfill()
        }
        
        #expect(!context.viewState.isProcessingMuteToggleAction)
        #expect(context.viewState.notificationShortcutButtonTitle == L10n.commonUnmute)
        
        let expectedAlertInfo = AlertInfo(id: RoomDetailsScreenErrorType.alert,
                                          title: L10n.commonError,
                                          message: L10n.screenRoomDetailsErrorUnmuting)
        
        #expect(context.viewState.bindings.alertInfo?.id == expectedAlertInfo.id)
        #expect(context.viewState.bindings.alertInfo?.title == expectedAlertInfo.title)
        #expect(context.viewState.bindings.alertInfo?.message == expectedAlertInfo.message)
    }
    
    @Test
    func muteTappedFailure() async throws {
        try await notificationRoomNotMuted()
        
        try await confirmation("muteTappedFailure") { confirm in
            notificationSettingsProxyMock.setNotificationModeRoomIdModeClosure = { _, _ in
                defer {
                    confirm()
                }
                throw NotificationSettingsError.Generic(msg: "mute error")
            }
            
            let deferred = deferFulfillment(context.observe(\.alertInfo)) { $0 != nil }
            context.send(viewAction: .processToggleMuteNotifications)
            try await deferred.fulfill()
        }
        
        #expect(!context.viewState.isProcessingMuteToggleAction)
        #expect(context.viewState.notificationShortcutButtonTitle == L10n.commonMute)
        
        let expectedAlertInfo = AlertInfo(id: RoomDetailsScreenErrorType.alert,
                                          title: L10n.commonError,
                                          message: L10n.screenRoomDetailsErrorMuting)
        
        #expect(context.viewState.bindings.alertInfo?.id == expectedAlertInfo.id)
        #expect(context.viewState.bindings.alertInfo?.title == expectedAlertInfo.title)
        #expect(context.viewState.bindings.alertInfo?.message == expectedAlertInfo.message)
    }
    
    @Test
    func muteTapped() async throws {
        try await notificationRoomNotMuted()
        
        try await confirmation("muteTapped") { confirm in
            notificationSettingsProxyMock.setNotificationModeRoomIdModeClosure = { [weak notificationSettingsProxyMock] _, mode in
                notificationSettingsProxyMock?.getNotificationSettingsRoomIdIsEncryptedIsOneToOneReturnValue = RoomNotificationSettingsProxyMock(with: .init(mode: mode, isDefault: false))
                confirm()
            }
            
            let deferred = deferFulfillment(context.observe(\.viewState.isProcessingMuteToggleAction),
                                            transitionValues: [false, true, false])
            context.send(viewAction: .processToggleMuteNotifications)
            try await deferred.fulfill()
        }
        
        let deferred = deferFulfillment(context.observe(\.viewState.notificationSettingsState)) { state in
            switch state {
            case .loaded(settings: let settings): settings.mode == .mute
            default: false
            }
        }
        
        notificationSettingsProxyMock.callbacks.send(.settingsDidChange)
        try await deferred.fulfill()
        
        if case .loaded(let newNotificationSettingsState) = viewModel.state.notificationSettingsState {
            #expect(!newNotificationSettingsState.isDefault)
            #expect(newNotificationSettingsState.mode == .mute)
        } else {
            Issue.record("invalid state")
        }
    }
    
    @Test
    func unmuteTapped() async throws {
        try await notificationRoomMuted()
        
        try await confirmation("unmuteTapped") { confirm in
            notificationSettingsProxyMock.unmuteRoomRoomIdIsEncryptedIsOneToOneClosure = { [weak notificationSettingsProxyMock] _, _, _ in
                notificationSettingsProxyMock?.getNotificationSettingsRoomIdIsEncryptedIsOneToOneReturnValue = RoomNotificationSettingsProxyMock(with: .init(mode: .allMessages, isDefault: false))
                confirm()
            }
            
            let deferred = deferFulfillment(context.observe(\.viewState.isProcessingMuteToggleAction),
                                            transitionValues: [false, true, false])
            context.send(viewAction: .processToggleMuteNotifications)
            try await deferred.fulfill()
        }
        
        let deferred = deferFulfillment(context.observe(\.viewState.notificationSettingsState)) { state in
            switch state {
            case .loaded(settings: let settings): settings.mode == .allMessages
            default: false
            }
        }
        
        notificationSettingsProxyMock.callbacks.send(.settingsDidChange)
        try await deferred.fulfill()
        
        if case .loaded(let newNotificationSettingsState) = viewModel.state.notificationSettingsState {
            #expect(!newNotificationSettingsState.isDefault)
            #expect(newNotificationSettingsState.mode == .allMessages)
        } else {
            Issue.record("invalid state")
        }
    }
    
    // MARK: - Knock Requests
    
    @Test
    mutating func knockRequestsCounter() async throws {
        let mockedRequests: [KnockRequestProxyMock] = [.init(), .init()]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: false, knockRequestsState: .loaded(mockedRequests), joinRule: .knock))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: notificationSettingsProxyMock,
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferred = deferFulfillment(context.observe(\.viewState)) { state in
            state.knockRequestsCount == 2 && state.canSeeKnockingRequests
        }
        try await deferred.fulfill()
        
        let deferredAction = deferFulfillment(viewModel.actions) { $0 == .displayKnockingRequests }
        context.send(viewAction: .processTapRequestsToJoin)
        try await deferredAction.fulfill()
    }
    
    @Test
    mutating func knockRequestsCounterIsLoading() async throws {
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: false, knockRequestsState: .loading, joinRule: .knock))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: notificationSettingsProxyMock,
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferred = deferFulfillment(context.observe(\.viewState)) { state in
            state.knockRequestsCount == 0 && state.canSeeKnockingRequests
        }
        
        try await deferred.fulfill()
    }
    
    @Test
    mutating func knockRequestsCounterIsNotShownIfNoPermissions() async throws {
        let mockedRequests: [KnockRequestProxyMock] = [.init(), .init()]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test",
                                                  isDirect: false,
                                                  knockRequestsState: .loaded(mockedRequests),
                                                  joinRule: .knock,
                                                  powerLevelsConfiguration: .init(canUserInvite: false)))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: notificationSettingsProxyMock,
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferred = deferFulfillment(context.observe(\.viewState)) { state in
            state.knockRequestsCount == 2 &&
                state.dmRecipientInfo == nil &&
                !state.canSeeKnockingRequests &&
                !state.canInviteUsers
        }
        
        try await deferred.fulfill()
    }
    
    @Test
    mutating func knockRequestsCounterIsNotShownIfDM() async throws {
        let mockedRequests: [KnockRequestProxyMock] = [.init(), .init()]
        let mockedMembers: [RoomMemberProxyMock] = [.mockMe, .mockAlice]
        roomProxyMock = JoinedRoomProxyMock(.init(name: "Test", isDirect: true, members: mockedMembers, knockRequestsState: .loaded(mockedRequests), joinRule: .knock))
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: notificationSettingsProxyMock,
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferred = deferFulfillment(context.observe(\.viewState)) { state in
            state.knockRequestsCount == 2 &&
                !state.canSeeKnockingRequests &&
                state.dmRecipientInfo != nil &&
                state.canInviteUsers
        }
        
        try await deferred.fulfill()
    }
    
    // MARK: - History Sharing
    
    @Test
    mutating func historySharingPillDisplayed() async throws {
        let configuration = JoinedRoomProxyMockConfiguration(historyVisibility: .shared)
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(configuration))
        let roomProxyMock = JoinedRoomProxyMock(configuration)
        roomProxyMock.infoPublisher = infoSubject.asCurrentValuePublisher()
        
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: notificationSettingsProxyMock,
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                                permalinkBuilder: .mock))
        
        let deferredShared = deferFulfillment(context.observe(\.viewState),
                                              message: "The pill should be shown for rooms with shared history visibility") { state in
            state.details.historySharingState == .shared
        }
        try await deferredShared.fulfill()
    }
    
    // MARK: - People without this server's agents (1.0.4)
    
    @Test("People and the header count leave out the agents the member hint names; the Agents row still has them")
    mutating func peopleLeaveOutHintedAgents() async throws {
        let assistant = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", displayName: "Me · assistant", membership: .join, isServiceMember: true))
        let agent = RoomMemberProxyMock(with: .init(userID: "@agent-acme-1:matrix.org", displayName: "Acme", membership: .join, isServiceMember: true))
        let userSession = UserSessionMock(.init())
        let service = AgentProfileMock.configure(userSession)
        service.fetchRoomToolsRoomIDReturnValue = .success(.init(roomID: "!people:matrix.org", agents: [
            RoomToolAgentEntry(agentID: "mine", matrixUserID: assistant.userID, displayName: "Me · assistant", ownerUserID: RoomMemberProxyMock.mockMe.userID, isMine: true, tools: []),
            RoomToolAgentEntry(agentID: "acme", matrixUserID: agent.userID, displayName: "Acme", ownerUserID: nil, isMine: false, tools: [])
        ]))
        try await setUpPeople(members: [.mockMe, .mockAlice, .mockBob, assistant, agent], userSession: userSession)
        
        #expect(context.viewState.joinedPeopleCount == 3)
        #expect(context.viewState.joinedMembersCount == 5, "leaving still sees everyone who's joined")
        try await deferFulfillment(context.observe(\.viewState.agentsCount)) { $0 == 2 }.fulfill()
        #expect(context.viewState.showsAgentsRow)
    }
    
    @Test("The Agents row counts what its screen lists: the joined agents and those still invited")
    mutating func agentsRowCountsPendingAgents() async throws {
        let assistant = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", displayName: "Me · assistant", membership: .join))
        let pending = RoomMemberProxyMock(with: .init(userID: "@agent-acme-1:matrix.org", displayName: "Acme", membership: .invite))
        let userSession = UserSessionMock(.init())
        let service = AgentProfileMock.configure(userSession)
        service.fetchRoomToolsRoomIDReturnValue = .success(.init(roomID: "!people:matrix.org", agents: [
            RoomToolAgentEntry(agentID: "mine", matrixUserID: assistant.userID, displayName: "Me · assistant", ownerUserID: RoomMemberProxyMock.mockMe.userID, isMine: true, tools: [])
        ]))
        // The platform lists the assistant joined before the members hear of its join: it counts once.
        let stillInvitedAssistant = RoomMemberProxyMock(with: .init(userID: assistant.userID, displayName: "Me · assistant", membership: .invite))
        try await setUpPeople(members: [.mockMe, .mockAlice, stillInvitedAssistant, pending], userSession: userSession)
        
        try await deferFulfillment(context.observe(\.viewState.agentsCount)) { $0 == 2 }.fulfill()
        #expect(context.viewState.agentsCount == 2)
    }
    
    @Test("The Agents row leaves out a pending agent whose owner couldn't be read, as its screen does")
    mutating func agentsRowLeavesOutPendingAgentsOfUnknownOwner() async throws {
        let assistant = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", displayName: "Me · assistant", membership: .join))
        let pending = RoomMemberProxyMock(with: .init(userID: "@agent-acme-1:matrix.org", displayName: "Acme", membership: .invite))
        let userSession = UserSessionMock(.init())
        let service = AgentProfileMock.configure(userSession, spacesRead: .fails)
        service.fetchRoomToolsRoomIDReturnValue = .success(.init(roomID: "!people:matrix.org", agents: [
            RoomToolAgentEntry(agentID: "mine", matrixUserID: assistant.userID, displayName: "Me · assistant", ownerUserID: RoomMemberProxyMock.mockMe.userID, isMine: true, tools: [])
        ]))
        try await setUpPeople(members: [.mockMe, .mockAlice, assistant, pending], userSession: userSession)
        
        try await deferFulfillment(context.observe(\.viewState.agentsCount)) { $0 == 1 }.fulfill()
        #expect(service.listMyAgentSpacesCalled, "the row reads whose the pending agent is, as the screen does")
        try await Task.sleep(for: .milliseconds(200))
        #expect(context.viewState.agentsCount == 1, "the screen lists the pending agent only once it knows whose it is")
    }
    
    @Test("The Agents row shows no number while it reads whose a pending agent is, rather than one less and then a jump")
    mutating func agentsRowWaitsForPendingAgentsOwner() async throws {
        let assistant = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", displayName: "Me · assistant", membership: .join))
        let pending = RoomMemberProxyMock(with: .init(userID: "@agent-acme-1:matrix.org", displayName: "Acme", membership: .invite))
        let userSession = UserSessionMock(.init())
        let service = AgentProfileMock.configure(userSession, spacesRead: .hangs)
        service.fetchRoomToolsRoomIDReturnValue = .success(.init(roomID: "!people:matrix.org", agents: [
            RoomToolAgentEntry(agentID: "mine", matrixUserID: assistant.userID, displayName: "Me · assistant", ownerUserID: RoomMemberProxyMock.mockMe.userID, isMine: true, tools: [])
        ]))
        try await setUpPeople(members: [.mockMe, .mockAlice, assistant, pending], userSession: userSession)
        
        let store = try #require(userSession.agentsStore)
        // The room's agents have been read (the spaces never answer): without them the row would have no number anyway.
        for _ in 0..<200 where store.value(.roomTools(roomID: "!people:matrix.org"))?.roomTools == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.value(.roomTools(roomID: "!people:matrix.org"))?.roomTools?.agents.count == 1)
        try await Task.sleep(for: .milliseconds(100)) // the row has heard of it
        #expect(service.listMyAgentSpacesCalled)
        #expect(context.viewState.agentsCount == nil)
    }
    
    @Test("A members update after the screen stopped doesn't start reading the spaces")
    mutating func agentsRowStopsShowingTheSpaces() async throws {
        let pending = RoomMemberProxyMock(with: .init(userID: "@agent-acme-1:matrix.org", displayName: "Acme", membership: .invite))
        let userSession = UserSessionMock(.init())
        let service = AgentProfileMock.configure(userSession)
        let membersSubject = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([RoomMemberProxyMock.mockMe, RoomMemberProxyMock.mockAlice])
        try await setUpPeople(members: [.mockMe, .mockAlice], userSession: userSession, membersSubject: membersSubject)
        
        viewModel.stop()
        membersSubject.send([RoomMemberProxyMock.mockMe, RoomMemberProxyMock.mockAlice, pending])
        try await Task.sleep(for: .milliseconds(200))
        #expect(!service.listMyAgentSpacesCalled)
    }
    
    @Test("Another server's agent, and a person named like one, count under People")
    mutating func peopleCountOtherServersAgents() async throws {
        let foreignAgent = RoomMemberProxyMock(with: .init(userID: "@agent-x:example.org", displayName: "X", membership: .join))
        let foreignAssistant = RoomMemberProxyMock(with: .init(userID: "@assistant-carol:example.org", displayName: "Carol · assistant", membership: .join))
        try await setUpPeople(members: [.mockMe, .mockAlice, foreignAgent, foreignAssistant])
        
        #expect(context.viewState.joinedPeopleCount == 4)
    }
    
    @Test("An agent's identity warning doesn't light People, which no longer lists it; a person's does", arguments: [false, true])
    mutating func peopleWarningIsForPeopleOnly(personHasViolation: Bool) async throws {
        let assistant = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", membership: .join, isServiceMember: true))
        let clientProxy = ClientProxyMock(.init())
        clientProxy.userIdentityForFallBackToServerClosure = { userID, _ in
            let isViolation = userID == assistant.userID || (personHasViolation && userID == RoomMemberProxyMock.mockAlice.userID)
            return .success(UserIdentityProxyMock(.init(verificationState: isViolation ? .verificationViolation : .verified)))
        }
        try await setUpPeople(members: [.mockMe, .mockAlice, assistant], userSession: UserSessionMock(.init(clientProxy: clientProxy)))
        
        try await deferFulfillment(context.observe(\.viewState.hasMemberIdentityVerificationStateViolations)) { $0 == personHasViolation }.fulfill()
        try await Task.sleep(for: .milliseconds(200)) // every member read has had its turn
        #expect(context.viewState.hasMemberIdentityVerificationStateViolations == personHasViolation)
        #expect(!clientProxy.userIdentityForFallBackToServerReceivedInvocations.contains { $0.userID == assistant.userID })
    }
    
    @Test("People counts the agent until its member hint arrives, then leaves it out")
    mutating func peopleCountFollowsTheHint() async throws {
        let assistant = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", membership: .join))
        let members: [RoomMemberProxyMock] = [.mockMe, .mockAlice, .mockBob, assistant]
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(JoinedRoomProxyMockConfiguration(members: members)))
        try await setUpPeople(members: members, infoSubject: infoSubject)
        #expect(context.viewState.joinedPeopleCount == 4)
        
        let deferred = deferFulfillment(context.observe(\.viewState.joinedPeopleCount)) { $0 == 3 }
        let hinted = RoomInfoProxyMock(JoinedRoomProxyMockConfiguration(members: members))
        hinted.activeServiceMembersCount = 1
        hinted.serviceMembers = [assistant.userID]
        infoSubject.send(hinted)
        try await deferred.fulfill()
    }
    
    // MARK: - Private
    
    /// AGENT-PLATFORM (1.0.4): a group whose members are read.
    private mutating func setUpPeople(members: [RoomMemberProxyMock],
                                      userSession: UserSessionMock = UserSessionMock(.init()),
                                      membersSubject: CurrentValueSubject<[RoomMemberProxyProtocol], Never>? = nil,
                                      infoSubject: CurrentValueSubject<RoomInfoProxyProtocol, Never>? = nil) async throws {
        roomProxyMock = JoinedRoomProxyMock(.init(id: "!people:matrix.org", name: "People", members: members))
        if let membersSubject {
            roomProxyMock.membersPublisher = membersSubject.asCurrentValuePublisher()
        }
        if let infoSubject {
            roomProxyMock.infoPublisher = infoSubject.asCurrentValuePublisher()
        }
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: userSession,
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: notificationSettingsProxyMock,
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock))
        if membersSubject == nil {
            try await deferFulfillment(context.observe(\.viewState.accountOwner)) { $0 != nil }.fulfill()
        }
    }
    
    /// AGENT-PLATFORM (Brief 0083): the mock's `hasOngoingCall` defaults to `true`, so every test here says which.
    private mutating func setUpCallShortcuts(hasOngoingCall: Bool, intent: CallIntent? = nil, canJoinCall: Bool = true) async throws {
        let configuration = JoinedRoomProxyMockConfiguration(name: "Calls",
                                                             hasOngoingCall: hasOngoingCall,
                                                             powerLevelsConfiguration: .init(canUserJoinCall: canJoinCall))
        let roomInfo = RoomInfoProxyMock(configuration)
        roomInfo.activeRoomCallIntent = intent
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(roomInfo)
        roomProxyMock = JoinedRoomProxyMock(configuration)
        roomProxyMock.infoPublisher = infoSubject.asCurrentValuePublisher()
        
        viewModel = RoomDetailsScreenViewModel(roomProxy: roomProxyMock,
                                               userSession: UserSessionMock(.init()),
                                               analyticsService: AnalyticsServiceMock(.init()),
                                               userIndicatorController: UserIndicatorControllerMock(),
                                               notificationSettingsProxy: notificationSettingsProxyMock,
                                               attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock))
        
        let deferred = deferFulfillment(context.observe(\.viewState)) { state in
            state.details.name == "Calls" && state.hasOngoingCall == hasOngoingCall &&
                state.activeRoomCallIntent == intent && state.canJoinCall == canJoinCall
        }
        try await deferred.fulfill()
    }
}
