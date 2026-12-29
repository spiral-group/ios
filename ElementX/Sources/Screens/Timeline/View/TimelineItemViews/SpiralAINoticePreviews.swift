//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): «This is AI, not a person» under an assistant's answers, in the chats people meet it in.
//

import SwiftUI

struct SpiralAINotice_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    private typealias Room = RoomScreenTimeline_Previews
    
    private static let assistant = TimelineItemSender(id: "@assistant-helena:spiral.md", displayName: "Helena · assistant")
    
    private static let dmViewModels = Room.makeViewModels(name: "Helena · assistant", items: dmItems, dmPartner: assistant)
    private static let groupViewModels = Room.makeViewModels(name: "Marcus's party", items: groupItems)
    private static let answersViewModels = Room.makeViewModels(name: "Weekend trip", items: answersItems)
    
    static var previews: some View {
        Room.room(dmViewModels)
            .previewDisplayName("A chat with an assistant")
        Room.room(groupViewModels)
            .previewDisplayName("A group")
        Room.room(answersViewModels)
            .previewDisplayName("Other answers")
        bubbles(wideTimeItems)
            .previewDisplayName("Pinned, and a wide time")
        // Without an address in the text nothing is fetched.
        TextRoomTimelineView(timelineItem: Room.text("link", "The second cabin, by the lake.", from: assistant, minute: 32, properties: .init(hasAINotice: true)),
                             linkMetadata: ["https://cabins.example": .init(metadata: LinkMetadata(siteName: "Cabins", title: "A cabin by the lake", image: nil))])
            .modifier(Bubbles(context: answersViewModels.timeline.context))
            .previewDisplayName("A link preview")
    }
    
    /// The rows alone, from the bottom up, as a chat shows them.
    private static func bubbles(_ items: [TextRoomTimelineItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(items, id: \.id) { item in
                TextRoomTimelineView(timelineItem: item)
                    .environment(\.timelineRowContext, TimelineRowContext(isDM: true, isPinned: true))
            }
        }
        .modifier(Bubbles(context: answersViewModels.timeline.context))
    }
    
    private struct Bubbles: ViewModifier {
        let context: TimelineViewModel.Context
        
        func body(content: Content) -> some View {
            content
                .environment(\.timelineContext, context)
                .environmentObject(context)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .background(.compound.bgCanvasDefault)
        }
    }
    
    // MARK: - The chats
    
    /// The first answer and one hours later carry the line, the answer between them doesn't.
    private static var dmItems: [RoomTimelineItemProtocol] {
        [
            SeparatorRoomTimelineItem(id: .virtual(uniqueID: .init("today")), timestamp: Room.time(minute: 2)),
            Room.text("ask", "How do I briefly congratulate a colleague on a promotion?", from: Room.me, minute: 2),
            Room.text("first", "For example: “Congratulations on the new role! You earned it.” Shall I make it warmer?", from: assistant, minute: 2,
                      properties: .init(hasAINotice: true)),
            Room.text("warmer", "Yes, a little warmer", from: Room.me, minute: 3),
            Room.text("second", "“So glad your work was noticed. Best of luck in the new role!”", from: assistant, minute: 3),
            Room.text("ukrainian", "And now in Ukrainian", from: Room.me, minute: 200),
            Room.text("later", "«Щиро вітаю! Тішуся, що вашу роботу помітили.»", from: assistant, minute: 200,
                      properties: .init(hasAINotice: true))
        ]
    }
    
    private static var groupItems: [RoomTimelineItemProtocol] {
        [
            Room.text("saturday", "Who else do we invite on Saturday?", from: Room.helena, minute: 20),
            Room.text("ideas", "Three ideas where six of us can go?", from: Room.marcus, minute: 21),
            Room.text("answer", "1. Bowling\n2. An escape room\n3. Board games in a café", from: assistant, minute: 21,
                      properties: .init(replyDetails: quote(Room.marcus, "Three ideas where six of us can go?"),
                                        reactions: [AggregatedReaction(accountOwnerID: Room.me.id, key: "👍",
                                                                       senders: [ReactionSender(id: Room.helena.id, timestamp: .mock)])],
                                        hasAINotice: true)),
            Room.text("in", "The escape room, I'm in", from: Room.helena, minute: 22),
            Room.text("me", "Me too", from: Room.me, minute: 22)
        ]
    }
    
    /// A quote no wider than a word, more beside the time than it usually has, and text that ends in a block.
    private static var answersItems: [RoomTimelineItemProtocol] {
        [
            Room.text("short", "Yes", from: assistant, minute: 30,
                      properties: .init(replyDetails: quote(Room.me, "Open?"), hasAINotice: true)),
            Room.text("warned", "The gate closes at ten.", from: assistant, minute: 31,
                      properties: .init(isEdited: true, encryptionAuthenticity: .notGuaranteed(color: .gray), hasAINotice: true)),
            Room.text("thread", "I found two cabins by the lake.", from: assistant, minute: 32,
                      properties: .init(threadSummary: .loaded(senderID: Room.priya.id,
                                                               sender: Room.priya,
                                                               latestEventContent: .message(.text(.init(body: "The second one"))),
                                                               numberOfReplies: 2),
                                        hasAINotice: true)),
            TextRoomTimelineItem(id: Room.event("code"),
                                 timestamp: Room.time(minute: 33),
                                 isOutgoing: false,
                                 isEditable: false,
                                 canBeRepliedTo: true,
                                 sender: assistant,
                                 content: .init(body: "", formattedBody: code),
                                 properties: .init(hasAINotice: true))
        ]
    }
    
    private static var wideTimeItems: [TextRoomTimelineItem] {
        [
            Room.text("pinned", "At ten.", from: assistant, minute: 30, properties: .init(hasAINotice: true)),
            Room.text("wide", "The gate closes at ten.", from: assistant, minute: 31,
                      properties: .init(isEdited: true, encryptionAuthenticity: .notGuaranteed(color: .gray), hasAINotice: true))
        ]
    }
    
    private static var code: AttributedString? {
        AttributedStringBuilder(cacheKey: "preview", mentionBuilder: MentionBuilder(), permalinkBuilder: .mock)
            .fromHTML("<p>The door's code:</p><pre><code>4711</code></pre>")
    }
    
    private static func quote(_ sender: TimelineItemSender, _ body: String) -> TimelineItemReplyDetails {
        .loaded(sender: sender, eventID: "$quoted", eventContent: .message(.text(.init(body: body))))
    }
}
