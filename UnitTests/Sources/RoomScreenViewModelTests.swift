//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Synchronization
import Testing

@MainActor
// swiftlint:disable:next type_body_length
final class RoomScreenViewModelTests {
    @Test("The pinned events banner loads, counts pins and follows timeline updates and scrolling")
    func pinnedEventsBanner() async throws {
        var configuration = JoinedRoomProxyMockConfiguration()
        let (stream, continuation) = AsyncStream.makeStream(of: TimelineProxyProtocol.self)
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(configuration))
        let roomProxyMock = JoinedRoomProxyMock(configuration)
        // setup a way to inject the mock of the pinned events timeline
        roomProxyMock.pinnedEventsTimelineClosure = {
            guard let timeline = await stream.first() else {
                fatalError()
            }
            
            return .success(timeline)
        }
        // setup the room proxy actions publisher
        roomProxyMock.infoPublisher = infoSubject.asCurrentValuePublisher()
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        // check if in the default state is not showing but is indeed loading
        var deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            viewState.pinnedEventsBannerState.isEmpty
        }
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.pinnedEventsBannerState.isLoading)
        #expect(!viewModel.context.viewState.shouldShowPinnedEventsBanner)
        
        // check if if after the pinned event ids are set the banner is still in a loading state, but is both loading and showing with a counter
        deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            viewState.pinnedEventsBannerState.count == 2
        }
        configuration.pinnedEventIDs = ["test1", "test2"]
        infoSubject.send(RoomInfoProxyMock(configuration))
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.pinnedEventsBannerState.isLoading)
        #expect(viewModel.context.viewState.shouldShowPinnedEventsBanner)
        #expect(viewModel.context.viewState.pinnedEventsBannerState.selectedPinnedIndex == 1)
        
        // setup the loaded pinned events injection in the timeline
        let pinnedTimelineMock = TimelineProxyMock()
        let pinnedTimelineItemProviderMock = TimelineItemProviderMock()
        let providerUpdateSubject = PassthroughSubject<([TimelineItemProxy], TimelinePaginationState), Never>()
        pinnedTimelineItemProviderMock.updatePublisher = providerUpdateSubject.eraseToAnyPublisher()
        pinnedTimelineMock.timelineItemProvider = pinnedTimelineItemProviderMock
        pinnedTimelineItemProviderMock.itemProxies = [.event(.init(item: EventTimelineItem(configuration: .init(eventID: "test1")), uniqueID: .init("1"))),
                                                      .event(.init(item: EventTimelineItem(configuration: .init(eventID: "test2")), uniqueID: .init("2")))]
        
        // check if the banner is now in a loaded state and is showing the counter
        deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            !viewState.pinnedEventsBannerState.isLoading
        }
        continuation.yield(pinnedTimelineMock)
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.pinnedEventsBannerState.count == 2)
        #expect(viewModel.context.viewState.shouldShowPinnedEventsBanner)
        #expect(viewModel.context.viewState.pinnedEventsBannerState.selectedPinnedIndex == 1)
        
        // check if the banner is updating alongside the timeline
        deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            viewState.pinnedEventsBannerState.count == 3
        }
        providerUpdateSubject.send(([.event(.init(item: EventTimelineItem(configuration: .init(eventID: "test1")), uniqueID: .init("1"))),
                                     .event(.init(item: EventTimelineItem(configuration: .init(eventID: "test2")), uniqueID: .init("2"))),
                                     .event(.init(item: EventTimelineItem(configuration: .init(eventID: "test3")), uniqueID: .init("3")))], .initial))
        try await deferred.fulfill()
        #expect(!viewModel.context.viewState.pinnedEventsBannerState.isLoading)
        #expect(viewModel.context.viewState.shouldShowPinnedEventsBanner)
        #expect(viewModel.context.viewState.pinnedEventsBannerState.selectedPinnedIndex == 1)
        
        // check how the scrolling changes the banner visibility
        viewModel.timelineHasScrolled(direction: .top)
        #expect(!viewModel.context.viewState.shouldShowPinnedEventsBanner)
        
        viewModel.timelineHasScrolled(direction: .bottom)
        #expect(viewModel.context.viewState.shouldShowPinnedEventsBanner)
    }
    
    @Test("Tapping the pinned events banner focuses the shown pin and moves to the previous one")
    func pinnedEventsBannerSelection() async throws {
        let roomProxyMock = JoinedRoomProxyMock(.init())
        roomProxyMock.loadOrFetchEventDetailsForReturnValue = .success(TimelineEventSDKMock())
        // setup a way to inject the mock of the pinned events timeline
        let pinnedTimelineMock = TimelineProxyMock()
        let pinnedTimelineItemProviderMock = TimelineItemProviderMock()
        pinnedTimelineMock.timelineItemProvider = pinnedTimelineItemProviderMock
        pinnedTimelineItemProviderMock.updatePublisher = Empty<([TimelineItemProxy], TimelinePaginationState), Never>().eraseToAnyPublisher()
        pinnedTimelineItemProviderMock.itemProxies = [.event(.init(item: EventTimelineItem(configuration: .init(eventID: "test1")), uniqueID: .init("1"))),
                                                      .event(.init(item: EventTimelineItem(configuration: .init(eventID: "test2")), uniqueID: .init("2"))),
                                                      .event(.init(item: EventTimelineItem(configuration: .init(eventID: "test3")), uniqueID: .init("3")))]
        roomProxyMock.pinnedEventsTimelineReturnValue = .success(pinnedTimelineMock)
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: "test1",
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        // check if the banner is now in a loaded state and is showing the counter
        var deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            !viewState.pinnedEventsBannerState.isLoading
        }
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.pinnedEventsBannerState.count == 3)
        #expect(viewModel.context.viewState.shouldShowPinnedEventsBanner)
        // And that is actually displaying the `initialSelectedPinEventID` which is gthe first one in the list
        #expect(viewModel.context.viewState.pinnedEventsBannerState.selectedPinnedIndex == 0)
        
        // check if the banner scrolls when tapping the previous pin
        deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            viewState.pinnedEventsBannerState.selectedPinnedIndex == 2
        }
        let deferredAction = deferFulfillment(viewModel.actions) { action in
            if case let .focusEvent(eventID) = action {
                return eventID == "test1"
            }
            return false
        }
        viewModel.context.send(viewAction: .tappedPinnedEventsBanner)
        try await deferred.fulfill()
        try await deferredAction.fulfill()
        
        // check if the banner scrolls to the specific selected pin
        deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            viewState.pinnedEventsBannerState.selectedPinnedIndex == 1
        }
        viewModel.setSelectedPinnedEventID("test2")
        try await deferred.fulfill()
    }
    
    @Test("Tapping a pin from a thread focuses the thread root and opens the thread on that pin")
    func pinnedEventsBannerThreadedSelection() async throws {
        let userSettings = UserSettings.mock()
        userSettings.app.threadsEnabled = true
        let userSession = UserSessionMock(.init(userSettings: userSettings))
        
        let roomProxyMock = JoinedRoomProxyMock(.init())
        let eventMock = TimelineEventSDKMock()
        eventMock.threadRootEventIdReturnValue = "thread"
        roomProxyMock.loadOrFetchEventDetailsForReturnValue = .success(eventMock)
        
        // setup a way to inject the mock of the pinned events timeline
        let pinnedTimelineMock = TimelineProxyMock()
        let pinnedTimelineItemProviderMock = TimelineItemProviderMock()
        pinnedTimelineMock.timelineItemProvider = pinnedTimelineItemProviderMock
        pinnedTimelineItemProviderMock.updatePublisher = Empty<([TimelineItemProxy], TimelinePaginationState), Never>().eraseToAnyPublisher()
        pinnedTimelineItemProviderMock.itemProxies = [.event(.init(item: EventTimelineItem(configuration: .init(eventID: "test1")), uniqueID: .init("1"))),
                                                      .event(.init(item: EventTimelineItem(configuration: .init(eventID: "test2")), uniqueID: .init("2"))),
                                                      .event(.init(item: EventTimelineItem(configuration: .init(eventID: "test3")), uniqueID: .init("3")))]
        roomProxyMock.pinnedEventsTimelineReturnValue = .success(pinnedTimelineMock)
        
        let viewModel = RoomScreenViewModel(userSession: userSession,
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: "test1",
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        // check if the banner is now in a loaded state and is showing the counter
        var deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            !viewState.pinnedEventsBannerState.isLoading
        }
        try await deferred.fulfill()
        #expect(viewModel.context.viewState.pinnedEventsBannerState.count == 3)
        #expect(viewModel.context.viewState.shouldShowPinnedEventsBanner)
        // And that is actually displaying the `initialSelectedPinEventID` which is gthe first one in the list
        #expect(viewModel.context.viewState.pinnedEventsBannerState.selectedPinnedIndex == 0)
        
        // check if the banner scrolls when tapping the previous pin
        deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            viewState.pinnedEventsBannerState.selectedPinnedIndex == 2
        }
        let deferredAction1 = deferFulfillment(viewModel.actions) { action in
            if case let .focusEvent(threadRootEventID) = action {
                return threadRootEventID == "thread"
            }
            return false
        }
        let deferredAction2 = deferFulfillment(viewModel.actions) { action in
            if case let .displayThread(threadRootEventID, focussedEventID) = action {
                return threadRootEventID == "thread" && focussedEventID == "test1"
            }
            return false
        }
        
        viewModel.context.send(viewAction: .tappedPinnedEventsBanner)
        try await deferred.fulfill()
        try await deferredAction1.fulfill()
        try await deferredAction2.fulfill()
    }
    
    @Test("The room title, avatar and call state follow room info updates")
    func roomInfoUpdate() async throws {
        var configuration = JoinedRoomProxyMockConfiguration(id: "TestID", name: "StartingName", avatarURL: nil, hasOngoingCall: false)
        let roomProxyMock = JoinedRoomProxyMock(configuration)
        
        let powerLevelsMock = RoomPowerLevelsProxyMock(.init())
        powerLevelsMock.canOwnUserJoinCallReturnValue = false
        
        let roomInfoProxyMock = RoomInfoProxyMock(configuration)
        roomInfoProxyMock.powerLevels = powerLevelsMock
        
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(roomInfoProxyMock)
        roomProxyMock.infoPublisher = infoSubject.asCurrentValuePublisher()
        
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        #expect(viewModel.state.roomTitle == "StartingName")
        #expect(viewModel.state.roomAvatar == .room(id: "TestID", name: "StartingName", avatarURL: nil))
        #expect(!viewModel.state.canJoinCall)
        #expect(!viewModel.state.hasOngoingCall)
        
        let deferred = deferFulfillment(viewModel.context.$viewState) { viewState in
            viewState.roomTitle == "NewName" &&
                viewState.roomAvatar == .room(id: "TestID", name: "NewName", avatarURL: .mockMXCAvatar) &&
                viewState.canJoinCall &&
                viewState.hasOngoingCall
        }
        
        configuration.name = "NewName"
        configuration.avatarURL = .mockMXCAvatar
        configuration.hasOngoingCall = true
        
        infoSubject.send(RoomInfoProxyMock(configuration))
        
        try await deferred.fulfill()
    }
    
    @Test("The call button hides only while a call is ongoing in this room")
    func callButtonVisibility() async throws {
        // Given a room screen with no ongoing call.
        let ongoingCallRoomIDSubject = CurrentValueSubject<String?, Never>(nil)
        let roomProxyMock = JoinedRoomProxyMock(.init(id: "MyRoomID"))
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: ongoingCallRoomIDSubject.asCurrentValuePublisher(),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        #expect(viewModel.state.shouldShowCallButton)
        
        // When a call starts in this room.
        var deferred = deferFulfillment(viewModel.context.$viewState) { !$0.shouldShowCallButton }
        ongoingCallRoomIDSubject.send("MyRoomID")
        try await deferred.fulfill()
        
        // Then the call button should be hidden.
        #expect(!viewModel.state.shouldShowCallButton)
        
        // When a call starts in a different room.
        deferred = deferFulfillment(viewModel.context.$viewState) { $0.shouldShowCallButton }
        ongoingCallRoomIDSubject.send("OtherRoomID")
        try await deferred.fulfill()
        
        // Then the call button should be shown again.
        #expect(viewModel.state.shouldShowCallButton)
        
        // When the call from the other room finishes.
        let deferredFailure = deferFailure(viewModel.context.$viewState, timeout: .milliseconds(300)) { !$0.shouldShowCallButton }
        ongoingCallRoomIDSubject.send(nil)
        try await deferredFailure.fulfill()
        
        // Then the call button should remain visible shown.
        #expect(viewModel.state.shouldShowCallButton)
    }

    // AGENT-PLATFORM (Brief 0063): native voice call routing.
    @Test
    func directTaggedGroupCanStartNativeVoiceCall() {
        let roomProxyMock = JoinedRoomProxyMock(.init(isDirect: true, hasOngoingCall: false))
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())

        #expect(!viewModel.state.isDM)
        #expect(viewModel.state.canStartGroupVoiceCall)
    }
    
    /// An agent added to the DM is a member too, and can come first: the badge is the person's (357 item 4).
    @Test
    func theVerificationBadgeIsTheDMsPerson() async throws {
        let agent = RoomMemberProxyMock(with: .init(userID: "@assistant-me:matrix.org", membership: .join))
        let roomProxyMock = JoinedRoomProxyMock(.init(isDirect: true, members: [agent, .mockMe], heroes: [.mockAlice]))
        let clientProxy = ClientProxyMock(.init())
        var askedFor: [String] = []
        clientProxy.userIdentityForFallBackToServerClosure = { userID, _ in
            askedFor.append(userID)
            return .success(UserIdentityProxyMock(.init()))
        }
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        for _ in 0..<100 where askedFor.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        
        #expect(viewModel.state.isDM)
        #expect(askedFor.first == RoomMemberProxyMock.mockAlice.userID)
        #expect(!askedFor.contains(agent.userID))
    }
    
    /// AGENT-PLATFORM (operator 2026-12-12): the header says «Connecting…» while sync isn't live, after a second of the
    /// server being unreachable, and stops the moment sync is live.
    @Test
    func theHeaderConnectsWhileSyncIsntLive() async throws {
        let loading = CurrentValueSubject<ClientProxyLoadingState, Never>(.notLoading)
        let reachability = CurrentValueSubject<HomeserverReachability, Never>(.reachable)
        let clientProxy = ClientProxyMock(.init())
        clientProxy.loadingStatePublisher = .init(loading)
        clientProxy.homeserverReachabilityPublisher = .init(reachability)
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                            roomProxy: JoinedRoomProxyMock(.init()),
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        func waitUntil(_ isConnecting: Bool) async throws {
            for _ in 0..<200 where viewModel.state.isConnecting != isConnecting {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(viewModel.state.isConnecting == isConnecting)
        }
        
        try await Task.sleep(for: .milliseconds(50))
        #expect(!viewModel.state.isConnecting)
        
        loading.send(.loading)
        try await waitUntil(true)
        loading.send(.notLoading)
        try await waitUntil(false)
        
        reachability.send(.unreachable)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!viewModel.state.isConnecting, "A blip under a second doesn't show")
        try await waitUntil(true)
        reachability.send(.reachable)
        try await waitUntil(false)
    }
    
    /// A room opened offline says «Connecting…» at once rather than after the blip's second.
    @Test
    func aRoomOpenedOfflineConnectsAtOnce() async throws {
        let clientProxy = ClientProxyMock(.init())
        clientProxy.homeserverReachabilityPublisher = .init(.unreachable)
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                            roomProxy: JoinedRoomProxyMock(.init()),
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        for _ in 0..<30 where !viewModel.state.isConnecting {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(viewModel.state.isConnecting, "Within 0.3 s, well before the blip's second")
    }
    
    @Test
    func leavingNamesNoLatestEvent() async {
        let roomProxyMock = JoinedRoomProxyMock(.init(id: "MyRoomID"))
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        viewModel.stop()
        try? await Task.sleep(for: .milliseconds(20))
        
        // The timeline names the newest row you've seen instead (`TimelineOpeningTests`).
        #expect(!roomProxyMock.markAsReadReceiptTypeCalled)
    }
    
    @Test("Stopping the room closes its open media preview at once")
    func stop() async throws {
        let roomProxyMock = JoinedRoomProxyMock(.init(id: "MyRoomID"))
        roomProxyMock.markAsReadReceiptTypeReturnValue = .success(())
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        let item = FileRoomTimelineItem(id: .randomEvent,
                                        timestamp: .mock,
                                        isOutgoing: false,
                                        isEditable: false,
                                        canBeRepliedTo: true,
                                        sender: .init(id: ""),
                                        content: .init(filename: "Important file.pdf",
                                                       source: try? .init(url: .mockMXCFile, mimeType: "document/pdf"),
                                                       fileSize: 2453,
                                                       thumbnailSource: nil,
                                                       contentType: .pdf))
        let timelineController = TimelineControllerMock(.init(timelineKind: .media(.mediaFilesScreen), timelineItems: [item]))
        let mediaPreviewViewModel = TimelineMediaPreviewViewModel(initialItem: item,
                                                                  timelineViewModel: TimelineViewModel.mock(timelineKind: timelineController.timelineKind,
                                                                                                            timelineController: timelineController),
                                                                  mediaProvider: MediaProviderMock(.init()),
                                                                  photoLibraryManager: PhotoLibraryManagerMock(.init()),
                                                                  userIndicatorController: UserIndicatorControllerMock(),
                                                                  appMediator: AppMediatorMock())
        viewModel.displayMediaPreview(mediaPreviewViewModel)
        
        // AGENT-PLATFORM: Spiral's own media viewer closes on the preview's immediate dismissal, not QuickLook's driver.
        let deferred = deferFulfillment(mediaPreviewViewModel.immediateDismissalPublisher) { _ in true }
        viewModel.stop()
        try await deferred.fulfill()
        
        #expect(viewModel.context.mediaPreviewViewModel == nil)
    }
    
    // MARK: - Knock Requests
    
    @Test("The knock requests banner shows unseen requests and hides once they are handled")
    func knockRequestBanner() async throws {
        let roomProxyMock = JoinedRoomProxyMock(.init(knockRequestsState: .loaded([KnockRequestProxyMock(.init(eventID: "1", userID: "@alice:matrix.org", displayName: "Alice", reason: "Hello World!")),
                                                                                   // This one should be filtered
                                                                                   KnockRequestProxyMock(.init(eventID: "2", userID: "@bob:matrix.org", isSeen: true))]),
                                                      joinRule: .knock))
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        var deferred = deferFulfillment(viewModel.context.$viewState) { state in
            state.shouldSeeKnockRequests &&
                state.unseenKnockRequests == [.init(displayName: "Alice", avatarURL: nil, userID: "@alice:matrix.org", reason: "Hello World!", eventID: "1")]
        }
        try await deferred.fulfill()
        
        let deferredAction = deferFulfillment(viewModel.actions) { $0 == .displayKnockRequests }
        viewModel.context.send(viewAction: .viewKnockRequests)
        try await deferredAction.fulfill()
        
        deferred = deferFulfillment(viewModel.context.$viewState) { state in
            state.handledEventIDs == ["1"] &&
                !state.shouldSeeKnockRequests
        }
        viewModel.context.send(viewAction: .acceptKnock(eventID: "1"))
        try await deferred.fulfill()
    }
    
    @Test("Dismissing the knock requests banner marks all its requests as seen")
    func knockRequestBannerMarkAsSeen() async throws {
        let roomProxyMock = JoinedRoomProxyMock(.init(knockRequestsState: .loaded([KnockRequestProxyMock(.init(eventID: "1", userID: "@alice:matrix.org", displayName: "Alice", reason: "Hello World!")),
                                                                                   // This one should be filtered
                                                                                   KnockRequestProxyMock(.init(eventID: "2", userID: "@bob:matrix.org"))]),
                                                      joinRule: .knock))
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        var deferred = deferFulfillment(viewModel.context.$viewState) { state in
            state.shouldSeeKnockRequests &&
                state.unseenKnockRequests == [.init(displayName: "Alice", avatarURL: nil, userID: "@alice:matrix.org", reason: "Hello World!", eventID: "1"),
                                              .init(displayName: nil, avatarURL: nil, userID: "@bob:matrix.org", reason: nil, eventID: "2")]
        }
        try await deferred.fulfill()
        
        deferred = deferFulfillment(viewModel.context.$viewState) { state in
            state.handledEventIDs == ["1", "2"] &&
                !state.shouldSeeKnockRequests
        }
        viewModel.context.send(viewAction: .dismissKnockRequests)
        try await deferred.fulfill()
    }
    
    @Test("The knock requests banner stays hidden while the requests are loading")
    func loadingKnockRequests() async throws {
        let roomProxyMock = JoinedRoomProxyMock(.init(knockRequestsState: .loading,
                                                      joinRule: .knock))
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        // Loading state just does not appear at all
        let deferred = deferFulfillment(viewModel.context.$viewState) { !$0.shouldSeeKnockRequests }
        try await deferred.fulfill()
    }
    
    @Test("The knock requests banner stays hidden when the user can't invite")
    func knockRequestsBannerDoesNotAppearIfUserHasNoPermission() async throws {
        let roomProxyMock = JoinedRoomProxyMock(.init(knockRequestsState: .loaded([KnockRequestProxyMock(.init(eventID: "1", userID: "@alice:matrix.org", displayName: "Alice", reason: "Hello World!"))]),
                                                      joinRule: .knock,
                                                      powerLevelsConfiguration: .init(canUserInvite: false)))
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        let deferred = deferFulfillment(viewModel.context.$viewState) { state in
            state.unseenKnockRequests == [.init(displayName: "Alice", avatarURL: nil, userID: "@alice:matrix.org", reason: "Hello World!", eventID: "1")] &&
                !state.shouldSeeKnockRequests
        }
        try await deferred.fulfill()
    }
    
    @Test("The permission to send messages checks the encrypted event type in encrypted rooms", arguments: [true, false])
    func canSendMessageUsesEncryptedEventTypeInEncryptedRooms(isEncrypted: Bool) {
        let roomProxyMock = JoinedRoomProxyMock(.init(isEncrypted: isEncrypted))
        let powerLevelsMock = RoomPowerLevelsProxyMock(.init())
        // Matches the issue: m.room.message restricted, m.room.encrypted allowed.
        powerLevelsMock.canOwnUserSendMessageClosure = { $0 == .roomEncrypted }
        let roomInfoMock = RoomInfoProxyMock(.init(isEncrypted: isEncrypted))
        roomInfoMock.powerLevels = powerLevelsMock
        roomProxyMock.infoPublisher = CurrentValueSubject(roomInfoMock).asCurrentValuePublisher()
        
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        #expect(viewModel.context.viewState.canSendMessage == isEncrypted)
    }
    
    // MARK: - History Sharing
    
    @Test("The shared history badge shows only in encrypted rooms with shared or world readable history")
    func roomWithSharedHistoryDisplaysBadge() async throws {
        var configuration = JoinedRoomProxyMockConfiguration(isEncrypted: false, historyVisibility: .joined)
        let infoSubject = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(configuration))
        let roomProxyMock = JoinedRoomProxyMock(configuration)
        
        // setup the room proxy actions publisher
        roomProxyMock.infoPublisher = infoSubject.asCurrentValuePublisher()
        let viewModel = RoomScreenViewModel(userSession: UserSessionMock(.init()),
                                            roomProxy: roomProxyMock,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock())
        
        let deferredInvisible = deferFailure(viewModel.context.$viewState,
                                             timeout: .milliseconds(300),
                                             message: "The icon should be hidden when the room history visibility is not .shared or .worldReadable") { viewState in
            viewState.roomHistorySharingState != nil
        }
        try await deferredInvisible.fulfill()
        
        configuration.historyVisibility = .shared
        infoSubject.send(RoomInfoProxyMock(configuration))
        let deferredInvisibleUnencrypted = deferFailure(viewModel.context.$viewState,
                                                        timeout: .milliseconds(300),
                                                        message: "The icon should not be shown when the room is unencrypted") { viewState in
            viewState.roomHistorySharingState != nil
        }
        try await deferredInvisibleUnencrypted.fulfill()
        
        configuration.isEncrypted = true
        infoSubject.send(RoomInfoProxyMock(configuration))
        let deferredShared = deferFulfillment(viewModel.context.$viewState,
                                              message: "The icon should be shown when the room history visibility is .shared") { viewState in
            viewState.roomHistorySharingState == .shared
        }
        try await deferredShared.fulfill()
        
        configuration.historyVisibility = .worldReadable
        infoSubject.send(RoomInfoProxyMock(configuration))
        let deferredWorldReadable = deferFulfillment(viewModel.context.$viewState,
                                                     message: "The icon should be shown when the room history visibility is .worldReadable") { viewState in
            viewState.roomHistorySharingState == .worldReadable
        }
        try await deferredWorldReadable.fulfill()
    }

    // MARK: - Agent tools seed, read again on a re-join (AGENT-PLATFORM: defect 13, W6 § 6.2)
    
    // A kick and re-add publish nothing, and the seed is stamped by the phone's clock, so a phone ahead of the server
    // keeps a seed read before the kick. Each new local-agent re-join reads the seed once more, told apart by event.
    
    private static let toolsAgent = "@assistant-a:matrix.org"
    
    /// An agent on another server: its re-join reads nothing again.
    private static let remoteAgent = "@assistant-b:example.org"
    
    private static func agentMember(_ eventID: String, _ membership: String, previous: String?, ts: Double,
                                    agent: String = toolsAgent) -> TimelineItemProxy {
        let unsigned = previous.map { #","unsigned":{"prev_content":{"membership":"\#($0)"}}"# } ?? ""
        let json = #"{"type":"m.room.member","event_id":"\#(eventID)","state_key":"\#(agent)","sender":"\#(agent)","origin_server_ts":\#(ts),"content":{"membership":"\#(membership)"}\#(unsigned)}"#
        return .event(.init(item: EventTimelineItem(configuration: .init(eventID: eventID, originalJSON: json)), uniqueID: .init(eventID)))
    }
    
    private static func message(_ eventID: String, ts: Double) -> TimelineItemProxy {
        let json = #"{"type":"m.room.message","event_id":"\#(eventID)","sender":"@bob:matrix.org","origin_server_ts":\#(ts),"content":{"msgtype":"m.text","body":"hi"}}"#
        return .event(.init(item: EventTimelineItem(configuration: .init(eventID: eventID, originalJSON: json)), uniqueID: .init(eventID)))
    }
    
    /// The agent's own `com.spiral.tools` state event naming `toolIDs` (summaries on messages).
    private static func toolsEvent(_ eventID: String, _ toolIDs: [String], ts: Double) -> TimelineItemProxy {
        let tools = toolIDs.map { #"{"tool_id":"\#($0)","tool":"summarize"}"# }.joined(separator: ",")
        let json = #"{"type":"com.spiral.tools","event_id":"\#(eventID)","state_key":"\#(toolsAgent)","sender":"\#(toolsAgent)","origin_server_ts":\#(ts),"content":{"at":\#(ts),"tools":[\#(tools)]}}"#
        return .event(.init(item: EventTimelineItem(configuration: .init(eventID: eventID, originalJSON: json)), uniqueID: .init(eventID)))
    }
    
    /// The window the room opens with: one message, so the history floor is set at once.
    private static let openedWindow = [message("$opened", ts: 1500)]
    
    /// A kick and re-add: the leave and the join the backend publishes nothing beside.
    private static func kickAndReAdd(_ number: Int, ts: Double) -> [TimelineItemProxy] {
        [agentMember("$leave\(number)", "leave", previous: "join", ts: ts),
         agentMember("$join\(number)", "join", previous: "leave", ts: ts + 1)]
    }
    
    private static func roomTools(_ toolIDs: [String], agent: String = toolsAgent) -> Result<RoomToolsView, AgentPlatformError> {
        let tools = toolIDs.map { toolID in
            RoomToolView(toolID: toolID, toolKind: "translate", triggerKind: "on_message", targetLanguage: "en",
                         params: .translate(targetLanguage: "en"), trigger: .onMessage(senderScope: .anyone),
                         safeSliceSalt: "s", appliesToViewer: .yes)
        }
        return .success(RoomToolsView(roomID: "!room:matrix.org",
                                      agents: [RoomToolAgentEntry(agentID: "a", matrixUserID: agent, displayName: "A",
                                                                  ownerUserID: "@me:matrix.org", isMine: true, tools: tools)]))
    }
    
    /// The snapshot's replies in call order; a `held` one waits until the test releases it.
    private nonisolated final class ScriptedRoomTools: @unchecked Sendable {
        enum Step {
            case reply(Result<RoomToolsView, AgentPlatformError>)
            case held
        }
        
        private let lock = NSLock()
        private var steps: [Step]
        private var waiting: [CheckedContinuation<Result<RoomToolsView, AgentPlatformError>, Never>] = []
        
        init(_ steps: [Step]) {
            self.steps = steps
        }
        
        var waitingCount: Int {
            lock.withLock { waiting.count }
        }
        
        func next() async -> Result<RoomToolsView, AgentPlatformError> {
            let step: Step = lock.withLock { steps.isEmpty ? .reply(.failure(.notFound)) : steps.removeFirst() }
            switch step {
            case .reply(let result):
                return result
            case .held:
                return await withCheckedContinuation { continuation in
                    lock.withLock { waiting.append(continuation) }
                }
            }
        }
        
        func release(with result: Result<RoomToolsView, AgentPlatformError>) {
            lock.withLock { waiting.removeFirst() }.resume(returning: result)
        }
    }
    
    @MainActor
    private struct ToolsSeedHarness {
        let viewModel: RoomScreenViewModel
        let roomProxy: JoinedRoomProxyMock
        let service: AgentPlatformServiceMock
        let provider: TimelineItemProviderMock
        let updates: PassthroughSubject<([TimelineItemProxy], TimelinePaginationState), Never>
        
        var fetchCount: Int {
            service.fetchRoomToolsRoomIDCallsCount
        }
        
        var bannerIDs: [String] {
            guard case .loaded(let state) = viewModel.context.viewState.activeToolsBannerState else { return [] }
            return state.items.map(\.id)
        }
        
        let sleeps: RecordedSleeps
        
        func send(_ items: [TimelineItemProxy]) {
            provider.itemProxies = items
            updates.send((items, .init(backward: .idle, forward: .endReached)))
        }
    }
    
    /// The retry delays the view model asked for; each one is waited out for `wait` instead.
    private nonisolated final class RecordedSleeps: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [Duration] = []
        let wait: Duration
        
        init(wait: Duration) {
            self.wait = wait
        }
        
        var delays: [Duration] {
            lock.withLock { recorded }
        }
        
        func sleep(_ duration: Duration) async {
            lock.withLock { recorded.append(duration) }
            try? await Task.sleep(for: wait)
        }
    }
    
    /// `memberState`: the room's member state event of a user, as JSON, that a redacted membership is read with.
    private func makeToolsSeedHarness(items: [TimelineItemProxy],
                                      script: ScriptedRoomTools,
                                      memberState: [String: String] = [:],
                                      retryWait: Duration = .milliseconds(10),
                                      reaskSleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) -> ToolsSeedHarness {
        let provider = TimelineItemProviderMock()
        provider.kind = .live
        provider.paginationState = .init(backward: .idle, forward: .endReached)
        provider.itemProxies = items
        let updates = PassthroughSubject<([TimelineItemProxy], TimelinePaginationState), Never>()
        provider.updatePublisher = updates.eraseToAnyPublisher()
        let roomProxy = JoinedRoomProxyMock(.init())
        roomProxy.timeline = TimelineProxyMock(.init(timelineItemProvider: provider))
        roomProxy.spiralToolsRedactedMembershipEventIDUserIDOriginServerTimestampClosure = { eventID, userID, timestamp in
            .success(spiralToolsRedactedMembershipEvent(eventId: eventID, userId: userID, originServerTsMs: timestamp,
                                                        memberStateJson: memberState[userID], ownUserId: roomProxy.ownUserID))
        }
        let service = AgentPlatformServiceMock()
        service.fetchRoomToolsRoomIDClosure = { _ in await script.next() }
        let userSession = UserSessionMock(.init())
        userSession.agentPlatformService = service
        let sleeps = RecordedSleeps(wait: retryWait)
        let viewModel = RoomScreenViewModel(userSession: userSession,
                                            roomProxy: roomProxy,
                                            initialSelectedPinnedEventID: nil,
                                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                                            analyticsService: AnalyticsServiceMock(.init()),
                                            userIndicatorController: UserIndicatorControllerMock(),
                                            restSeedRetrySleep: { await sleeps.sleep($0) },
                                            toolsReaskSleep: reaskSleep,
                                            toolsDebounce: .milliseconds(50))
        return ToolsSeedHarness(viewModel: viewModel, roomProxy: roomProxy, service: service, provider: provider, updates: updates, sleeps: sleeps)
    }
    
    private func waitUntil(_ what: String, timeout: Duration = .seconds(3), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting until \(what)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    
    /// Past the harness's 50 ms debounce of the timeline, so a read that was going to start has started.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(200))
    }
    
    @Test
    func aLocalAgentsRejoinReadsTheToolsSeedAgainOnce() async throws {
        let opened = [Self.agentMember("$join0", "join", previous: nil, ts: 1000)]
        // The first seed is stamped by the phone at «now», far after the kick's server time: the phone ahead.
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"])), .reply(Self.roomTools([]))])
        let harness = makeToolsSeedHarness(items: opened, script: script)
        try await waitUntil("the first seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        try await settle()
        #expect(harness.fetchCount == 1, "the join already in the window is what the first read is for")
        
        let rejoined = opened + Self.kickAndReAdd(1, ts: 2000)
        harness.send(rejoined)
        try await waitUntil("the seed is read again") { harness.fetchCount == 2 }
        try await waitUntil("the turned-off tool leaves the banner") { harness.bannerIDs.isEmpty }
        
        // The same join again, then a display-name change (a `join` after a `join`): no read.
        harness.send(rejoined)
        try await settle()
        harness.send(rejoined + [Self.agentMember("$rename", "join", previous: "join", ts: 4000)])
        try await settle()
        #expect(harness.fetchCount == 2)
    }
    
    @Test
    func aFailedToolsSeedRereadBacksOffAndStopsAtTheCap() async throws {
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"]))]
            + Array(repeating: .reply(.failure(.serverError(status: 503))), count: 4)
            + [.reply(Self.roomTools([]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("the first seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        
        let rejoined = Self.openedWindow + Self.kickAndReAdd(1, ts: 2000)
        harness.send(rejoined)
        // The read and three retries, each after a longer wait…
        try await waitUntil("the retries run out") { harness.fetchCount == 5 }
        try await settle()
        #expect(harness.sleeps.delays == [.seconds(2), .seconds(8), .seconds(30)])
        #expect(harness.fetchCount == 5)
        #expect(harness.bannerIDs == ["\(Self.toolsAgent)#t1"])
        // …then nothing more for that join, whatever the timeline does…
        harness.send(rejoined + [Self.message("$later", ts: 2500)])
        try await settle()
        #expect(harness.fetchCount == 5)
        // …until a new re-join.
        harness.send(rejoined + [Self.message("$later", ts: 2500)] + Self.kickAndReAdd(2, ts: 3000))
        try await waitUntil("the new re-join reads the seed") { harness.fetchCount == 6 }
        try await waitUntil("the fresh seed lands") { harness.bannerIDs.isEmpty }
    }
    
    @Test("The first seed read is retried after a failure, and the banner shows once a retry lands")
    func firstReadRetries() async throws {
        let script = ScriptedRoomTools([.reply(.failure(.serverError(status: 503))),
                                        .reply(.failure(.serverError(status: 503))),
                                        .reply(Self.roomTools(["t1"]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("a retry lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        try await settle()
        #expect(harness.fetchCount == 3)
        #expect(harness.sleeps.delays == [.seconds(2), .seconds(8)])
    }
    
    @Test("A 404 on the first seed read gives up at once, with no retry")
    func firstReadNotFoundGivesUp() async throws {
        let script = ScriptedRoomTools([.reply(.failure(.notFound)), .reply(Self.roomTools(["t1"]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("the first read is made") { harness.fetchCount == 1 }
        try await settle()
        #expect(harness.fetchCount == 1)
        #expect(harness.sleeps.delays.isEmpty)
        #expect(harness.bannerIDs.isEmpty)
    }
    
    @Test("A 403 on the first seed read gives up at once, with no retry")
    func firstReadForbiddenGivesUp() async throws {
        let script = ScriptedRoomTools([.reply(.failure(.forbidden)), .reply(Self.roomTools(["t1"]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("the first read is made") { harness.fetchCount == 1 }
        try await settle()
        #expect(harness.fetchCount == 1)
        #expect(harness.sleeps.delays.isEmpty)
        #expect(harness.bannerIDs.isEmpty)
    }
    
    @Test("A retry stamps the seed with its own start, not the first attempt's")
    func aRetryStampsItsOwnStart() async throws {
        let script = ScriptedRoomTools([.reply(.failure(.serverError(status: 503))),
                                        .reply(Self.roomTools(["t1"], agent: Self.remoteAgent))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script, retryWait: .milliseconds(700))
        try await waitUntil("the first read fails and waits") { harness.sleeps.delays.count == 1 }
        
        // The agent is kicked and re-added after the first attempt started and before the retry does. The retry's
        // read is newer than the kick, so its seed stands; stamped with the first attempt's start it would predate
        // the kick and drop out.
        try await Task.sleep(for: .milliseconds(100))
        let kickedAt = (Date.now.timeIntervalSince1970 * 1000).rounded()
        harness.send(Self.openedWindow + [Self.agentMember("$leave", "leave", previous: "join", ts: kickedAt, agent: Self.remoteAgent),
                                          Self.agentMember("$join", "join", previous: "leave", ts: kickedAt + 1, agent: Self.remoteAgent)])
        try await waitUntil("the retry is made") { harness.fetchCount == 2 }
        try await settle()
        #expect(harness.bannerIDs == ["\(Self.remoteAgent)#t1"])
        #expect(harness.fetchCount == 2)
    }
    
    @Test("Retries keep the first window's history floor: a re-join newer than that window still reads the seed again")
    func retriesKeepTheFirstWindowsFloor() async throws {
        let script = ScriptedRoomTools([.reply(.failure(.serverError(status: 503))),
                                        .reply(Self.roomTools(["t1"])),
                                        .reply(Self.roomTools([]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script, retryWait: .milliseconds(700))
        try await waitUntil("the first read fails and waits") { harness.sleeps.delays.count == 1 }
        
        // A newer message arrives while the retry waits; the floor stays at the opened window's newest event.
        let withNewer = Self.openedWindow + [Self.message("$newer", ts: 5000)]
        harness.send(withNewer)
        try await waitUntil("the retry lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        #expect(harness.fetchCount == 2)
        
        // A re-join between the opened window and that message is news, not history paginated in.
        harness.send(Self.openedWindow + Self.kickAndReAdd(1, ts: 3000) + [Self.message("$newer", ts: 5000)])
        try await waitUntil("the re-join reads the seed again") { harness.fetchCount == 3 }
        try await waitUntil("the fresh seed lands") { harness.bannerIDs.isEmpty }
    }
    
    @Test("A re-join's read replaces the first seed read's retries")
    func rejoinReplacesFirstReadRetries() async throws {
        let script = ScriptedRoomTools([.reply(.failure(.serverError(status: 503))), .reply(Self.roomTools(["t2"]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script, retryWait: .milliseconds(700))
        try await waitUntil("the first read fails and waits") { harness.sleeps.delays.count == 1 }
        
        harness.send(Self.openedWindow + Self.kickAndReAdd(1, ts: 2000))
        try await waitUntil("the re-join's read lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t2"] }
        #expect(harness.fetchCount == 2)
        // Past the replaced retry's wait: it never reads.
        try await Task.sleep(for: .milliseconds(700))
        #expect(harness.fetchCount == 2)
        #expect(harness.sleeps.delays == [.seconds(2)])
        #expect(harness.bannerIDs == ["\(Self.toolsAgent)#t2"])
    }
    
    @Test("Closing the room cancels the first seed read's retries")
    func closingCancelsFirstReadRetries() async throws {
        let script = ScriptedRoomTools([.reply(.failure(.serverError(status: 503))), .reply(Self.roomTools(["t1"]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script, retryWait: .milliseconds(700))
        try await waitUntil("the first read fails and waits") { harness.sleeps.delays.count == 1 }
        
        harness.viewModel.stop()
        try await Task.sleep(for: .milliseconds(900))
        #expect(harness.fetchCount == 1)
        #expect(harness.sleeps.delays == [.seconds(2)])
        #expect(harness.bannerIDs.isEmpty)
    }
    
    @Test
    func aTimelineChangeDuringABackoffStartsNoSecondRead() async throws {
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"])),
                                        .reply(.failure(.serverError(status: 500))),
                                        .reply(Self.roomTools([]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script, retryWait: .milliseconds(700))
        try await waitUntil("the first seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        
        let rejoined = Self.openedWindow + Self.kickAndReAdd(1, ts: 2000)
        harness.send(rejoined)
        try await waitUntil("the first read fails and waits") { harness.sleeps.delays.count == 1 }
        harness.send(rejoined + [Self.message("$during", ts: 2100)])
        try await settle()
        #expect(harness.fetchCount == 2, "the waiting retry covers the join")
        try await waitUntil("the retry lands") { harness.bannerIDs.isEmpty }
        #expect(harness.fetchCount == 3)
    }
    
    @Test
    func aPermanentFailureStopsRetryingForThatJoin() async throws {
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"])), .reply(.failure(.forbidden)), .reply(Self.roomTools([]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("the first seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        
        let rejoined = Self.openedWindow + Self.kickAndReAdd(1, ts: 2000)
        harness.send(rejoined)
        try await waitUntil("the read is made") { harness.fetchCount == 2 }
        try await settle()
        harness.send(rejoined + [Self.message("$later", ts: 2500)])
        try await settle()
        #expect(harness.fetchCount == 2)
        #expect(harness.sleeps.delays.isEmpty)
    }
    
    @Test
    func aTimelineChangeDuringAReadThatCoversItsJoinsStartsNoSecondRead() async throws {
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"])), .held])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("the first seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        
        let rejoined = Self.openedWindow + Self.kickAndReAdd(1, ts: 2000)
        harness.send(rejoined)
        try await waitUntil("the re-read is on its way") { script.waitingCount == 1 }
        harness.send(rejoined + [Self.message("$during", ts: 2100)])
        try await settle()
        #expect(harness.fetchCount == 2)
        script.release(with: Self.roomTools([]))
        try await waitUntil("the re-read lands") { harness.bannerIDs.isEmpty }
        harness.send(rejoined + [Self.message("$during", ts: 2100)])
        try await settle()
        #expect(harness.fetchCount == 2)
    }
    
    @Test
    func aColdOpenTakesItsFirstWindowAsHistory() async throws {
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"])), .reply(Self.roomTools([]))])
        let harness = makeToolsSeedHarness(items: [], script: script)
        try await waitUntil("the first seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        
        // The first window carries the agent's original join: what the first read was for.
        let firstWindow = [Self.agentMember("$join0", "join", previous: "invite", ts: 1000), Self.message("$m", ts: 1500)]
        harness.send(firstWindow)
        try await settle()
        // A re-join from before the window, paginated in, is history too.
        harness.send(Self.kickAndReAdd(9, ts: 500) + firstWindow)
        try await settle()
        #expect(harness.fetchCount == 1)
        #expect(harness.bannerIDs == ["\(Self.toolsAgent)#t1"])
    }
    
    @Test
    func aRejoinWithoutPrevContentAfterALeaveInTheWindowReadsOnce() async throws {
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"])), .reply(Self.roomTools([]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("the first seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        
        let rejoined = Self.openedWindow + [Self.agentMember("$leave1", "leave", previous: nil, ts: 2000),
                                            Self.agentMember("$join1", "join", previous: nil, ts: 2001)]
        harness.send(rejoined)
        try await waitUntil("the seed is read again") { harness.fetchCount == 2 }
        try await waitUntil("the fresh seed lands") { harness.bannerIDs.isEmpty }
        harness.send(rejoined + [Self.message("$later", ts: 2500)])
        try await settle()
        #expect(harness.fetchCount == 2)
    }
    
    @Test
    func closingTheRoomCancelsTheToolsSeedReads() async throws {
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"])), .held, .reply(Self.roomTools([]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("the first seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        
        let rejoined = Self.openedWindow + Self.kickAndReAdd(1, ts: 2000)
        harness.send(rejoined)
        try await waitUntil("the re-read is on its way") { script.waitingCount == 1 }
        harness.viewModel.stop()
        // The read finishes after the room closed, failing: neither lands nor retries.
        script.release(with: .failure(.serverError(status: 500)))
        try await settle()
        #expect(harness.sleeps.delays.isEmpty)
        // And a re-join seen after the close starts no read.
        harness.send(rejoined + Self.kickAndReAdd(2, ts: 3000))
        try await settle()
        #expect(harness.fetchCount == 2)
        #expect(harness.bannerIDs == ["\(Self.toolsAgent)#t1"])
    }
    
    @Test
    func anOlderToolsSeedReadThatFinishesLastIsIgnored() async throws {
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"])), .held, .reply(Self.roomTools(["t3"]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("the first seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        
        let first = Self.openedWindow + Self.kickAndReAdd(1, ts: 2000)
        harness.send(first)
        try await waitUntil("the read for the first re-join is on its way") { script.waitingCount == 1 }
        let second = first + Self.kickAndReAdd(2, ts: 3000)
        harness.send(second)
        try await waitUntil("the read for the second re-join lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t3"] }
        #expect(harness.fetchCount == 3)
        
        // The first read finishes last, with what it saw before the second kick: dropped.
        script.release(with: Self.roomTools(["t2"]))
        try await settle()
        #expect(harness.bannerIDs == ["\(Self.toolsAgent)#t3"])
        #expect(harness.fetchCount == 3)
    }
    
    /// AGENT-PLATFORM (1.0.4, Rust's `spiralToolsBanner`): the agent's tools event newer than the seed is what the
    /// banner shows, through the timeline's debounce; the window changing around it reads nothing again.
    @Test
    func theAgentsToolsEventAfterTheSeedIsWhatTheBannerShows() async throws {
        let script = ScriptedRoomTools([.reply(Self.roomTools(["t1"]))])
        let harness = makeToolsSeedHarness(items: Self.openedWindow, script: script)
        try await waitUntil("the seed lands") { harness.bannerIDs == ["\(Self.toolsAgent)#t1"] }
        
        // Server time well after the phone's stamp on the seed.
        let later = (Date.now.timeIntervalSince1970 + 60) * 1000
        let withEvent = Self.openedWindow + [Self.toolsEvent("$tools1", ["t2"], ts: later)]
        harness.send(withEvent)
        try await waitUntil("the event's tools show") { harness.bannerIDs == ["\(Self.toolsAgent)#t2"] }
        
        harness.send(withEvent + [Self.message("$after", ts: later + 1)])
        try await settle()
        #expect(harness.bannerIDs == ["\(Self.toolsAgent)#t2"])
        #expect(harness.fetchCount == 1)
    }
    
    /// AGENT-PLATFORM (1.0.4, lane CG): the agent's leave, redacted live, has no JSON left; the room reads it with
    /// the member state, and it still takes the agent's tools out of the banner.
    @Test
    func aLeaveRedactedLiveStillTakesTheAgentsToolsOut() async throws {
        // The mock item's time is `Date.mock`: the join and the arm come before it. No seed, so the window speaks.
        let leftAt = Date.mock.timeIntervalSince1970 * 1000
        let leaveState = #"{"type":"m.room.member","state_key":"\#(Self.toolsAgent)","sender":"\#(Self.toolsAgent)","event_id":"$leave","#
            + #""origin_server_ts":\#(Int64(leftAt)),"content":{"membership":"leave"},"unsigned":{"redacted_because":{}}}"#
        let script = ScriptedRoomTools([.reply(.failure(.notFound))])
        let harness = makeToolsSeedHarness(items: [Self.message("$opened", ts: leftAt - 3000)], script: script,
                                           memberState: [Self.toolsAgent: leaveState])
        try await waitUntil("the seed is read") { harness.fetchCount == 1 }
        let withTools = [Self.message("$opened", ts: leftAt - 3000), Self.agentMember("$join", "join", previous: nil, ts: leftAt - 2000),
                         Self.toolsEvent("$tools1", ["t2"], ts: leftAt - 1000)]
        harness.send(withTools)
        try await waitUntil("the event's tools show") { harness.bannerIDs == ["\(Self.toolsAgent)#t2"] }
        
        let content = TimelineItemContent.roomMembership(userId: Self.toolsAgent, userDisplayName: nil, change: nil, reason: nil)
        let redactedLeave = TimelineItemProxy.event(.init(item: EventTimelineItem(configuration: .init(eventID: "$leave", content: content)),
                                                          uniqueID: .init("$leave")))
        harness.send(withTools + [redactedLeave])
        try await waitUntil("the tools leave the banner") { harness.bannerIDs.isEmpty }
    }
    
    /// AGENT-PLATFORM (1.0.4, SDK spiral.23): the room's store can't be read for a leave redacted live. That is no
    /// answer: the leave stays unsettled, so the tools stay as the window had them, and the timeline's next diff asks
    /// the room again; once the store answers, the leave takes the agent's tools out.
    @Test
    func aRedactedLeaveTheStoreCantReadIsAskedAgainOnTheNextDiff() async throws {
        let leftAt = Date.mock.timeIntervalSince1970 * 1000
        let leaveState = #"{"type":"m.room.member","state_key":"\#(Self.toolsAgent)","sender":"\#(Self.toolsAgent)","event_id":"$leave","#
            + #""origin_server_ts":\#(Int64(leftAt)),"content":{"membership":"leave"},"unsigned":{"redacted_because":{}}}"#
        let script = ScriptedRoomTools([.reply(.failure(.notFound))])
        let harness = makeToolsSeedHarness(items: [Self.message("$opened", ts: leftAt - 3000)], script: script)
        let reads = FailingRoomReads(failures: 1, ownUserID: harness.roomProxy.ownUserID, memberState: [Self.toolsAgent: leaveState])
        harness.roomProxy.spiralToolsRedactedMembershipEventIDUserIDOriginServerTimestampClosure = { reads.read($0, $1, $2) }
        try await waitUntil("the seed is read") { harness.fetchCount == 1 }
        let withTools = [Self.message("$opened", ts: leftAt - 3000), Self.agentMember("$join", "join", previous: nil, ts: leftAt - 2000),
                         Self.toolsEvent("$tools1", ["t2"], ts: leftAt - 1000)]
        let content = TimelineItemContent.roomMembership(userId: Self.toolsAgent, userDisplayName: nil, change: nil, reason: nil)
        let redactedLeave = TimelineItemProxy.event(.init(item: EventTimelineItem(configuration: .init(eventID: "$leave", content: content)),
                                                          uniqueID: .init("$leave")))
        let window = withTools + [redactedLeave]
        
        harness.send(window)
        try await waitUntil("the room is asked") { reads.readCount == 1 }
        try await settle()
        #expect(harness.bannerIDs == ["\(Self.toolsAgent)#t2"], "a store that can't be read is no leave")
        
        // The same items again, as the timeline's next diff brings them: the room is asked again, and answers.
        harness.send(window + [Self.message("$after", ts: leftAt + 1000)])
        try await waitUntil("the room is asked again") { reads.readCount == 2 }
        try await waitUntil("the tools leave the banner") { harness.bannerIDs.isEmpty }
    }
    
    /// AGENT-PLATFORM (1.0.4, lane CG): a build still waiting on the room is replaced by a newer window and never
    /// lands: the room answers the old window's redacted leave after the new window, without that leave, showed the
    /// tools, and the banner keeps them.
    @Test
    func aBuildReplacedWhileTheRoomReadsDoesNotLand() async throws {
        let leftAt = Date.mock.timeIntervalSince1970 * 1000
        let leaveState = #"{"type":"m.room.member","state_key":"\#(Self.toolsAgent)","sender":"\#(Self.toolsAgent)","event_id":"$leave","#
            + #""origin_server_ts":\#(Int64(leftAt)),"content":{"membership":"leave"},"unsigned":{"redacted_because":{}}}"#
        let script = ScriptedRoomTools([.reply(.failure(.notFound))])
        let harness = makeToolsSeedHarness(items: [Self.message("$opened", ts: leftAt - 3000)], script: script)
        let held = HeldRoomReads(ownUserID: harness.roomProxy.ownUserID, memberState: [Self.toolsAgent: leaveState])
        harness.roomProxy.spiralToolsRedactedMembershipEventIDUserIDOriginServerTimestampClosure = { await held.read($0, $1, $2) }
        try await waitUntil("the seed is read") { harness.fetchCount == 1 }
        let withTools = [Self.message("$opened", ts: leftAt - 3000), Self.agentMember("$join", "join", previous: nil, ts: leftAt - 2000),
                         Self.toolsEvent("$tools1", ["t2"], ts: leftAt - 1000)]
        let content = TimelineItemContent.roomMembership(userId: Self.toolsAgent, userDisplayName: nil, change: nil, reason: nil)
        let redactedLeave = TimelineItemProxy.event(.init(item: EventTimelineItem(configuration: .init(eventID: "$leave", content: content)),
                                                          uniqueID: .init("$leave")))
        
        harness.send(withTools + [redactedLeave])
        try await held.waitUntilRead()
        harness.send(withTools)
        try await waitUntil("the newer window's tools show") { harness.bannerIDs == ["\(Self.toolsAgent)#t2"] }
        
        held.release()
        try await settle()
        #expect(held.readCount == 1)
        #expect(harness.bannerIDs == ["\(Self.toolsAgent)#t2"], "the replaced build would take the tools out")
    }

    // MARK: - A post's paused moves (AGENT-PLATFORM 1.0.4, SDK spiral.28)
    
    private func movesPausedViewModel(roomProxy: JoinedRoomProxyMock = JoinedRoomProxyMock(.init())) -> RoomScreenViewModel {
        RoomScreenViewModel(userSession: UserSessionMock(.init()),
                            roomProxy: roomProxy,
                            initialSelectedPinnedEventID: nil,
                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                            analyticsService: AnalyticsServiceMock(.init()),
                            userIndicatorController: UserIndicatorControllerMock())
    }
    
    private static let identityChanged = SpiralMovesPaused.verifiedUser(.changedIdentity(users: ["@alice:matrix.org"]))
    
    /// A refused move shows the banner above the composer.
    @Test
    func aRefusedPostMoveShowsTheBanner() {
        let viewModel = movesPausedViewModel()
        #expect(viewModel.context.viewState.shownFooterDetails == nil)
        
        viewModel.showSpiralMovesPaused(Self.identityChanged)
        
        guard case .spiralMovesPaused(let shown) = viewModel.context.viewState.shownFooterDetails else {
            Issue.record("no banner for a refused move")
            return
        }
        #expect(shown == Self.identityChanged)
    }
    
    /// One banner a room: a new refusal replaces the one up.
    @Test
    func aNewRefusalReplacesTheBanner() {
        let viewModel = movesPausedViewModel()
        let unsigned = SpiralMovesPaused.verifiedUser(.hasUnsignedDevice(devices: ["@bob:matrix.org": ["DEVICE"]]))
        
        viewModel.showSpiralMovesPaused(Self.identityChanged)
        viewModel.showSpiralMovesPaused(unsigned)
        
        guard case .spiralMovesPaused(let shown) = viewModel.context.viewState.shownFooterDetails else {
            Issue.record("no banner for a refused move")
            return
        }
        #expect(shown == unsigned)
    }
    
    /// «Review» asks for the review of what the banner says; its close takes it down.
    @Test
    func reviewAsksForTheRefusalAndCloseTakesTheBannerDown() async throws {
        let viewModel = movesPausedViewModel()
        viewModel.showSpiralMovesPaused(Self.identityChanged)
        
        let deferred = deferFulfillment(viewModel.actions) { $0 == .displaySpiralMovesPausedReview(Self.identityChanged) }
        viewModel.context.send(viewAction: .footerViewAction(.reviewSpiralMovesPaused))
        try await deferred.fulfill()
        
        viewModel.context.send(viewAction: .footerViewAction(.closeSpiralMovesPaused))
        #expect(viewModel.context.viewState.shownFooterDetails == nil)
    }
    
    /// Element's identity banner doesn't resolve every refusal (an unsigned device, this session unverified), so ours
    /// shows whenever there is one, over theirs or under it arriving; theirs comes back once ours is closed.
    @Test
    func ourBannerShowsOverElementsAndTheirsComesBackWhenOursCloses() async throws {
        let roomProxy = JoinedRoomProxyMock(.init())
        let changes = CurrentValueSubject<[IdentityStatusChange], Never>([])
        roomProxy.identityStatusChangesPublisher = changes.asCurrentValuePublisher()
        roomProxy.getMemberUserIDReturnValue = .success(RoomMemberProxyMock.mockAlice)
        let viewModel = movesPausedViewModel(roomProxy: roomProxy)
        viewModel.showSpiralMovesPaused(Self.identityChanged)
        
        let deferred = deferFulfillment(viewModel.context.$viewState) { $0.footerDetails != nil }
        changes.send([IdentityStatusChange(userId: "@alice:matrix.org", changedTo: .pinViolation)])
        try await deferred.fulfill()
        
        guard case .spiralMovesPaused(let shown) = viewModel.context.viewState.shownFooterDetails else {
            Issue.record("Element's identity banner arriving took ours down")
            return
        }
        #expect(shown == Self.identityChanged)
        
        let unsigned = SpiralMovesPaused.verifiedUser(.hasUnsignedDevice(devices: ["@bob:matrix.org": ["DEVICE"]]))
        viewModel.showSpiralMovesPaused(unsigned)
        guard case .spiralMovesPaused(let replaced) = viewModel.context.viewState.shownFooterDetails else {
            Issue.record("a refusal while Element's banner is up showed nothing")
            return
        }
        #expect(replaced == unsigned)
        
        viewModel.context.send(viewAction: .footerViewAction(.closeSpiralMovesPaused))
        guard case .pinViolation = viewModel.context.viewState.shownFooterDetails else {
            Issue.record("Element's identity banner didn't come back once ours closed")
            return
        }
    }
}

// AGENT-PLATFORM (1.0.5): out of the suite's body, which is at its length limit.
extension RoomScreenViewModelTests {
    /// AGENT-PLATFORM (1.0.5): the same unread leave in a room that then goes quiet: no diff comes, so the window asks
    /// the room once more by itself after a few seconds, and the departed agent's tools leave the banner.
    @Test
    func aRedactedLeaveTheStoreCantReadIsAskedAgainInAQuietRoom() async throws {
        let leftAt = Date.mock.timeIntervalSince1970 * 1000
        let leaveState = #"{"type":"m.room.member","state_key":"\#(Self.toolsAgent)","sender":"\#(Self.toolsAgent)","event_id":"$leave","#
            + #""origin_server_ts":\#(Int64(leftAt)),"content":{"membership":"leave"},"unsigned":{"redacted_because":{}}}"#
        let script = ScriptedRoomTools([.reply(.failure(.notFound))])
        let reaskSleeps = HeldSleeps()
        let harness = makeToolsSeedHarness(items: [Self.message("$opened", ts: leftAt - 3000)], script: script) { await reaskSleeps.sleep($0) }
        let reads = FailingRoomReads(failures: 1, ownUserID: harness.roomProxy.ownUserID, memberState: [Self.toolsAgent: leaveState])
        harness.roomProxy.spiralToolsRedactedMembershipEventIDUserIDOriginServerTimestampClosure = { reads.read($0, $1, $2) }
        try await waitUntil("the seed is read") { harness.fetchCount == 1 }
        let withTools = [Self.message("$opened", ts: leftAt - 3000), Self.agentMember("$join", "join", previous: nil, ts: leftAt - 2000),
                         Self.toolsEvent("$tools1", ["t2"], ts: leftAt - 1000)]
        let content = TimelineItemContent.roomMembership(userId: Self.toolsAgent, userDisplayName: nil, change: nil, reason: nil)
        let redactedLeave = TimelineItemProxy.event(.init(item: EventTimelineItem(configuration: .init(eventID: "$leave", content: content)),
                                                          uniqueID: .init("$leave")))
        
        harness.send(withTools + [redactedLeave])
        await reaskSleeps.untilAsked(1)
        #expect(reads.readCount == 1)
        #expect(harness.bannerIDs == ["\(Self.toolsAgent)#t2"], "a store that can't be read is no leave")
        
        reaskSleeps.releaseAll()
        try await waitUntil("the tools leave the banner") { harness.bannerIDs.isEmpty }
        #expect(reads.readCount == 2)
    }
    
    /// AGENT-PLATFORM (1.0.5): no re-ask outlives the room.
    @Test
    func closingTheRoomCancelsTheToolsReask() async throws {
        let script = ScriptedRoomTools([.reply(.failure(.notFound))])
        let reaskSleeps = HeldSleeps()
        let harness = makeToolsSeedHarness(items: [], script: script) { await reaskSleeps.sleep($0) }
        let reads = FailingRoomReads(failures: 1, ownUserID: harness.roomProxy.ownUserID, memberState: [:])
        harness.roomProxy.spiralToolsRedactedMembershipEventIDUserIDOriginServerTimestampClosure = { reads.read($0, $1, $2) }
        try await waitUntil("the seed is read") { harness.fetchCount == 1 }
        let content = TimelineItemContent.roomMembership(userId: Self.toolsAgent, userDisplayName: nil, change: nil, reason: nil)
        harness.send([.event(.init(item: EventTimelineItem(configuration: .init(eventID: "$leave", content: content)), uniqueID: .init("$leave")))])
        await reaskSleeps.untilAsked(1)
        
        harness.viewModel.stop()
        
        #expect(reaskSleeps.cancelled == 1)
        #expect(reads.readCount == 1)
    }
}
