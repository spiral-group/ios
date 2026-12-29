//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane AU): a «Not translated» marker in the timeline has no row and changes nothing around it —
// sender groups, folds of state changes, day dividers — while its read receipts count for the messages before it, and its
// message learns it wasn't translated only while the marking agent is joined.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct TimelineSkippedMarkerTests {
    private static let me = "@me:spiral.md"
    private static let helena = "@helena:spiral.md"
    private static let agent = "@agent-translator-1:spiral.md"

    private let membersSubject = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])
    private let roomProxy: JoinedRoomProxyMock

    init() {
        roomProxy = JoinedRoomProxyMock(.init(ownUserID: Self.me))
        membersSubject.send([member(Self.me), member(Self.helena), member(Self.agent)])
        roomProxy.membersPublisher = membersSubject.asCurrentValuePublisher()
    }

    @Test
    func theMarkersMessageIsNotTranslatedAndTheMarkerHasNoRow() async throws {
        let controller = try await build([message("$hi", from: Self.helena), SkippedMarkerFixtures.markerItem(id: "m1", parent: "$hi")])

        #expect(controller.notTranslatedEventIDs == ["$hi"])
        #expect(eventIDs(controller) == ["$hi"])
    }

    /// The two messages stay next to each other, so the timeline groups them under one name and avatar.
    @Test
    func aMarkerBetweenTwoMessagesOfOneSenderLeavesThemTogether() async throws {
        let controller = try await build([message("$one", from: Self.helena),
                                          SkippedMarkerFixtures.markerItem(id: "m1", parent: "$one"),
                                          message("$two", from: Self.helena)])

        #expect(controller.timelineItems.map(\.id.eventID) == ["$one", "$two"])
    }

    @Test
    func aMarkerBetweenStateChangesLeavesThemInOneFold() async throws {
        let controller = try await build([profileChange("$a"), SkippedMarkerFixtures.markerItem(id: "m1", parent: "$hi"), profileChange("$b")])

        #expect(controller.timelineItems.count == 1)
        #expect((controller.timelineItems.first as? CollapsibleTimelineItem)?.items.count == 2)
    }

    /// The marker is often the room's newest event, and the SDK gives a new day a divider even when its only event is one.
    @Test
    func aDayWhoseOnlyEventIsAMarkerHasNoDivider() async throws {
        let controller = try await build([divider("yesterday"),
                                          message("$hi", from: Self.helena),
                                          divider("today"),
                                          SkippedMarkerFixtures.markerItem(id: "m1", parent: "$hi")])

        #expect(controller.timelineItems.filter { $0 is SeparatorRoomTimelineItem }.map(\.id.uniqueID) == [.init("yesterday")])
        #expect(controller.notTranslatedEventIDs == ["$hi"])
    }

    @Test
    func aDividerOverMessagesStays() async throws {
        let controller = try await build([divider("yesterday"),
                                          SkippedMarkerFixtures.markerItem(id: "m1", parent: "$hi"),
                                          divider("today"),
                                          message("$hi", from: Self.helena)])

        #expect(controller.timelineItems.map(\.id.uniqueID) == [.init("today"), .init("$hi")])
    }

    /// Read receipts on the marker count for the message it sits under, and every one before it.
    @Test
    func aReceiptOnTheMarkerReadsTheMessagesBeforeIt() async throws {
        let receipt = Receipt(timestamp: nil)
        let controller = try await build([message("$mine", from: Self.me, isOwn: true),
                                          SkippedMarkerFixtures.markerItem(id: "m1", parent: "$mine", receipts: [Self.helena: receipt])])

        #expect(controller.readProgress.readers(of: .init("$mine")).map(\.userID) == [Self.helena])
        #expect(controller.readProgress.readOwnMessages { _ in true } == [.init("$mine")])
    }

    /// Membership is read at each build, and an agent joining or leaving rebuilds the timeline.
    @Test
    func theLineFollowsTheMarkingAgentsMembership() async throws {
        membersSubject.send([member(Self.me), member(Self.helena), member(Self.agent, membership: .leave)])
        let controller = try await build([message("$hi", from: Self.helena), SkippedMarkerFixtures.markerItem(id: "m1", parent: "$hi")])
        #expect(controller.notTranslatedEventIDs.isEmpty)

        let rebuilt = deferFulfillment(controller.callbacks) { callback in
            if case .updatedTimelineItems = callback { true } else { false }
        }
        membersSubject.send([member(Self.me), member(Self.helena), member(Self.agent)])
        try await rebuilt.fulfill()

        #expect(controller.notTranslatedEventIDs == ["$hi"])
    }

    /// A thread's messages are in its own timeline, their markers in the room's: the thread reads the room's, and rebuilds
    /// when the room's timeline changes. 1.0.4 hardening: the pinned list too.
    @Test(arguments: [TimelineKind.thread(rootEventID: "$root"), .pinned])
    func aThreadOrThePinnedListShowsTheLineFromTheRoomsMarkers(kind: TimelineKind) async throws {
        let roomTimeline = try #require(roomProxy.timeline as? TimelineProxyMock)
        let roomItems = PassthroughSubject<([TimelineItemProxy], TimelinePaginationState), Never>()
        let roomProvider = TimelineItemProviderMock()
        roomProvider.kind = .live
        roomProvider.itemProxies = []
        roomProvider.paginationState = .init(backward: .endReached, forward: .endReached)
        roomProvider.updatePublisher = roomItems.eraseToAnyPublisher()
        roomTimeline.timelineItemProvider = roomProvider
        
        let controller = try await build([message("$in-thread", from: Self.helena)], kind: kind)
        #expect(controller.notTranslatedEventIDs.isEmpty)
        
        let rebuilt = deferFulfillment(controller.callbacks) { callback in
            if case .updatedTimelineItems = callback { true } else { false }
        }
        roomProvider.itemProxies = [SkippedMarkerFixtures.markerItem(id: "m1", parent: "$in-thread")]
        roomItems.send((roomProvider.itemProxies, roomProvider.paginationState))
        try await rebuilt.fulfill()
        
        #expect(controller.notTranslatedEventIDs == ["$in-thread"])
    }
    
    /// A marker redacted while the room is open comes back from the SDK as a redacted item with no raw JSON.
    @Test
    func aMarkerRedactedWhileOpenGetsNoRow() async throws {
        let first: [TimelineItemProxy] = [message("$hi", from: Self.helena), SkippedMarkerFixtures.markerItem(id: "m1", parent: "$hi")]
        let paginationState = TimelinePaginationState(backward: .endReached, forward: .endReached)
        let items = CurrentValueSubject<([TimelineItemProxy], TimelinePaginationState), Never>((first, paginationState))
        let provider = makeProvider(first, kind: .live, updates: items.eraseToAnyPublisher())
        let controller = try await build(provider)
        #expect(eventIDs(controller) == ["$hi"])
        
        let rebuilt = deferFulfillment(controller.callbacks) { callback in
            if case .updatedTimelineItems = callback { true } else { false }
        }
        let redacted = EventTimelineItem(configuration: .init(eventID: "$marker-m1", sender: Self.agent))
        provider.itemProxies = [message("$hi", from: Self.helena), .event(.init(item: redacted, uniqueID: .init("m1")))]
        items.send((provider.itemProxies, paginationState))
        try await rebuilt.fulfill()
        
        #expect(eventIDs(controller) == ["$hi"])
    }
    
    /// The set reaches the row of the message it names, by event ID.
    @Test
    func theMessagesRowKnowsItWasntTranslated() async {
        let items: [RoomTimelineItemProtocol] = [textRow("1"), textRow("2")]
        let chat = TimelineTestChat(items: items)
        chat.timelineController.notTranslatedEventIDs = ["$2"]
        
        await chat.deliver(items)
        
        #expect(chat.viewModel.state.timelineState.itemsDictionary[.init("2")]?.rowContext.isNotTranslated == true)
        #expect(chat.viewModel.state.timelineState.itemsDictionary[.init("1")]?.rowContext.isNotTranslated == false)
    }
    
    @Test
    func onlyADividerWithNoRowUnderItGoes() {
        let start = TimelineStartRoomTimelineItem(name: nil)
        let readMarker = ReadMarkerRoomTimelineItem(id: .virtual(uniqueID: .init("new")))
        let kept = TimelineController.droppingDividersWithoutRows([start, separator("a"), readMarker, separator("b"), textRow("1"), separator("c")])
        
        #expect(kept.map(\.id.uniqueID) == [start.id.uniqueID, readMarker.id.uniqueID, .init("b"), .init("1")])
    }
    
    // MARK: - Helpers
    
    private func separator(_ id: String) -> SeparatorRoomTimelineItem {
        SeparatorRoomTimelineItem(id: .virtual(uniqueID: .init(id)), timestamp: .mock)
    }
    
    private func textRow(_ id: String) -> TextRoomTimelineItem {
        TextRoomTimelineItem(id: .event(uniqueID: .init(id), eventOrTransactionID: .eventID("$\(id)")),
                             timestamp: .mock,
                             isOutgoing: false,
                             isEditable: false,
                             canBeRepliedTo: true,
                             sender: .init(id: Self.helena),
                             content: .init(body: "Message \(id)"))
    }

    private func build(_ itemProxies: [TimelineItemProxy], kind: TimelineKind = .live) async throws -> TimelineController {
        let paginationState = TimelinePaginationState(backward: .endReached, forward: .endReached)
        return try await build(makeProvider(itemProxies, kind: kind, updates: CurrentValueSubject((itemProxies, paginationState)).eraseToAnyPublisher()))
    }
    
    private func makeProvider(_ itemProxies: [TimelineItemProxy],
                              kind: TimelineKind,
                              updates: AnyPublisher<([TimelineItemProxy], TimelinePaginationState), Never>) -> TimelineItemProviderMock {
        let provider = TimelineItemProviderMock()
        provider.kind = kind
        provider.itemProxies = itemProxies
        provider.paginationState = TimelinePaginationState(backward: .endReached, forward: .endReached)
        provider.updatePublisher = updates
        return provider
    }
    
    private func build(_ provider: TimelineItemProviderMock) async throws -> TimelineController {
        let controller = TimelineController(roomProxy: roomProxy,
                                            timelineProxy: TimelineProxyMock(.init(timelineItemProvider: provider)),
                                            initialFocussedEventID: nil,
                                            timelineItemFactory: RoomTimelineItemFactory(userID: Self.me,
                                                                                         attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                                                                         stateEventStringBuilder: RoomStateEventStringBuilder(userID: Self.me)),
                                            mediaProvider: MediaProviderMock(.init()),
                                            userSettings: .mock())
        let updated = deferFulfillment(controller.callbacks) { callback in
            if case .updatedTimelineItems = callback { true } else { false }
        }
        try await updated.fulfill()
        return controller
    }

    private func eventIDs(_ controller: TimelineController) -> [String?] {
        controller.timelineItems.map(\.id.eventID)
    }

    private func message(_ eventID: String, from sender: String, isOwn: Bool = false) -> TimelineItemProxy {
        SkippedMarkerFixtures.message(eventID, from: sender, isOwn: isOwn)
    }

    private func profileChange(_ eventID: String) -> TimelineItemProxy {
        let item = EventTimelineItem(configuration: .init(eventID: eventID,
                                                          sender: Self.helena,
                                                          content: .profileChange(displayName: "Helena", prevDisplayName: "Hel",
                                                                                  avatarUrl: nil, prevAvatarUrl: nil)))
        return .event(.init(item: item, uniqueID: .init(eventID)))
    }

    private func divider(_ id: String) -> TimelineItemProxy {
        .virtual(.dateDivider(ts: 0), uniqueID: .init(id))
    }

    private func member(_ userID: String, membership: MembershipState = .join) -> RoomMemberProxyMock {
        RoomMemberProxyMock(with: .init(userID: userID, membership: membership))
    }
}
