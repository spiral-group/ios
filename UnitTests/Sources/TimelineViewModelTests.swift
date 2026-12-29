//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import SwiftUI
import Testing

@MainActor
final class TimelineViewModelTests {
    var cancellables = Set<AnyCancellable>()
    
    init() async throws {
        cancellables.removeAll()
    }
    
    // MARK: - Message Grouping
    
    @Test
    func messageGrouping() {
        // Given 3 messages from Bob.
        let items = [
            TextRoomTimelineItem(text: "Message 1",
                                 sender: "bob"),
            TextRoomTimelineItem(text: "Message 2",
                                 sender: "bob"),
            TextRoomTimelineItem(text: "Message 3",
                                 sender: "bob")
        ]
        
        // When showing them in a timeline.
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        // Then the messages should be grouped together.
        #expect(viewModel.state.timelineState.itemViewStates[0].groupStyle == .first, "Nothing should prevent the first message from being grouped.")
        #expect(viewModel.state.timelineState.itemViewStates[1].groupStyle == .middle, "Nothing should prevent the middle message from being grouped.")
        #expect(viewModel.state.timelineState.itemViewStates[2].groupStyle == .last, "Nothing should prevent the last message from being grouped.")
    }
    
    @Test
    func messageGroupingMultipleSenders() {
        // Given some interleaved messages from Bob and Alice.
        let items = [
            TextRoomTimelineItem(text: "Message 1",
                                 sender: "alice"),
            TextRoomTimelineItem(text: "Message 2",
                                 sender: "bob"),
            TextRoomTimelineItem(text: "Message 3",
                                 sender: "alice"),
            TextRoomTimelineItem(text: "Message 4",
                                 sender: "alice"),
            TextRoomTimelineItem(text: "Message 5",
                                 sender: "bob"),
            TextRoomTimelineItem(text: "Message 6",
                                 sender: "bob")
        ]
        
        // When showing them in a timeline.
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        // Then the messages should be grouped by sender.
        #expect(viewModel.state.timelineState.itemViewStates[0].groupStyle == .single, "A message should not be grouped when the sender changes.")
        #expect(viewModel.state.timelineState.itemViewStates[1].groupStyle == .single, "A message should not be grouped when the sender changes.")
        #expect(viewModel.state.timelineState.itemViewStates[2].groupStyle == .first, "A group should start with a new sender if there are more messages from that sender.")
        #expect(viewModel.state.timelineState.itemViewStates[3].groupStyle == .last, "A group should be ended when the sender changes in the next message.")
        #expect(viewModel.state.timelineState.itemViewStates[4].groupStyle == .first, "A group should start with a new sender if there are more messages from that sender.")
        #expect(viewModel.state.timelineState.itemViewStates[5].groupStyle == .last, "A group should be ended when the sender changes in the next message.")
    }
    
    @Test
    func messageGroupingWithLeadingReactions() {
        // Given 3 messages from Bob where the first message has a reaction.
        let items = [
            TextRoomTimelineItem(text: "Message 1",
                                 sender: "bob",
                                 addReactions: true),
            TextRoomTimelineItem(text: "Message 2",
                                 sender: "bob"),
            TextRoomTimelineItem(text: "Message 3",
                                 sender: "bob")
        ]
        
        // When showing them in a timeline.
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        // Then the first message should not be grouped but the other two should.
        #expect(viewModel.state.timelineState.itemViewStates[0].groupStyle == .single, "When the first message has reactions it should not be grouped.")
        #expect(viewModel.state.timelineState.itemViewStates[1].groupStyle == .first, "A new group should be made when the preceding message has reactions.")
        #expect(viewModel.state.timelineState.itemViewStates[2].groupStyle == .last, "Nothing should prevent the last message from being grouped.")
    }
    
    @Test
    func messageGroupingWithInnerReactions() {
        // Given 3 messages from Bob where the middle message has a reaction.
        let items = [
            TextRoomTimelineItem(text: "Message 1",
                                 sender: "bob"),
            TextRoomTimelineItem(text: "Message 2",
                                 sender: "bob",
                                 addReactions: true),
            TextRoomTimelineItem(text: "Message 3",
                                 sender: "bob")
        ]
        
        // When showing them in a timeline.
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        // Then the first and second messages should be grouped and the last one should not.
        #expect(viewModel.state.timelineState.itemViewStates[0].groupStyle == .first, "Nothing should prevent the first message from being grouped.")
        #expect(viewModel.state.timelineState.itemViewStates[1].groupStyle == .last, "When the message has reactions, the group should end here.")
        #expect(viewModel.state.timelineState.itemViewStates[2].groupStyle == .single, "The last message should not be grouped when the preceding message has reactions.")
    }
    
    @Test
    func messageGroupingWithTrailingReactions() {
        // Given 3 messages from Bob where the last message has a reaction.
        let items = [
            TextRoomTimelineItem(text: "Message 1",
                                 sender: "bob"),
            TextRoomTimelineItem(text: "Message 2",
                                 sender: "bob"),
            TextRoomTimelineItem(text: "Message 3",
                                 sender: "bob",
                                 addReactions: true)
        ]
        
        // When showing them in a timeline.
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        // Then the messages should be grouped together.
        #expect(viewModel.state.timelineState.itemViewStates[0].groupStyle == .first, "Nothing should prevent the first message from being grouped.")
        #expect(viewModel.state.timelineState.itemViewStates[1].groupStyle == .middle, "Nothing should prevent the second message from being grouped.")
        #expect(viewModel.state.timelineState.itemViewStates[2].groupStyle == .last, "Reactions on the last message should not prevent it from being grouped.")
    }
    
    // MARK: - Focussing
    
    @Test
    func focusItem() async throws {
        // Given a room with 3 items loaded in a live timeline.
        let items = [TextRoomTimelineItem(eventID: "t1"),
                     TextRoomTimelineItem(eventID: "t2"),
                     TextRoomTimelineItem(eventID: "t3")]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        
        let viewModel = makeViewModel(timelineController: timelineController)
        #expect(timelineController.focusOnEventTimelineSizeCallsCount == 0)
        #expect(viewModel.context.viewState.timelineState.isLive)
        #expect(viewModel.context.viewState.timelineState.focussedEvent == nil)
        
        // When focussing on an item that isn't loaded.
        let deferred = deferFulfillment(viewModel.context.$viewState) { !$0.timelineState.isLive }
        await viewModel.focusOnEvent(eventID: "t4")
        try await deferred.fulfill()
        
        // Then a new timeline should be loaded and the room focussed on that event.
        #expect(timelineController.focusOnEventTimelineSizeCallsCount == 1)
        #expect(!viewModel.context.viewState.timelineState.isLive)
        #expect(viewModel.context.viewState.timelineState.focussedEvent == .init(eventID: "t4", appearance: .immediate))
    }
    
    @Test
    func focusLoadedItem() async throws {
        // Given a room with 3 items loaded in a live timeline.
        let items = [TextRoomTimelineItem(eventID: "t1"),
                     TextRoomTimelineItem(eventID: "t2"),
                     TextRoomTimelineItem(eventID: "t3")]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        
        let viewModel = makeViewModel(timelineController: timelineController)
        #expect(timelineController.focusOnEventTimelineSizeCallsCount == 0)
        #expect(viewModel.context.viewState.timelineState.isLive)
        #expect(viewModel.context.viewState.timelineState.focussedEvent == nil)
        
        // When focussing on a loaded item.
        let deferred = deferFailure(viewModel.context.$viewState, timeout: .milliseconds(300)) { !$0.timelineState.isLive }
        await viewModel.focusOnEvent(eventID: "t1")
        try await deferred.fulfill()
        
        // Then the timeline should remain live and the item should be focussed.
        #expect(timelineController.focusOnEventTimelineSizeCallsCount == 0)
        #expect(viewModel.context.viewState.timelineState.isLive)
        #expect(viewModel.context.viewState.timelineState.focussedEvent == .init(eventID: "t1", appearance: .animated))
    }
    
    @Test
    func scrollingAwayClearsTheFocus() async throws {
        // Given a loaded item that has been focussed in a live timeline, on its way into view.
        let items = [TextRoomTimelineItem(eventID: "t1"),
                     TextRoomTimelineItem(eventID: "t2"),
                     TextRoomTimelineItem(eventID: "t3")]
        let viewModel = makeViewModel(timelineController: TimelineControllerMock(.init(timelineItems: items)))
        await viewModel.focusOnEvent(eventID: "t1")
        
        // When a scroll settles before it has appeared.
        viewModel.context.send(viewAction: .scrolledAwayFromFocussedItem)
        
        // Then the focus should stay.
        #expect(viewModel.context.viewState.timelineState.focussedEvent == .init(eventID: "t1", appearance: .animated))
        
        // When it has appeared.
        var deferred = deferFulfillment(viewModel.context.$viewState) { $0.timelineState.focussedEvent?.appearance == .hasAppeared }
        viewModel.context.send(viewAction: .scrolledToFocussedItem)
        try await deferred.fulfill()
        
        // And a person scrolls it off screen.
        deferred = deferFulfillment(viewModel.context.$viewState) { $0.timelineState.focussedEvent == nil }
        viewModel.context.send(viewAction: .scrolledAwayFromFocussedItem)
        try await deferred.fulfill()
        
        // Then the highlight should be gone and the timeline still live.
        #expect(viewModel.context.viewState.timelineState.isLive)
    }
    
    @Test
    func focusLive() async throws {
        // Given a room with a non-live timeline focussed on a particular event.
        let items = [TextRoomTimelineItem(eventID: "t1"),
                     TextRoomTimelineItem(eventID: "t2"),
                     TextRoomTimelineItem(eventID: "t3")]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        
        let viewModel = makeViewModel(timelineController: timelineController)
        
        var deferred = deferFulfillment(viewModel.context.$viewState) { !$0.timelineState.isLive }
        await viewModel.focusOnEvent(eventID: "t4")
        try await deferred.fulfill()
        
        #expect(timelineController.focusLiveCallsCount == 0)
        #expect(!viewModel.context.viewState.timelineState.isLive)
        #expect(viewModel.context.viewState.timelineState.focussedEvent == .init(eventID: "t4", appearance: .immediate))
        
        // When switching back to a live timeline.
        deferred = deferFulfillment(viewModel.context.$viewState) { $0.timelineState.isLive }
        viewModel.context.send(viewAction: .focusLive)
        try await deferred.fulfill()
        
        // Then the timeline should switch back to being live and the event focus should be removed.
        #expect(timelineController.focusLiveCallsCount == 1)
        #expect(viewModel.context.viewState.timelineState.isLive)
        #expect(viewModel.context.viewState.timelineState.focussedEvent == nil)
    }
    
    @Test
    func initialFocusViewState() {
        let timelineController = TimelineControllerMock(.init())
        
        let viewModel = makeViewModel(focussedEventID: "t10", timelineController: timelineController)
        #expect(viewModel.context.viewState.timelineState.focussedEvent == .init(eventID: "t10", appearance: .immediate))
    }
    
    // MARK: - Read Receipts
    
    @Test
    func sendReadReceipt() async throws {
        // Given a room with only text items in the timeline
        let items = [TextRoomTimelineItem(eventID: "t1"),
                     TextRoomTimelineItem(eventID: "t2"),
                     TextRoomTimelineItem(eventID: "t3")]
        let (viewModel, _, timelineProxy, _) = readReceiptsConfiguration(with: items)
        
        // When sending a read receipt for the last item.
        try viewModel.context.send(viewAction: .sendReadReceiptIfNeeded(#require(items.last?.id)))
        try await Task.sleep(for: .milliseconds(100))
        
        // Then the receipt should be sent, and at the end of the chat `m.fully_read` should follow it.
        let invocations = timelineProxy.sendReadReceiptForTypeReceivedInvocations
        #expect(invocations.map(\.eventID) == ["t3", "t3"])
        #expect(invocations.map(\.type) == [.read, .fullyRead])
    }
    
    @Test
    func sendReadReceiptWithoutEvents() async throws {
        // Given a room with only virtual items.
        let items = [SeparatorRoomTimelineItem(uniqueID: .init("v1")),
                     SeparatorRoomTimelineItem(uniqueID: .init("v2")),
                     SeparatorRoomTimelineItem(uniqueID: .init("v3"))]
        let (viewModel, _, timelineProxy, _) = readReceiptsConfiguration(with: items)
        
        // When sending a read receipt for the last item.
        try viewModel.context.send(viewAction: .sendReadReceiptIfNeeded(#require(items.last?.id)))
        try await Task.sleep(for: .milliseconds(100))
        
        // Then nothing should be sent.
        #expect(timelineProxy.sendReadReceiptForTypeCalled == false)
    }
    
    @Test
    func sendReadReceiptVirtualLast() async throws {
        // Given a room where the last event is a virtual item.
        let items: [RoomTimelineItemProtocol] = [TextRoomTimelineItem(eventID: "t1"),
                                                 TextRoomTimelineItem(eventID: "t2"),
                                                 SeparatorRoomTimelineItem(uniqueID: .init("v3"))]
        let (viewModel, _, _, _) = readReceiptsConfiguration(with: items)
        
        // When sending a read receipt for the last item.
        try viewModel.context.send(viewAction: .sendReadReceiptIfNeeded(#require(items.last?.id)))
        try await Task.sleep(for: .milliseconds(100))
    }
    
    // swiftlint:disable:next large_tuple
    private func readReceiptsConfiguration(with items: [RoomTimelineItemProtocol]) -> (TimelineViewModel,
                                                                                       JoinedRoomProxyMock,
                                                                                       TimelineProxyMock,
                                                                                       TimelineControllerMock) {
        let timelineProxy = TimelineProxyMock()
        timelineProxy.sendReadReceiptForTypeReturnValue = .success(())
        
        let roomProxy = JoinedRoomProxyMock(.init(name: ""))
        roomProxy.timeline = timelineProxy
        
        let timelineController = TimelineControllerMock(.init(roomProxy: roomProxy, timelineItems: items))
        
        let viewModel = TimelineViewModel(roomProxy: roomProxy,
                                          timelineController: timelineController,
                                          userSession: UserSessionMock(.init()),
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          userIndicatorController: UserIndicatorControllerMock(),
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        return (viewModel, roomProxy, timelineProxy, timelineController)
    }
    
    @Test
    func showReadReceipts() async throws {
        let receipts: [ReadReceipt] = [.init(userID: "@alice:matrix.org", formattedTimestamp: "12:00"),
                                       .init(userID: "@charlie:matrix.org", formattedTimestamp: "11:00")]
        // Given 3 messages from Bob where the middle message has a reaction.
        let message = TextRoomTimelineItem(text: "Test",
                                           sender: "bob",
                                           addReadReceipts: receipts)
        let id = message.id
        
        // When showing them in a timeline.
        let timelineController = TimelineControllerMock(.init(timelineItems: [message]))
        let viewModel = TimelineViewModel(roomProxy: JoinedRoomProxyMock(.init(name: "", members: [RoomMemberProxyMock.mockAlice, RoomMemberProxyMock.mockCharlie])),
                                          timelineController: timelineController,
                                          userSession: UserSessionMock(.init()),
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          userIndicatorController: UserIndicatorControllerMock(),
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        
        let deferred = deferFulfillment(viewModel.context.$viewState) { value in
            value.bindings.readReceiptsSummaryInfo?.orderedReceipts == receipts
        }
        
        viewModel.context.send(viewAction: .handleTimelineItemMenuAction(itemID: id, action: .seenBy))
        try await deferred.fulfill()
    }
    
    /// A rename reaches `state.members` only when the room's members are read again.
    @Test
    func showingReadReceiptsReadsTheMembersAgain() async throws {
        let message = TextRoomTimelineItem(text: "Test", sender: "bob", addReadReceipts: [.init(userID: "@alice:matrix.org", formattedTimestamp: "12:00")])
        let roomProxy = JoinedRoomProxyMock(.init(name: "", members: [RoomMemberProxyMock.mockAlice]))
        let viewModel = TimelineViewModel(roomProxy: roomProxy,
                                          timelineController: TimelineControllerMock(.init(timelineItems: [message])),
                                          userSession: UserSessionMock(.init()),
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          userIndicatorController: UserIndicatorControllerMock(),
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        let callsBefore = roomProxy.updateMembersCallsCount
        
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.bindings.readReceiptsSummaryInfo != nil }
        viewModel.context.send(viewAction: .handleTimelineItemMenuAction(itemID: message.id, action: .seenBy))
        try await deferred.fulfill()
        for _ in 0..<20 where roomProxy.updateMembersCallsCount == callsBefore {
            await Task.yield()
        }
        
        #expect(roomProxy.updateMembersCallsCount == callsBefore + 1)
    }
    
    @Test
    func showManageUserAsAdmin() async throws {
        let viewModel = TimelineViewModel(roomProxy: JoinedRoomProxyMock(.init(name: "",
                                                                               members: [RoomMemberProxyMock.mockAdmin,
                                                                                         RoomMemberProxyMock.mockAlice],
                                                                               ownUserID: RoomMemberProxyMock.mockAdmin.userID)),
                                          timelineController: TimelineControllerMock(.init()),
                                          userSession: UserSessionMock(.init()),
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          userIndicatorController: UserIndicatorControllerMock(),
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        
        var deferred = deferFulfillment(viewModel.context.$viewState) { value in
            value.canCurrentUserKick && value.canCurrentUserBan
        }
        
        try await deferred.fulfill()
        
        deferred = deferFulfillment(viewModel.context.$viewState) { value in
            value.bindings.manageMemberViewModel != nil
        }
        
        viewModel.context.send(viewAction: .tappedOnSenderDetails(sender: .init(with: RoomMemberProxyMock.mockAlice)))
        try await deferred.fulfill()
        
        #expect(viewModel.context.manageMemberViewModel?.id == RoomMemberProxyMock.mockAlice.userID)
        #expect(viewModel.context.manageMemberViewModel?.state.permissions.canBan == true)
        #expect(viewModel.context.manageMemberViewModel?.state.permissions.canKick == true)
        #expect(viewModel.context.manageMemberViewModel?.state.isKickDisabled == false)
        #expect(viewModel.context.manageMemberViewModel?.state.isBanUnbanDisabled == false)
    }
    
    @Test
    func showDetailsForAnAdmin() async throws {
        let viewModel = TimelineViewModel(roomProxy: JoinedRoomProxyMock(.init(name: "",
                                                                               members: [RoomMemberProxyMock.mockAdmin,
                                                                                         RoomMemberProxyMock.mockAlice],
                                                                               ownUserID: RoomMemberProxyMock.mockAlice.userID)),
                                          timelineController: TimelineControllerMock(.init()),
                                          userSession: UserSessionMock(.init()),
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          userIndicatorController: UserIndicatorControllerMock(),
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        
        var deferredState = deferFulfillment(viewModel.context.$viewState) { value in
            !value.canCurrentUserKick && !value.canCurrentUserBan
        }
        
        try await deferredState.fulfill()
        
        deferredState = deferFulfillment(viewModel.context.$viewState) { value in
            value.bindings.manageMemberViewModel != nil
        }
        
        viewModel.context.send(viewAction: .tappedOnSenderDetails(sender: .init(with: RoomMemberProxyMock.mockAdmin)))
        try await deferredState.fulfill()
        
        #expect(viewModel.context.manageMemberViewModel?.state.permissions.canBan == false)
        #expect(viewModel.context.manageMemberViewModel?.state.permissions.canKick == false)
        #expect(viewModel.context.manageMemberViewModel?.state.isKickDisabled == true)
        #expect(viewModel.context.manageMemberViewModel?.state.isBanUnbanDisabled == true)
        #expect(viewModel.context.manageMemberViewModel?.id == RoomMemberProxyMock.mockAdmin.userID)
    }
    
    @Test
    func showDetailsForABannedUser() async throws {
        let viewModel = TimelineViewModel(roomProxy: JoinedRoomProxyMock(.init(name: "",
                                                                               members: [RoomMemberProxyMock.mockAdmin,
                                                                                         RoomMemberProxyMock.mockBanned[0]],
                                                                               ownUserID: RoomMemberProxyMock.mockAdmin.userID)),
                                          timelineController: TimelineControllerMock(.init()),
                                          userSession: UserSessionMock(.init()),
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          userIndicatorController: UserIndicatorControllerMock(),
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        
        var deferredState = deferFulfillment(viewModel.context.$viewState) { value in
            value.canCurrentUserKick && value.canCurrentUserBan
        }
        
        try await deferredState.fulfill()
        
        deferredState = deferFulfillment(viewModel.context.$viewState) { value in
            value.bindings.manageMemberViewModel != nil
        }
        
        viewModel.context.send(viewAction: .tappedOnSenderDetails(sender: .init(with: RoomMemberProxyMock.mockBanned[0])))
        try await deferredState.fulfill()
        
        #expect(viewModel.context.manageMemberViewModel?.state.permissions.canBan == true)
        #expect(viewModel.context.manageMemberViewModel?.state.permissions.canKick == true)
        #expect(viewModel.context.manageMemberViewModel?.state.isKickDisabled == true)
        #expect(viewModel.context.manageMemberViewModel?.state.isBanUnbanDisabled == false)
        #expect(viewModel.context.manageMemberViewModel?.state.isMemberBanned == true)
        #expect(viewModel.context.manageMemberViewModel?.id == RoomMemberProxyMock.mockBanned[0].userID)
    }
    
    // MARK: - Pins
    
    @Test
    func pinnedEvents() async throws {
        var configuration = JoinedRoomProxyMockConfiguration(name: "",
                                                             pinnedEventIDs: .init(["test1"]))
        let roomProxyMock = JoinedRoomProxyMock(configuration)
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(configuration))
        roomProxyMock.infoPublisher = infoSubject.asCurrentValuePublisher()
        
        let viewModel = TimelineViewModel(roomProxy: roomProxyMock,
                                          timelineController: TimelineControllerMock(.init()),
                                          userSession: UserSessionMock(.init()),
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          userIndicatorController: UserIndicatorControllerMock(),
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        #expect(configuration.pinnedEventIDs == viewModel.context.viewState.pinnedEventIDs)
        
        configuration.pinnedEventIDs = ["test1", "test2"]
        let deferred = deferFulfillment(viewModel.context.$viewState) { value in
            value.pinnedEventIDs == ["test1", "test2"]
        }
        infoSubject.send(RoomInfoProxyMock(configuration))
        try await deferred.fulfill()
    }
    
    @Test
    func canUserPinEvents() async throws {
        let configuration = JoinedRoomProxyMockConfiguration(name: "",
                                                             powerLevelsConfiguration: .init(canUserPin: true))
        let roomProxyMock = JoinedRoomProxyMock(configuration)
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(configuration))
        roomProxyMock.infoPublisher = infoSubject.asCurrentValuePublisher()
        
        let viewModel = TimelineViewModel(roomProxy: roomProxyMock,
                                          timelineController: TimelineControllerMock(.init()),
                                          userSession: UserSessionMock(.init()),
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          userIndicatorController: UserIndicatorControllerMock(),
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        
        var deferred = deferFulfillment(viewModel.context.$viewState) { value in
            value.canCurrentUserPin
        }
        try await deferred.fulfill()
        
        let powerLevelsProxyMock = RoomPowerLevelsProxyMock(.init())
        powerLevelsProxyMock.canOwnUserPinOrUnpinReturnValue = false
        
        let roomInfoProxyMock = RoomInfoProxyMock(configuration)
        roomInfoProxyMock.powerLevels = powerLevelsProxyMock
        
        deferred = deferFulfillment(viewModel.context.$viewState) { value in
            !value.canCurrentUserPin
        }
        infoSubject.send(roomInfoProxyMock)
        try await deferred.fulfill()
    }
    
    // MARK: - Tap Actions
    
    @Test
    func tapSendInfoEncryptionAuthentictyDisplaysAlert() {
        // Given a room with an event whose authenticity could not be verified
        let items = [TextRoomTimelineItem(eventID: "t1", encryptionAuthenticity: .verificationViolation(color: .red))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        #expect(viewModel.state.bindings.alertInfo == nil)
        
        viewModel.process(viewAction: .itemSendInfoTapped(itemID: items[0].id))
        
        #expect(viewModel.state.bindings.alertInfo?.title == "Encrypted by a previously-verified user.")
    }
    
    @Test
    func tapSendInfoEncryptionForwarderDisplaysAlert() {
        // Given a room with an event whose key was forwarded
        let items = [TextRoomTimelineItem(eventID: "t1", keyForwarder: .test)]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        #expect(viewModel.state.bindings.alertInfo == nil)
        
        viewModel.process(viewAction: .itemSendInfoTapped(itemID: items[0].id))
        
        #expect(viewModel.state.bindings.alertInfo?.title == "alice (@alice:matrix.org) shared this message since you were not in the room when it was sent.")
    }
    
    @Test
    func tapSendInfoSendingFailedDisplaysAlertWithActions() {
        // Given a room with a message that failed to send for a known reason
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .unknown(reason: "M_TOO_LARGE"))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        timelineController.pendingSendTargetForReturnValue = .event
        let viewModel = makeViewModel(timelineController: timelineController)
        
        viewModel.process(viewAction: .itemSendInfoTapped(itemID: items[0].id))
        
        // Then the reason and both recovery actions are offered
        #expect(viewModel.state.bindings.alertInfo?.message == "M_TOO_LARGE")
        #expect(viewModel.state.bindings.alertInfo?.verticalButtons?.count == 2)
    }
    
    @Test
    func tapSendInfoSendingFailedWithoutSendHandleStillDisplaysAlert() {
        // Given a failed message whose send handle can no longer be found
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .unknown(reason: "M_TOO_LARGE"))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        viewModel.process(viewAction: .itemSendInfoTapped(itemID: items[0].id))
        
        // Then the reason is still shown, without any actions to recover with
        #expect(viewModel.state.bindings.alertInfo?.message == "M_TOO_LARGE")
        #expect(viewModel.state.bindings.alertInfo?.verticalButtons == nil)
    }


    // MARK: - Redaction
    
    @Test
    func redactionAsksForConfirmation() async throws {
        // Given a timeline containing a message that has been sent.
        let item = TextRoomTimelineItem(text: "Hello", sender: "bob")
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        // When choosing to remove it.
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.bindings.redactConfirmationInfo?.id == item.id }
        viewModel.context.send(viewAction: .handleTimelineItemMenuAction(itemID: item.id, action: .redact(isMedia: false)))
        
        // Then a confirmation should be shown without anything being redacted yet.
        try await deferred.fulfill()
        #expect(!timelineController.redactReasonCalled)
    }
    
    @Test
    func redactionSendsTheReason() async throws {
        // Given a timeline showing a redaction confirmation.
        let item = TextRoomTimelineItem(text: "Hello", sender: "bob")
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        let viewModel = makeViewModel(timelineController: timelineController)
        let deferredConfirmation = deferFulfillment(viewModel.context.$viewState) { $0.bindings.redactConfirmationInfo != nil }
        viewModel.context.send(viewAction: .handleTimelineItemMenuAction(itemID: item.id, action: .redact(isMedia: false)))
        try await deferredConfirmation.fulfill()
        
        // When confirming the removal with a reason.
        // The redaction runs in an unstructured task, so wait for the call rather than asserting straight after.
        await waitForConfirmation { confirmation in
            timelineController.redactReasonClosure = { _, _ in confirmation() }
            viewModel.context.send(viewAction: .redactConfirmed(itemID: item.id, reason: "Posted in the wrong room"))
        }
        
        // Then the reason should be sent with the redaction and the confirmation dismissed.
        #expect(timelineController.redactReasonReceivedArguments?.reason == "Posted in the wrong room")
        #expect(viewModel.context.redactConfirmationInfo == nil)
    }
    
    @Test
    func redactionIgnoresABlankReason() async {
        // Given a timeline containing a message that has been sent.
        let item = TextRoomTimelineItem(text: "Hello", sender: "bob")
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        // When confirming the removal without typing a reason.
        await waitForConfirmation { confirmation in
            timelineController.redactReasonClosure = { _, _ in confirmation() }
            viewModel.context.send(viewAction: .redactConfirmed(itemID: item.id, reason: "   "))
        }
        
        // Then no reason should be sent, behaving exactly as it did before the confirmation existed.
        #expect(timelineController.redactReasonReceivedArguments?.reason == nil)
    }
    
    @Test
    func redactionCanBeCancelled() async throws {
        // Given a timeline showing a redaction confirmation.
        let item = TextRoomTimelineItem(text: "Hello", sender: "bob")
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        let viewModel = makeViewModel(timelineController: timelineController)
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.bindings.redactConfirmationInfo != nil }
        viewModel.context.send(viewAction: .handleTimelineItemMenuAction(itemID: item.id, action: .redact(isMedia: false)))
        try await deferred.fulfill()
        
        // When dismissing the sheet without confirming.
        viewModel.context.redactConfirmationInfo = nil
        
        // Then nothing should be redacted.
        #expect(!timelineController.redactReasonCalled)
    }
    
    @Test
    func redactionOfAnUnsentMessageSkipsTheConfirmation() async {
        // Given a message that was never sent, so has nobody to give a reason to.
        let timelineController = TimelineControllerMock(.init(timelineItems: []))
        let viewModel = makeViewModel(timelineController: timelineController)
        let itemID = TimelineItemIdentifier.event(uniqueID: .init(UUID().uuidString),
                                                  eventOrTransactionID: .transactionID(UUID().uuidString))
        
        // When choosing to remove it.
        await waitForConfirmation { confirmation in
            timelineController.redactReasonClosure = { _, _ in confirmation() }
            viewModel.context.send(viewAction: .handleTimelineItemMenuAction(itemID: itemID, action: .redact(isMedia: false)))
        }
        
        // Then it should be redacted immediately, with no reason and no confirmation.
        #expect(viewModel.context.redactConfirmationInfo == nil)
        #expect(timelineController.redactReasonReceivedArguments?.reason == nil)
    }
    
    // MARK: - Selection
    
    @Test
    func forwardMenuActionStartsSelection() async throws {
        let items = [TextRoomTimelineItem(eventID: "$1"), TextRoomTimelineItem(eventID: "$2")]
        let viewModel = makeViewModel(items: items)
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            if case .composer(action: .removeFocus) = action {
                return true
            }
            return false
        }
        viewModel.process(viewAction: .handleTimelineItemMenuAction(itemID: items[0].id, action: .forward(itemID: items[0].id)))
        try await deferred.fulfill()
        
        #expect(viewModel.state.messageSelection.isActive)
        #expect(viewModel.state.messageSelection.selectedEventIDs == ["$1"])
    }
    
    @Test
    func forwardMenuActionStartsSelectionInThePinnedTimeline() {
        let items = [TextRoomTimelineItem(eventID: "$1")]
        let viewModel = makeViewModel(timelineController: TimelineControllerMock(.init(timelineKind: .pinned, timelineItems: items)))
        
        viewModel.process(viewAction: .handleTimelineItemMenuAction(itemID: items[0].id, action: .forward(itemID: items[0].id)))
        
        #expect(viewModel.state.messageSelection.selectedEventIDs == ["$1"])
    }
    
    @Test
    func forwardMenuActionForwardsTheMessageInTheMediaTimeline() async throws {
        let items = [TextRoomTimelineItem(eventID: "$1")]
        let viewModel = makeViewModel(timelineController: TimelineControllerMock(.init(timelineKind: .media(.mediaFilesScreen), timelineItems: items)))
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            if case .displayMessageForwarding(let forwardingPayload) = action {
                return forwardingPayload.ids == [items[0].id]
            }
            return false
        }
        viewModel.process(viewAction: .handleTimelineItemMenuAction(itemID: items[0].id, action: .forward(itemID: items[0].id)))
        try await deferred.fulfill()
        
        #expect(!viewModel.state.messageSelection.isActive)
    }
    
    @Test
    func forwardSelectionUsesTimelineOrder() async throws {
        let items = (1...4).map { TextRoomTimelineItem(eventID: "$\($0)") }
        let viewModel = makeViewModel(items: items)
        
        // Select the last message first, then the second one.
        startSelection(items[3].id, in: viewModel)
        viewModel.process(viewAction: .toggleMessageSelection(itemID: items[1].id))
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            if case .displayMessageForwarding(let forwardingPayload) = action {
                return forwardingPayload.ids == [items[1].id, items[3].id] && forwardingPayload.contents.count == 2
            }
            return false
        }
        viewModel.process(viewAction: .forwardMessageSelection)
        try await deferred.fulfill()
        
        // The selection is kept until the forwarding completes, so cancelling the picker returns to it.
        #expect(viewModel.state.messageSelection.selectedEventIDs == ["$2", "$4"])
    }
    
    @Test
    func forwardingCompletionClearsTheSelection() {
        let items = [TextRoomTimelineItem(eventID: "$1"), TextRoomTimelineItem(eventID: "$2")]
        let viewModel = makeViewModel(items: items)
        
        startSelection(items[0].id, in: viewModel)
        viewModel.process(viewAction: .toggleMessageSelection(itemID: items[1].id))
        viewModel.clearMessageSelection()
        
        #expect(!viewModel.state.messageSelection.isActive)
    }
    
    @Test
    func toggleSelectionAddsAndRemovesItems() {
        let items = [TextRoomTimelineItem(eventID: "$1"), TextRoomTimelineItem(eventID: "$2")]
        let viewModel = makeViewModel(items: items)
        
        // Toggling before entering the selection does nothing.
        viewModel.process(viewAction: .toggleMessageSelection(itemID: items[0].id))
        #expect(!viewModel.state.messageSelection.isActive)
        
        startSelection(items[0].id, in: viewModel)
        viewModel.process(viewAction: .toggleMessageSelection(itemID: items[1].id))
        #expect(viewModel.state.messageSelection.selectedEventIDs == ["$1", "$2"])
        #expect(viewModel.state.messageSelection.count == 2)
        
        viewModel.process(viewAction: .toggleMessageSelection(itemID: items[0].id))
        #expect(viewModel.state.messageSelection.selectedEventIDs == ["$2"])
        
        // Deselecting the last item keeps the selection going, with nothing selected.
        viewModel.process(viewAction: .toggleMessageSelection(itemID: items[1].id))
        #expect(viewModel.state.messageSelection.isActive)
        #expect(viewModel.state.messageSelection.selectedEventIDs.isEmpty)
        
        // Selecting again still works.
        viewModel.process(viewAction: .toggleMessageSelection(itemID: items[0].id))
        #expect(viewModel.state.messageSelection.selectedEventIDs == ["$1"])
    }
    
    @Test
    func clearMessageSelectionEndsTheSelection() {
        let items = [TextRoomTimelineItem(eventID: "$1"), TextRoomTimelineItem(eventID: "$2")]
        let viewModel = makeViewModel(items: items)
        
        startSelection(items[0].id, in: viewModel)
        viewModel.process(viewAction: .toggleMessageSelection(itemID: items[1].id))
        viewModel.process(viewAction: .clearMessageSelection)
        
        #expect(!viewModel.state.messageSelection.isActive)
        #expect(viewModel.state.messageSelection.selectedEventIDs.isEmpty)
    }
    
    @Test
    func nonSelectableItemsAreIgnored() {
        let text = TextRoomTimelineItem(eventID: "$1")
        let state = StateRoomTimelineItem(id: .randomEvent,
                                          body: "Alice joined",
                                          timestamp: .mock,
                                          isOutgoing: false,
                                          isEditable: false,
                                          canBeRepliedTo: false,
                                          sender: .init(id: "@alice:matrix.org"))
        let redacted = RedactedRoomTimelineItem(id: .randomEvent,
                                                body: "Message removed",
                                                timestamp: .mock,
                                                isOutgoing: false,
                                                isEditable: false,
                                                canBeRepliedTo: false,
                                                sender: .init(id: "@alice:matrix.org"))
        let localEcho = TextRoomTimelineItem(id: .event(uniqueID: .init("local"), eventOrTransactionID: .transactionID("txn")),
                                             timestamp: .mock,
                                             isOutgoing: true,
                                             isEditable: false,
                                             canBeRepliedTo: true,
                                             sender: .init(id: "@bob:matrix.org"),
                                             content: .init(body: "Sending"))
        let poll = PollRoomTimelineItem.mock(poll: .emptyDisclosed)
        let nonSelectableItems: [RoomTimelineItemProtocol] = [state, redacted, localEcho, poll]
        let viewModel = makeViewModel(items: [text] + nonSelectableItems)
        
        startSelection(state.id, in: viewModel)
        #expect(!viewModel.state.messageSelection.isActive)
        
        startSelection(text.id, in: viewModel)
        for item in nonSelectableItems {
            viewModel.process(viewAction: .toggleMessageSelection(itemID: item.id))
        }
        #expect(viewModel.state.messageSelection.selectedEventIDs == ["$1"])
    }
    
    @Test
    func selectionIsLimited() {
        let items = (0...TimelineMessageSelectionState.limit).map { TextRoomTimelineItem(eventID: "$\($0)") }
        let userIndicatorController = UserIndicatorControllerMock()
        let viewModel = makeViewModel(items: items, userIndicatorController: userIndicatorController)
        
        startSelection(items[0].id, in: viewModel)
        for item in items.dropFirst() {
            viewModel.process(viewAction: .toggleMessageSelection(itemID: item.id))
        }
        
        #expect(viewModel.state.messageSelection.count == TimelineMessageSelectionState.limit)
        #expect(viewModel.state.messageSelection.isAtLimit)
        #expect(!viewModel.state.messageSelection.contains(items.last?.id.eventID))
        #expect(userIndicatorController.submitIndicatorDelayCallsCount == 1)
    }
    
    @Test
    func selectionIsPrunedWhenItemsBecomeUnselectable() async throws {
        let items = [TextRoomTimelineItem(eventID: "$1"), TextRoomTimelineItem(eventID: "$2")]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        startSelection(items[0].id, in: viewModel)
        viewModel.process(viewAction: .toggleMessageSelection(itemID: items[1].id))
        #expect(viewModel.state.messageSelection.count == 2)
        
        // The first message gets redacted by someone else.
        let redacted = RedactedRoomTimelineItem(id: items[0].id,
                                                body: "Message removed",
                                                timestamp: .mock,
                                                isOutgoing: false,
                                                isEditable: false,
                                                canBeRepliedTo: false,
                                                sender: .init(id: "@alice:matrix.org"))
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.messageSelection.selectedEventIDs == ["$2"] }
        timelineController.callbacks.send(.updatedTimelineItems(timelineItems: [redacted, items[1]], isSwitchingTimelines: false))
        try await deferred.fulfill()
    }
    
    @Test
    func selectionIsClearedWhenSwitchingTimelines() async throws {
        let items = [TextRoomTimelineItem(eventID: "$1")]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        
        startSelection(items[0].id, in: viewModel)
        #expect(viewModel.state.messageSelection.isActive)
        
        let deferred = deferFulfillment(viewModel.context.$viewState) { !$0.messageSelection.isActive }
        timelineController.callbacks.send(.updatedTimelineItems(timelineItems: items, isSwitchingTimelines: true))
        try await deferred.fulfill()
    }
    
    // MARK: - Attachments
    
    @Test
    func cameraAttachmentOpensThePickerWhenTheCameraIsAvailable() async throws {
        let viewModel = makeViewModel(timelineController: TimelineControllerMock(.init()))
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            guard case .displayCameraPicker = action else { return false }
            return true
        }
        viewModel.process(composerAction: .attach(.camera))
        try await deferred.fulfill()
    }
    
    @Test
    func cameraAttachmentShowsAnErrorWhenTheCameraIsUnavailable() async throws {
        let userIndicatorController = UserIndicatorControllerMock()
        let viewModel = makeViewModel(timelineController: TimelineControllerMock(.init()),
                                      userIndicatorController: userIndicatorController,
                                      appMediator: AppMediatorMock(.init(isCameraAvailable: false)))
        
        let deferredFailure = deferFailure(viewModel.actions, timeout: .milliseconds(300)) { action in
            guard case .displayCameraPicker = action else { return false }
            return true
        }
        viewModel.process(composerAction: .attach(.camera))
        try await deferredFailure.fulfill()
        
        #expect(userIndicatorController.submitIndicatorDelayReceivedArguments?.indicator.title == L10n.errorCameraUnavailable)
    }
    
    @Test("A sticker picked from the sticker picker is sent to the timeline")
    func sendSticker() async throws {
        let sticker = try ImagePack.Image(shortcode: "cat", body: "A cat",
                                          mediaSource: MediaSourceProxy(url: #require(URL(string: "mxc://example.org/cat")), mimeType: nil))
        let timelineController = TimelineControllerMock(.init())
        let viewModel = makeViewModel(timelineController: timelineController)
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            guard case .displayExpressionPicker(mode: .sticker, _, _) = action else { return false }
            return true
        }
        viewModel.process(composerAction: .attach(.sticker))
        guard case let .displayExpressionPicker(_, _, continuation) = try await deferred.fulfill() else { return }
        
        await waitForConfirmation("The sticker is sent") { confirmation in
            timelineController.sendStickerClosure = { image in
                #expect(image == sticker)
                confirmation()
                return .success(())
            }
            continuation.yield(.customImage(sticker))
        }
    }
    
    // MARK: - Reaction effects
    
    @Test("Adding a celebration reaction plays its effect from the reaction",
          arguments: [("🎉", ParticleEmitterType.confetti), ("🎉\u{FE0F}", .confetti), ("🎊", .confetti), ("🥳", .confetti),
                      ("❤️", .hearts(colors: [.systemRed, .systemPink])), ("❤", .hearts(colors: [.systemRed, .systemPink])),
                      ("♥️", .hearts(colors: [.systemRed, .systemPink])),
                      ("❤️\u{200D}🩹", .hearts(colors: [.systemRed, .systemPink])), ("😍", .hearts(colors: [.systemRed, .systemPink])), ("💖", .hearts(colors: [.systemPink])),
                      ("💙", .hearts(colors: [.systemBlue])), ("🖤", .hearts(colors: [.black, .darkGray])),
                      ("❄️", .snowfall), ("☃️", .snowfall), ("🌧️", .rainfall), ("⛈️", .rainfall), ("🌦️", .rainfall), ("☔️", .rainfall),
                      ("🔥", .fire),
                      ("✨️", .sparkles), ("✨", .sparkles), ("❇️", .sparkles), ("🌟", .sparkles), ("💫", .sparkles), ("🎆", .fireworks), ("🎇", .fireworks), ("🧨", .fireworks)])
    func playEffectForAddedReaction(key: String, type: ParticleEmitterType) async throws {
        // Given a message the user hasn't reacted to.
        let item = TextRoomTimelineItem(text: "Message", sender: "bob")
        let viewModel = makeReactionEffectsViewModel(item: item)
        
        // When adding a celebration reaction to it.
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.pendingReactionEffect != nil }
        viewModel.process(viewAction: .toggleReaction(key: key, itemID: item.id))
        try await deferred.fulfill()
        
        // Then the reaction is flagged for its effect, which plays once the reaction reports its position.
        #expect(viewModel.state.pendingReactionEffect?.itemID == item.id)
        #expect(viewModel.state.pendingReactionEffect?.key == key)
        #expect(viewModel.state.pendingReactionEffect?.type == type)
        
        viewModel.process(viewAction: .playReactionEffect(origin: CGPoint(x: 10, y: 20)))
        
        #expect(viewModel.state.pendingReactionEffect == nil)
        #expect(viewModel.state.particleEffect?.origin == CGPoint(x: 10, y: 20))
    }
    
    @Test
    func playEffectOnlyForAddedTadaReactions() async throws {
        // Given a message the user has already sent a tada reaction to.
        let sender = "@bob:server.com"
        let reactions = [AggregatedReaction(accountOwnerID: sender, key: "🎉", senders: [.init(id: sender, timestamp: .mock)])]
        let item = TextRoomTimelineItem(id: .randomEvent,
                                        timestamp: .mock,
                                        isOutgoing: true,
                                        isEditable: true,
                                        canBeRepliedTo: true,
                                        sender: .init(id: sender, displayName: "bob"),
                                        content: .init(body: "Message"),
                                        properties: RoomTimelineItemProperties(reactions: reactions))
        let viewModel = makeReactionEffectsViewModel(item: item)
        
        // When removing that reaction, or adding a different one.
        let deferred = deferFailure(viewModel.context.$viewState, timeout: .milliseconds(300)) { $0.pendingReactionEffect != nil }
        viewModel.process(viewAction: .toggleReaction(key: "🎉", itemID: item.id))
        viewModel.process(viewAction: .toggleReaction(key: "🦄", itemID: item.id))
        
        // Then no effect plays.
        try await deferred.fulfill()
    }
    
    @Test
    func discardUnshownPendingReactionEffect() async throws {
        let item = TextRoomTimelineItem(text: "Message", sender: "bob")
        let viewModel = makeReactionEffectsViewModel(item: item)
        
        // When adding a tada reaction that never reports its position.
        var deferred = deferFulfillment(viewModel.context.$viewState) { $0.pendingReactionEffect != nil }
        viewModel.process(viewAction: .toggleReaction(key: "🎉", itemID: item.id))
        try await deferred.fulfill()
        
        // Then it stops waiting, so it won't burst whenever the pill is next shown.
        deferred = deferFulfillment(viewModel.context.$viewState) { $0.pendingReactionEffect == nil }
        try await deferred.fulfill()
    }
    
    @Test
    func playEffectForTadaReactionAddedFromTheItemMenu() async throws {
        let item = TextRoomTimelineItem(text: "Message", sender: "bob")
        let viewModel = makeReactionEffectsViewModel(item: item)
        
        // When adding a tada reaction through the interaction handler.
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.pendingReactionEffect != nil }
        viewModel.process(viewAction: .handleTimelineItemMenuAction(itemID: item.id, action: .toggleReaction(key: "🎉")))
        try await deferred.fulfill()
        
        // Then it is flagged for its effect too.
        #expect(viewModel.state.pendingReactionEffect?.itemID == item.id)
    }
    
    @Test
    func skipReactionEffectOfHiddenReaction() async throws {
        let item = TextRoomTimelineItem(text: "Message", sender: "bob")
        let viewModel = makeReactionEffectsViewModel(item: item)
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.pendingReactionEffect != nil }
        viewModel.process(viewAction: .toggleReaction(key: "🎉", itemID: item.id))
        try await deferred.fulfill()
        
        // When the reaction is collapsed away and reports no origin.
        viewModel.process(viewAction: .playReactionEffect(origin: nil))
        
        // Then nothing plays and the effect isn't left pending.
        #expect(viewModel.state.pendingReactionEffect == nil)
        #expect(viewModel.state.particleEffect == nil)
    }
    
    @Test
    func playEffectForIncomingTadaReactionOnce() async throws {
        let item = TextRoomTimelineItem(text: "Message", sender: "alice")
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        let viewModel = makeReactionEffectsViewModel(item: item, timelineController: timelineController)
        let reactedItem = item.reacted(by: "@charlie:server.com", at: .now)
        
        // When someone else reacts with a tada.
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.pendingReactionEffect != nil }
        timelineController.callbacks.send(.updatedTimelineItems(timelineItems: [reactedItem], isSwitchingTimelines: false))
        try await deferred.fulfill()
        
        // Then its effect plays.
        #expect(viewModel.state.pendingReactionEffect?.itemID == item.id)
        viewModel.process(viewAction: .playReactionEffect(origin: CGPoint(x: 10, y: 20)))
        
        // But not again when the item is updated or scrolled back into view.
        let deferredFailure = deferFailure(viewModel.context.$viewState, timeout: .milliseconds(300)) { $0.pendingReactionEffect != nil }
        timelineController.callbacks.send(.updatedTimelineItems(timelineItems: [reactedItem], isSwitchingTimelines: false))
        try await deferredFailure.fulfill()
    }
    
    @Test
    func skipReactionEffectsOfHistoricAndOwnReactions() async throws {
        let item = TextRoomTimelineItem(text: "Message", sender: "alice")
        let otherItem = TextRoomTimelineItem(text: "Other message", sender: "alice")
        let timelineController = TimelineControllerMock(.init(timelineItems: [item, otherItem]))
        let viewModel = makeReactionEffectsViewModel(item: item, timelineController: timelineController)
        
        // When loading a tada sent before the timeline was opened and one sent by the user.
        let deferred = deferFailure(viewModel.context.$viewState, timeout: .milliseconds(300)) { $0.pendingReactionEffect != nil }
        timelineController.callbacks.send(.updatedTimelineItems(timelineItems: [item.reacted(by: "@charlie:server.com", at: .distantPast),
                                                                                otherItem.reacted(by: RoomMemberProxyMock.mockMe.userID, at: .now)],
                                                                isSwitchingTimelines: false))
        
        // Then neither plays an effect, the user's own reactions play theirs when they add them.
        try await deferred.fulfill()
    }

    // MARK: - Day separators

    @Test("The day separators' day moves on only when the day changes")
    func todayMovesOnlyOnANewDay() throws {
        let morning = try #require(Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now))
        let today = TimelineToday(date: morning)

        today.moveOn(to: morning.addingTimeInterval(3600))
        #expect(today.date == morning, "The same day draws nothing again.")

        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: morning))
        today.moveOn(to: tomorrow)
        #expect(today.date == tomorrow)
    }

    @Test("Another time zone names the separators again, after midnight in it or not")
    func todayMovesOnInAnotherTimeZone() throws {
        var kyiv = Calendar(identifier: .gregorian)
        kyiv.timeZone = try #require(TimeZone(identifier: "Europe/Kyiv"))
        var london = Calendar(identifier: .gregorian)
        london.timeZone = try #require(TimeZone(identifier: "Europe/London"))

        // 00:30 on the 8th in Kyiv is 22:30 on the 7th in London.
        let afterKyivsMidnight = try #require(kyiv.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 30)))
        let today = TimelineToday(date: afterKyivsMidnight, calendar: kyiv)
        today.moveOn(to: afterKyivsMidnight.addingTimeInterval(60), calendar: kyiv)
        #expect(today.date == afterKyivsMidnight, "The same day in the same place draws nothing again.")

        let landed = afterKyivsMidnight.addingTimeInterval(120)
        today.moveOn(to: landed, calendar: london)
        #expect(today.date == landed, "Kyiv's 8th is London's 7th: «Today» is another day there.")

        // Noon in Kyiv and 10:00 in London are the same day; the time zone alone still names them again.
        let noon = try #require(kyiv.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 12)))
        let sameDay = TimelineToday(date: noon, calendar: kyiv)
        sameDay.moveOn(to: noon.addingTimeInterval(60), calendar: london)
        #expect(sameDay.date == noon.addingTimeInterval(60))
        sameDay.moveOn(to: noon.addingTimeInterval(120), calendar: london)
        #expect(sameDay.date == noon.addingTimeInterval(60), "Settled in London, the same day draws nothing again.")
    }

    @Test("Coming back to the app after a night names yesterday's separator again")
    func becomingActiveMovesTheDayOn() throws {
        let viewModel = makeViewModel(timelineController: TimelineControllerMock(.init(timelineItems: [])))
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: .now))
        viewModel.state.today.moveOn(to: yesterday)

        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)

        #expect(Calendar.current.isDateInToday(viewModel.state.today.date))
    }

    @Test("Midnight with the chat open names yesterday's separator again")
    func significantTimeChangeMovesTheDayOn() throws {
        let viewModel = makeViewModel(timelineController: TimelineControllerMock(.init(timelineItems: [])))
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: .now))
        viewModel.state.today.moveOn(to: yesterday)

        NotificationCenter.default.post(name: UIApplication.significantTimeChangeNotification, object: nil)

        #expect(Calendar.current.isDateInToday(viewModel.state.today.date))
    }

    @Test("A new day's first message names the separators before it again")
    func timelineUpdateMovesTheDayOn() async throws {
        let items = [TextRoomTimelineItem(eventID: "$1")]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        let viewModel = makeViewModel(timelineController: timelineController)
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: .now))
        viewModel.state.today.moveOn(to: yesterday)

        let deferred = deferFulfillment(viewModel.context.$viewState) { Calendar.current.isDateInToday($0.today.date) }
        timelineController.callbacks.send(.updatedTimelineItems(timelineItems: items + [TextRoomTimelineItem(eventID: "$2")], isSwitchingTimelines: false))
        try await deferred.fulfill()
    }

    // MARK: - Spiral posts

    // AGENT-PLATFORM (1.0.4, SDK spiral.28): a post's move refused for a security change, from wherever it was played (the
    // room, a thread, the pins, the full-screen viewer, the generation sheet), is told on the app-wide indicator window
    // the person sees over any of them, every refusal, and goes to the room's banner, where «Review» is.
    @Test
    func aRefusedPostMoveIsToldOnTheIndicatorWindowAndGoesToTheRoomsBanner() throws {
        let roomProxy = JoinedRoomProxyMock(.init(id: "!room:spiral.md", name: ""))
        let indicators = UserIndicatorControllerMock()
        let viewModel = TimelineViewModel(roomProxy: roomProxy,
                                          timelineController: TimelineControllerMock(.init(roomProxy: roomProxy, timelineItems: [])),
                                          userSession: UserSessionMock(.init()),
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          userIndicatorController: indicators,
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
        let registry = try #require(viewModel.context.viewState.spiralAppHosts)
        var paused: [SpiralMovesPaused] = []
        let subscription = viewModel.actions.sink { if case .spiralMovesPaused(let one) = $0 { paused.append(one) } }
        defer { subscription.cancel() }

        registry.onMovesPaused?(.verifiedUser(.changedIdentity(users: ["@alice:matrix.org"])))
        registry.onMovesPaused?(.sessionNotVerified)

        #expect(paused == [.verifiedUser(.changedIdentity(users: ["@alice:matrix.org"])), .sessionNotVerified])
        let notices = indicators.submitIndicatorDelayReceivedInvocations.map(\.indicator)
        #expect(notices.count == 2, "every refused move is told")
        #expect(notices.allSatisfy { $0.type == .toast && $0.title == UntranslatedL10n.screenRoomSpiralPostMovesPaused },
                "the notice isn't the paused-moves text as a toast")
        #expect(Set(notices.map(\.id)).count == 1, "a new notice doesn't replace the one up")
    }

    
    // MARK: - Direct chats
    
    @Test("Inviting the other person back into a DM they left invites them")
    func inviteOtherDMUserBack() async throws {
        let otherPerson = RoomMemberProxyMock(with: .init(userID: "@bob:matrix.org", displayName: "Bob", membership: .leave))
        let roomProxy = JoinedRoomProxyMock(.init(isDirect: true, members: [.mockMe, otherPerson]))
        let invitedUserIDs = PassthroughSubject<String, Never>()
        roomProxy.inviteUserIDClosure = { userID in
            invitedUserIDs.send(userID)
            return .success(())
        }
        let viewModel = makeViewModel(roomProxy: roomProxy, timelineController: TimelineControllerMock(.init()))
        
        // Given the invite again alert shown when focussing the composer.
        viewModel.process(composerAction: .composerFocusedChanged(isFocused: true))
        let alertInfo = try #require(viewModel.state.bindings.alertInfo)
        #expect(alertInfo.id == .inviteAgain)
        
        // When accepting it.
        let deferred = deferFulfillment(invitedUserIDs) { $0 == otherPerson.userID }
        alertInfo.primaryButton.action?()
        
        // Then the other person is invited back.
        try await deferred.fulfill()
    }
    
    // MARK: - Link previews
    
    @Test("A room's link previews stay off until its encryption state is known")
    func linkPreviewsModeWaitsForEncryptionState() {
        let userSettings = UserSettings.mock()
        userSettings.app.unencryptedRoomsLinkPreviewsEnabled = true
        userSettings.app.encryptedRoomsLinkPreviewsMode = .apple
        
        let unencryptedViewModel = makeViewModel(roomProxy: JoinedRoomProxyMock(.init(name: "", isEncrypted: false)),
                                                 timelineController: TimelineControllerMock(.init(timelineItems: [])),
                                                 userSettings: userSettings)
        let encryptedViewModel = makeViewModel(roomProxy: JoinedRoomProxyMock(.init(name: "", isEncrypted: true)),
                                               timelineController: TimelineControllerMock(.init(timelineItems: [])),
                                               userSettings: userSettings)
        let unknownViewModel = makeViewModel(roomProxy: JoinedRoomProxyMock(.init(name: "", isEncryptionStateKnown: false)),
                                             timelineController: TimelineControllerMock(.init(timelineItems: [])),
                                             userSettings: userSettings)
        
        #expect(unencryptedViewModel.context.viewState.linkPreviewsMode == .homeserver)
        #expect(encryptedViewModel.context.viewState.linkPreviewsMode == .apple)
        #expect(unknownViewModel.context.viewState.linkPreviewsMode == .off)
    }
    
    // MARK: - Helpers
    
    private func makeViewModel(items: [RoomTimelineItemProtocol],
                               userIndicatorController: UserIndicatorControllerProtocol = UserIndicatorControllerMock()) -> TimelineViewModel {
        makeViewModel(timelineController: TimelineControllerMock(.init(timelineItems: items)),
                      userIndicatorController: userIndicatorController)
    }
    
    private func makeViewModel(roomProxy: JoinedRoomProxyProtocol? = nil,
                               focussedEventID: String? = nil,
                               timelineController: TimelineControllerProtocol,
                               userIndicatorController: UserIndicatorControllerProtocol = UserIndicatorControllerMock(),
                               appMediator: AppMediatorProtocol = AppMediatorMock(.init()),
                               userSettings: UserSettings = .mock()) -> TimelineViewModel {
        TimelineViewModel(roomProxy: roomProxy ?? JoinedRoomProxyMock(.init(name: "")),
                          focussedEventID: focussedEventID,
                          timelineController: timelineController,
                          userSession: UserSessionMock(.init(userSettings: userSettings)),
                          mediaPlayerProvider: MediaPlayerProviderMock(),
                          userIndicatorController: userIndicatorController,
                          appMediator: appMediator,
                          analyticsService: AnalyticsServiceMock(.init()),
                          emojiProvider: EmojiProvider(userSettings: .mock()),
                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
    }
    
    private func makeReactionEffectsViewModel(item: RoomTimelineItemProtocol, timelineController: TimelineControllerMock? = nil) -> TimelineViewModel {
        makeViewModel(timelineController: timelineController ?? TimelineControllerMock(.init(timelineItems: [item])))
    }
    
    /// Starts a selection the way the app does, by choosing Forward on the item.
    private func startSelection(_ itemID: TimelineItemIdentifier, in viewModel: TimelineViewModel) {
        viewModel.process(viewAction: .handleTimelineItemMenuAction(itemID: itemID, action: .forward(itemID: itemID)))
    }
}

// MARK: - AGENT-PLATFORM (1.0.5, posts in clear): a post or a draft that doesn't open is neither selected nor forwarded

extension TimelineViewModelTests {
    /// The mock room is encrypted, so a post or a draft that came in the clear doesn't open.
    @Test
    func aPostOrADraftSentInTheClearIsNotSelected() {
        let text = TextRoomTimelineItem(eventID: "$1")
        let post = Self.postSentInTheClear(eventID: "$2")
        let draft = Self.draftSentInTheClear(eventID: "$3")
        let viewModel = makeViewModel(items: [text, post, draft])

        startSelection(post.id, in: viewModel)
        startSelection(draft.id, in: viewModel)
        #expect(!viewModel.state.messageSelection.isActive, "Forward on either starts no selection")

        startSelection(text.id, in: viewModel)
        viewModel.process(viewAction: .toggleMessageSelection(itemID: post.id))
        viewModel.process(viewAction: .toggleMessageSelection(itemID: draft.id))
        #expect(viewModel.state.messageSelection.selectedEventIDs == ["$1"])
    }

    /// Selected while it opened, then the room turned encrypted: the forward leaves it out.
    @Test
    func aPostSelectedBeforeTheAnswerTurnedIsLeftOutOfTheForward() async throws {
        let text = TextRoomTimelineItem(eventID: "$1")
        let post = Self.postSentInTheClear(eventID: "$2")
        let room = JoinedRoomProxyMock(.init(name: "", isEncrypted: false))
        let roomInfo = CurrentValueSubject<RoomInfoProxyProtocol, Never>(room.infoPublisher.value)
        room.infoPublisher = roomInfo.asCurrentValuePublisher()
        let viewModel = makeViewModel(roomProxy: room, timelineController: TimelineControllerMock(.init(timelineItems: [text, post])))
        startSelection(text.id, in: viewModel)
        viewModel.process(viewAction: .toggleMessageSelection(itemID: post.id))
        #expect(viewModel.state.messageSelection.selectedEventIDs == ["$1", "$2"], "a room without encryption opens it")

        let turned = deferFulfillment(viewModel.context.$viewState) { $0.roomEncryption == .encrypted }
        roomInfo.send(RoomInfoProxyMock(.init(name: "", isEncrypted: true)))
        try await turned.fulfill()

        let forwarded = deferFulfillment(viewModel.actions) { action in
            if case .displayMessageForwarding = action {
                return true
            }
            return false
        }
        viewModel.process(viewAction: .forwardMessageSelection)
        guard case .displayMessageForwarding(let payload) = try await forwarded.fulfill() else {
            Issue.record("Expected a forward")
            return
        }
        #expect(payload.ids == [text.id])
    }

    private static func postSentInTheClear(eventID: String) -> InteractivePostRoomTimelineItem {
        var post = InteractivePostRoomTimelineItem(id: .event(uniqueID: .init(UUID().uuidString), eventOrTransactionID: .eventID(eventID)),
                                                   body: "a counter",
                                                   timestamp: .mock,
                                                   isOutgoing: false,
                                                   isEditable: false,
                                                   canBeRepliedTo: true,
                                                   sender: .init(id: "@a:spiral.md"),
                                                   post: SpiralAppPost(.init(body: "a counter", appId: "counter", runtime: "1",
                                                                             title: "a counter", aspect: "4:3", stateChannel: "matrix",
                                                                             sha256: String(repeating: "a", count: 64),
                                                                             url: "mxc://spiral.md/abc", fileJson: nil)))
        post.cameInClear = true
        return post
    }

    private static func draftSentInTheClear(eventID: String) -> InteractiveDraftRoomTimelineItem {
        let content = InteractiveDraftContent(body: "a counter", title: "a counter", aspect: "1:1",
                                              source: .inline(manifestJson: #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","capabilities":[]}"#, source: "export default () => null;", sha256: String(repeating: "a", count: 64)),
                                              version: 1, generatedByAgentId: nil, targetRoomId: nil)
        var draft = InteractiveDraftRoomTimelineItem(id: .event(uniqueID: .init(UUID().uuidString), eventOrTransactionID: .eventID(eventID)),
                                                     body: "a counter",
                                                     timestamp: .mock,
                                                     isOutgoing: false,
                                                     isEditable: false,
                                                     canBeRepliedTo: false,
                                                     sender: .init(id: "@assistant-aria:spiral.md"),
                                                     draft: SpiralAppDraft(content))
        draft.cameInClear = true
        return draft
    }
}

// MARK: - Refused sends (1.0.5)

extension TimelineViewModelTests {
    // AGENT-PLATFORM (1.0.5): a reaction, edit or removal refused for a verified user's devices or identity blocks
    // the room's queue, and the message it belongs to has gone out, so it has no send handle. Its red mark used to
    // open nothing, and everything sent after it waited for ever.

    @Test
    func tapSendInfoVerifiedUserFailureOfAMessageOffersTheResolveScreen() async throws {
        // Given a message of ours that encryption refused, still in the send queue
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:matrix.org"])
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(failure))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        timelineController.sendHandleForReturnValue = .mock
        timelineController.pendingSendTargetForReturnValue = .event
        let roomProxy = JoinedRoomProxyMock(.init(name: ""))
        let viewModel = makeViewModel(roomProxy: roomProxy, timelineController: timelineController)

        // When tapping its mark
        let resolver = try await resolverOffered(by: viewModel, tapping: items[0].id, for: failure)

        // Then upstream's resolution runs: withdraw and resend through its send handle
        _ = await resolver.resolve(failure, failure, true)
        #expect(roomProxy.withdrawVerificationAndResendUserIDsSendHandleCalled)
        #expect(!timelineController.retrySendTargetCalled)
    }

    @Test
    func tapSendInfoVerifiedUserFailureOfAReactionOffersTheResolveScreen() async throws {
        // Given a sent message whose reaction encryption refused for someone's unsigned device
        let failure = TimelineItemSendFailure.VerifiedUser.hasUnsignedDevice(devices: ["@bob:matrix.org": ["BOBPHONE"]])
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(failure))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        timelineController.pendingSendTargetForReturnValue = .reaction(key: "👍")
        let roomProxy = JoinedRoomProxyMock(.init(name: ""))
        let viewModel = makeViewModel(roomProxy: roomProxy, timelineController: timelineController)

        // When tapping its mark
        let resolver = try await resolverOffered(by: viewModel, tapping: items[0].id, for: failure)

        // Then sending anyway trusts the device and sends the reaction again
        _ = await resolver.resolve(failure, failure, true)
        #expect(roomProxy.ignoreDeviceTrustDevicesReceivedDevices == ["@bob:matrix.org": ["BOBPHONE"]])
        #expect(timelineController.retrySendTargetReceivedArguments?.itemID == items[0].id)
        #expect(timelineController.retrySendTargetReceivedArguments?.target == .reaction(key: "👍"))
        #expect(!roomProxy.ignoreDeviceTrustAndResendDevicesSendHandleCalled)
    }

    @Test
    func tapSendInfoVerifiedUserFailureOfAnEditResolvesEachUserThenRetriesOnce() async throws {
        // Given a sent message whose edit encryption refused for two people's new identities
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:matrix.org", "@carol:matrix.org"])
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(failure))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        timelineController.pendingSendTargetForReturnValue = .edit
        let roomProxy = JoinedRoomProxyMock(.init(name: ""))
        let viewModel = makeViewModel(roomProxy: roomProxy, timelineController: timelineController)
        let resolver = try await resolverOffered(by: viewModel, tapping: items[0].id, for: failure)

        // When agreeing for the first person, then for the last
        _ = await resolver.resolve(.changedIdentity(users: ["@bob:matrix.org"]), failure, false)
        #expect(roomProxy.withdrawVerificationUserIDsReceivedUserIDs == ["@bob:matrix.org"])
        #expect(!timelineController.retrySendTargetCalled, "nothing is sent before the last answer")
        _ = await resolver.resolve(.changedIdentity(users: ["@carol:matrix.org"]), failure, true)

        // Then each answer withdraws only its own person, and the edit goes again once
        #expect(roomProxy.withdrawVerificationUserIDsReceivedUserIDs == ["@carol:matrix.org"])
        #expect(timelineController.retrySendTargetCallsCount == 1)
        #expect(timelineController.retrySendTargetReceivedArguments?.target == .edit)

        // And «Retry» sends it again too
        _ = await resolver.resend()
        #expect(timelineController.retrySendTargetCallsCount == 2)
    }
    
    @Test
    func tapSendInfoVerifiedUserFailureOfARemovalRetriesTheRemoval() async throws {
        // Given a sent message whose removal encryption refused
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:matrix.org"])
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(failure))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        timelineController.pendingSendTargetForReturnValue = .redaction
        let viewModel = makeViewModel(timelineController: timelineController)
        let resolver = try await resolverOffered(by: viewModel, tapping: items[0].id, for: failure)
        
        // When withdrawing and sending
        _ = await resolver.resolve(failure, failure, true)
        
        // Then the removal goes again
        #expect(timelineController.retrySendTargetReceivedArguments?.target == .redaction)
    }
    
    @Test
    func tapSendInfoVerifiedUserFailureWithNothingPendingOffersNothing() async throws {
        // Given a failed mark whose item has neither a send handle nor anything pending any more
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:matrix.org"])
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(failure))]
        let viewModel = makeViewModel(timelineController: TimelineControllerMock(.init(timelineItems: items)))
        
        // When tapping it, then no sheet is asked for
        let deferred = deferFailure(viewModel.actions, timeout: .milliseconds(300)) { action in
            if case .displayResolveSendFailure = action { true } else { false }
        }
        viewModel.process(viewAction: .itemSendInfoTapped(itemID: items[0].id))
        try await deferred.fulfill()
    }
    
    @Test
    func tapSendInfoVerifiedUserFailureNamingNoOneShowsTheAlertInstead() async throws {
        // Given a refusal that names nobody, which Element's resolve screen can't be built for
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(.hasUnsignedDevice(devices: [:])))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        timelineController.pendingSendTargetForReturnValue = .reaction(key: "👍")
        let viewModel = makeViewModel(timelineController: timelineController)
        
        // When tapping its mark
        let deferred = deferFailure(viewModel.actions, timeout: .milliseconds(300)) { action in
            if case .displayResolveSendFailure = action { true } else { false }
        }
        viewModel.process(viewAction: .itemSendInfoTapped(itemID: items[0].id))
        try await deferred.fulfill()
        
        // Then the plain alert offers its way out instead of a sheet that would stop the app
        #expect(viewModel.state.bindings.alertInfo?.title == L10n.commonSendingFailed)
        #expect(viewModel.state.bindings.alertInfo?.verticalButtons?.count == 2)
    }
    
    @Test
    func aRefusedReactionCanBeDiscardedFromTheResolveScreen() async throws {
        // Given the resolve screen for a sent message's refused reaction
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:matrix.org"])
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(failure))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        timelineController.pendingSendTargetForReturnValue = .reaction(key: "👍")
        let roomProxy = JoinedRoomProxyMock(.init(name: ""))
        let viewModel = makeViewModel(roomProxy: roomProxy, timelineController: timelineController)
        let resolver = try await resolverOffered(by: viewModel, tapping: items[0].id, for: failure)
        let screen = ResolveVerifiedUserSendFailureScreenViewModel(failure: failure, resolver: resolver, userIndicatorController: UserIndicatorControllerMock())
        #expect(screen.context.viewState.discardButtonTitle == L10n.actionDiscard)
        
        // When discarding it
        let deferred = deferFulfillment(screen.actionsPublisher) { $0 == .dismiss }
        screen.context.send(viewAction: .discard)
        try await deferred.fulfill()
        
        // Then the reaction is dropped, nobody's trust is touched and nothing is sent
        #expect(timelineController.abortSendTargetReceivedArguments?.itemID == items[0].id)
        #expect(timelineController.abortSendTargetReceivedArguments?.target == .reaction(key: "👍"))
        #expect(!roomProxy.withdrawVerificationUserIDsCalled)
        #expect(!timelineController.retrySendTargetCalled)
    }
    
    @Test
    func aRetryThatFindsNothingToSendClosesTheSheetWithoutAnError() async throws {
        // Given the resolve screen for a refused edit
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:matrix.org"])
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(failure))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        timelineController.pendingSendTargetForReturnValue = .edit
        let viewModel = makeViewModel(timelineController: timelineController)
        let resolver = try await resolverOffered(by: viewModel, tapping: items[0].id, for: failure)
        
        // When the retry fails, then each answer says so, for the screen to show it
        timelineController.retrySendTargetReturnValue = .failure(.generic)
        let failed = await resolver.resend()
        let resolvedThenFailed = await resolver.resolve(failure, failure, true)
        #expect(throws: (any Error).self) { try failed.get() }
        #expect(throws: (any Error).self) { try resolvedThenFailed.get() }
        
        // When the retry finds nothing left to send, it already went: the sheet closes with no error
        timelineController.retrySendTargetReturnValue = .success(false)
        let indicators = UserIndicatorControllerMock()
        let screen = ResolveVerifiedUserSendFailureScreenViewModel(failure: failure, resolver: resolver, userIndicatorController: indicators)
        let deferred = deferFulfillment(screen.actionsPublisher) { $0 == .dismiss }
        screen.context.send(viewAction: .resend)
        try await deferred.fulfill()
        #expect(!indicators.submitIndicatorDelayCalled)
    }
    
    @Test(arguments: [true, false])
    func aFailedRetryOrRemovalFromTheAlertSaysSo(retrying: Bool) async throws {
        // Given the plain alert for a refusal that names no one
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(.hasUnsignedDevice(devices: [:])))]
        let timelineController = TimelineControllerMock(.init(timelineItems: items))
        timelineController.pendingSendTargetForReturnValue = .reaction(key: "👍")
        timelineController.retrySendTargetReturnValue = .failure(.generic)
        timelineController.abortSendTargetReturnValue = .failure(.generic)
        let indicators = UserIndicatorControllerMock()
        let viewModel = makeViewModel(timelineController: timelineController, userIndicatorController: indicators)
        viewModel.process(viewAction: .itemSendInfoTapped(itemID: items[0].id))
        let buttons = try #require(viewModel.state.bindings.alertInfo?.verticalButtons)
        
        // When its Retry or its Discard fails
        let tap = try #require(buttons[retrying ? 0 : 1].action)
        tap()
        for _ in 0..<500 where !indicators.submitIndicatorDelayCalled {
            await Task.yield()
        }
        
        // Then the person is told
        #expect(indicators.submitIndicatorDelayReceivedArguments?.indicator.title == L10n.errorUnknown)
    }
    
    @Test
    func thePinsOfferTheResolveScreenToo() async throws {
        // Given a pin whose reaction encryption refused
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:matrix.org"])
        let items = [TextRoomTimelineItem(eventID: "t1", sendFailure: .verifiedUser(failure))]
        let timelineController = TimelineControllerMock(.init(timelineKind: .pinned, timelineItems: items))
        timelineController.pendingSendTargetForReturnValue = .reaction(key: "👍")
        let coordinator = PinnedEventsTimelineScreenCoordinator(parameters: .init(roomProxy: JoinedRoomProxyMock(.init(name: "")),
                                                                                  timelineController: timelineController,
                                                                                  userSession: UserSessionMock(.init()),
                                                                                  mediaPlayerProvider: MediaPlayerProviderMock(),
                                                                                  appMediator: AppMediatorMock(.init()),
                                                                                  analytics: AnalyticsServiceMock(.init()),
                                                                                  emojiProvider: EmojiProvider(userSettings: .mock()),
                                                                                  linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                                                                  timelineControllerFactory: TimelineControllerFactoryMock(.init()),
                                                                                  userIndicatorController: UserIndicatorControllerMock()))
        coordinator.start()
        
        // When tapping its mark, then the pins' flow is asked for the sheet
        let deferred = deferFulfillment(coordinator.actions, timeout: .seconds(1)) { action in
            if case .displayResolveSendFailure(failure, _) = action { true } else { false }
        }
        coordinator.timelineViewModel.context.send(viewAction: .itemSendInfoTapped(itemID: items[0].id))
        try await deferred.fulfill()
    }
    
    /// Taps the send info of `itemID` and returns the resolver of the resolve screen it asks for, for `failure`.
    private func resolverOffered(by viewModel: TimelineViewModel,
                                 tapping itemID: TimelineItemIdentifier,
                                 for failure: TimelineItemSendFailure.VerifiedUser) async throws -> VerifiedUserSendFailureResolver {
        var offered: VerifiedUserSendFailureResolver?
        let deferred = deferFulfillment(viewModel.actions, timeout: .seconds(1)) { action in
            guard case let .displayResolveSendFailure(actionFailure, resolver) = action, actionFailure == failure else { return false }
            offered = resolver
            return true
        }
        viewModel.process(viewAction: .itemSendInfoTapped(itemID: itemID))
        try await deferred.fulfill()
        return try #require(offered)
    }
}

private extension TextRoomTimelineItem {
    init(text: String, sender: String, addReactions: Bool = false, addReadReceipts: [ReadReceipt] = []) {
        let reactions = addReactions ? [AggregatedReaction(accountOwnerID: "bob", key: "🦄", senders: [ReactionSender(id: sender, timestamp: Date())])] : []
        self.init(id: .randomEvent,
                  timestamp: .mock,
                  isOutgoing: sender == "bob",
                  isEditable: sender == "bob",
                  canBeRepliedTo: true,
                  sender: .init(id: "@\(sender):server.com", displayName: sender),
                  content: .init(body: text),
                  properties: RoomTimelineItemProperties(reactions: reactions, orderedReadReceipts: addReadReceipts))
    }
    
    func reacted(by senderID: String, at timestamp: Date) -> TextRoomTimelineItem {
        var item = self
        item.properties.reactions = [AggregatedReaction(accountOwnerID: "bob", key: "🎉", senders: [ReactionSender(id: senderID, timestamp: timestamp)])]
        return item
    }
}

private extension SeparatorRoomTimelineItem {
    init(uniqueID: TimelineItemIdentifier.UniqueID) {
        self.init(id: .virtual(uniqueID: uniqueID), timestamp: .mock)
    }
}

private extension TextRoomTimelineItem {
    init(eventID: String) {
        self.init(id: .event(uniqueID: .init(UUID().uuidString), eventOrTransactionID: .eventID(eventID)),
                  timestamp: .mock,
                  isOutgoing: false,
                  isEditable: false,
                  canBeRepliedTo: true,
                  sender: .init(id: ""),
                  content: .init(body: "Hello, World!"))
    }
}

private extension TextRoomTimelineItem {
    init(eventID: String, keyForwarder: TimelineItemKeyForwarder) {
        self.init(id: .event(uniqueID: .init(UUID().uuidString), eventOrTransactionID: .eventID(eventID)),
                  timestamp: .mock,
                  isOutgoing: false,
                  isEditable: false,
                  canBeRepliedTo: true,
                  sender: .init(id: ""),
                  content: .init(body: "Hello, World!"),
                  properties: RoomTimelineItemProperties(encryptionForwarder: keyForwarder))
    }
}

private extension TextRoomTimelineItem {
    init(eventID: String, encryptionAuthenticity: EncryptionAuthenticity) {
        self.init(id: .event(uniqueID: .init(UUID().uuidString), eventOrTransactionID: .eventID(eventID)),
                  timestamp: .mock,
                  isOutgoing: false,
                  isEditable: false,
                  canBeRepliedTo: true,
                  sender: .init(id: ""),
                  content: .init(body: "Hello, World!"),
                  properties: RoomTimelineItemProperties(encryptionAuthenticity: encryptionAuthenticity))
    }
}

private extension TextRoomTimelineItem {
    init(eventID: String, sendFailure: TimelineItemSendFailure) {
        self.init(id: .event(uniqueID: .init(UUID().uuidString), eventOrTransactionID: .eventID(eventID)),
                  timestamp: .mock,
                  isOutgoing: true,
                  isEditable: false,
                  canBeRepliedTo: true,
                  sender: .init(id: ""),
                  content: .init(body: "Hello, World!"),
                  properties: RoomTimelineItemProperties(deliveryStatus: .sendingFailed(sendFailure)))
    }
}

private extension TimelineItemSender {
    init(with proxy: RoomMemberProxyMock) {
        self.init(id: proxy.userID,
                  displayName: proxy.displayName ?? "",
                  isDisplayNameAmbiguous: false,
                  avatarURL: proxy.avatarURL)
    }
}

private extension TimelineItemKeyForwarder {
    static var test: TimelineItemKeyForwarder {
        TimelineItemKeyForwarder(id: "@alice:matrix.org", displayName: "alice")
    }
}
