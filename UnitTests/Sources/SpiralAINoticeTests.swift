//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import SwiftUI
import Testing

/// 1.0.5: which messages say «This is AI, not a person», and that VoiceOver reads it with the message.
@MainActor
struct SpiralAINoticeTests {
    private nonisolated static let me = "@me:spiral.md"
    private static let agent = "@agent-olena-1:spiral.md"
    private nonisolated static let marked = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Hi","com.spiral.ai_notice":true}}"#
    private nonisolated static let unmarked = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Hi"}}"#
    
    // MARK: - The mark
    
    @Test(arguments: [
        (#"true"#, true),
        (#"false"#, false),
        (#""true""#, false),
        (#"1"#, false),
        (#"1.0"#, false),
        (#"null"#, false),
        (#"{"since":1}"#, false),
        (#"[true]"#, false)
    ])
    func onlyTheJSONValueTrueIsTheMark(value: String, isMarked: Bool) {
        #expect(SpiralAINotice.isMarked(originalJSON: #"{"content":{"body":"Hi","com.spiral.ai_notice":\#(value)}}"#) == isMarked)
    }
    
    @Test(arguments: [
        unmarked,
        #"{"content":{"body":"Hi","com.matrixagent.automation_output":"v=1"}}"#,
        #"{"content":{"body":"* Hi","m.new_content":{"body":"Hi","com.spiral.ai_notice":true}}}"#,
        #"{"com.spiral.ai_notice":true,"content":{"body":"Hi"}}"#,
        #"{"content":{}}"#,
        "",
        "not JSON"
    ])
    func anEventWithoutTheMarkInItsContentHasNone(json: String) {
        #expect(!SpiralAINotice.isMarked(originalJSON: json))
    }
    
    // MARK: - The rows
    
    @Test
    func anAgentsMarkedAnswerShowsTheLine() throws {
        let row = try #require(textRow(event(json: Self.marked)))
        
        #expect(row.properties.hasAINotice)
        #expect(row.body == "Hi", "what is copied, quoted and forwarded stays the message's own")
    }
    
    @Test
    func anAnswerWithoutTheMarkShowsNone() throws {
        #expect(try #require(textRow(event(json: Self.unmarked))).properties.hasAINotice == false)
        #expect(try #require(textRow(event(json: nil))).properties.hasAINotice == false)
    }
    
    /// A person can put anything in their message, and `@agent-…` of another server is anybody's name.
    @Test(arguments: ["@helena:spiral.md", "@agent-olena-1:elsewhere.org", "@agentolena:spiral.md"])
    func nobodyElsesMessageShowsTheLine(sender: String) throws {
        #expect(try #require(textRow(event(sender: sender, json: Self.marked))).properties.hasAINotice == false)
    }
    
    /// The SDK keeps the original event's JSON beside the edit's.
    @Test
    func anEditedAnswerKeepsTheLine() throws {
        let row = try #require(textRow(event(json: Self.marked, isEdited: true)))
        
        #expect(row.properties.isEdited)
        #expect(row.properties.hasAINotice)
    }
    
    /// The key came later: until then the event's JSON is the encrypted one, without the mark.
    @Test
    func anAnswerThatOpensLaterShowsTheLine() throws {
        let eventID = "$\(UUID().uuidString)"
        let closed = TimelineItemContent.msgLike(content: .init(kind: .unableToDecrypt(msg: .unknown), inReplyTo: nil, threadRoot: nil, threadSummary: nil))
        let item = EventTimelineItemProxy(item: .init(configuration: .init(eventID: eventID,
                                                                           sender: Self.agent,
                                                                           originalJSON: #"{"type":"m.room.encrypted","content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#,
                                                                           content: closed)),
                                          uniqueID: .init(eventID))
        let row = try #require(factory.buildTimelineItem(for: item, isDM: true) as? EncryptedRoomTimelineItem)
        #expect(!row.properties.hasAINotice)
        
        #expect(try #require(textRow(event(eventID, json: Self.marked))).properties.hasAINotice)
    }
    
    @Test
    func onlyATextMessageShowsTheLine() throws {
        let notice = try #require(factory.buildTimelineItem(for: event(json: Self.marked, type: .notice(content: .init(body: "Hi", formatted: nil))),
                                                            isDM: true) as? NoticeRoomTimelineItem)
        #expect(!notice.properties.hasAINotice)
    }
    
    @Test
    func aRemovedAnswerShowsNone() throws {
        let eventID = "$\(UUID().uuidString)"
        #expect(try #require(textRow(event(eventID, json: Self.marked))).properties.hasAINotice)
        
        let removed = EventTimelineItemProxy(item: .init(configuration: .init(eventID: eventID, sender: Self.agent)), uniqueID: .init(eventID))
        let row = try #require(factory.buildTimelineItem(for: removed, isDM: true) as? RedactedRoomTimelineItem)
        #expect(!row.properties.hasAINotice)
    }
    
    /// The raw JSON is an FFI call, and every build of the timeline goes through every row.
    @Test
    func anEventIsReadOnce() throws {
        let item = event(json: Self.marked)
        let provider = try #require(item.item.lazyProvider as? LazyTimelineItemProviderSDKMock)
        
        for _ in 0..<3 {
            #expect(try #require(textRow(item)).properties.hasAINotice)
        }
        
        #expect(provider.debugInfoCallsCount == 1)
    }
    
    @Test
    func aPersonsEventIsNeverRead() throws {
        let item = event(sender: "@helena:spiral.md", json: Self.marked)
        let provider = try #require(item.item.lazyProvider as? LazyTimelineItemProviderSDKMock)
        
        _ = textRow(item)
        
        #expect(provider.debugInfoCallsCount == 0)
    }
    
    @Test(arguments: [TimelineKind.live, .thread(rootEventID: "$root"), .pinned])
    func theRoomAThreadAndThePinnedListShowTheLine(kind: TimelineKind) async throws {
        let paginationState = TimelinePaginationState(backward: .endReached, forward: .endReached)
        let items: [TimelineItemProxy] = [.event(event(json: Self.marked))]
        let provider = TimelineItemProviderMock()
        provider.kind = kind
        provider.itemProxies = items
        provider.paginationState = paginationState
        provider.updatePublisher = CurrentValueSubject((items, paginationState)).eraseToAnyPublisher()
        let controller = TimelineController(roomProxy: JoinedRoomProxyMock(.init(ownUserID: Self.me)),
                                            timelineProxy: TimelineProxyMock(.init(timelineItemProvider: provider)),
                                            initialFocussedEventID: nil,
                                            timelineItemFactory: factory,
                                            mediaProvider: MediaProviderMock(.init()),
                                            userSettings: .mock())
        let updated = deferFulfillment(controller.callbacks) { callback in
            if case .updatedTimelineItems = callback { true } else { false }
        }
        try await updated.fulfill()
        
        #expect(controller.timelineItems.compactMap { ($0 as? TextRoomTimelineItem)?.properties.hasAINotice } == [true])
    }
    
    // MARK: - Helpers
    
    private let factory = RoomTimelineItemFactory(userID: Self.me,
                                                  attributedStringBuilder: AttributedStringBuilder(cacheKey: "SpiralAINoticeTests",
                                                                                                   mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                                  stateEventStringBuilder: RoomStateEventStringBuilder(userID: Self.me))
    
    private func textRow(_ item: EventTimelineItemProxy) -> TextRoomTimelineItem? {
        factory.buildTimelineItem(for: item, isDM: true) as? TextRoomTimelineItem
    }
    
    private func event(_ eventID: String = "$\(UUID().uuidString)",
                       sender: String = Self.agent,
                       json: String?,
                       type: MessageType = .text(content: .init(body: "Hi", formatted: nil)),
                       isEdited: Bool = false) -> EventTimelineItemProxy {
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: type,
                                                                                               body: "Hi",
                                                                                               isEdited: isEdited,
                                                                                               mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        return .init(item: .init(configuration: .init(eventID: eventID, sender: sender, originalJSON: json, content: content)), uniqueID: .init(eventID))
    }
}

/// VoiceOver reads the row as one element: who, the answer, that a machine wrote it, the time.
@Suite(AccessibilityTree())
@MainActor
struct SpiralAINoticeAccessibilityTests {
    @Test
    func theLineIsReadOnceBetweenTheAnswerAndTheTime() async throws {
        let label = try #require(try await rowLabel(hasAINotice: true))
        let notice = UntranslatedL10n.screenRoomTimelineAiNotice
        
        #expect(label.components(separatedBy: notice).count == 2)
        let answer = try #require(label.range(of: "Ask for the garden table."))
        let line = try #require(label.range(of: notice))
        let time = try #require(label.range(of: Date.mock.formattedTime()))
        #expect(answer.upperBound <= line.lowerBound)
        #expect(line.upperBound <= time.lowerBound)
    }
    
    @Test
    func anAnswerWithoutTheLineReadsNone() async throws {
        let label = try #require(try await rowLabel(hasAINotice: false))
        #expect(!label.contains(UntranslatedL10n.screenRoomTimelineAiNotice))
    }
    
    private func rowLabel(hasAINotice: Bool) async throws -> String? {
        let item = TextRoomTimelineItem(id: .randomEvent,
                                        timestamp: .mock,
                                        isOutgoing: false,
                                        isEditable: false,
                                        canBeRepliedTo: true,
                                        sender: .init(id: "@assistant-alice:spiral.md", displayName: "Alice · assistant"),
                                        content: .init(body: "Ask for the garden table."),
                                        properties: .init(hasAINotice: hasAINotice))
        let host = UIHostingController(rootView: TextRoomTimelineView(timelineItem: item)
            .environment(\.timelineContext, TimelineViewModel.mock.context)
            .environment(\.timelineRowContext, TimelineRowContext(isDM: true)))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100)) // The tree is built on the next pass of the run loop.
        return AccessibilityElements.all(in: host.view).compactMap(\.accessibilityLabel).first { $0.contains("Alice · assistant") }
    }
}
