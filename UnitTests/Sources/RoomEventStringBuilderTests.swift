//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import MatrixRustSDK
@testable import Spiral
import Testing

struct RoomEventStringBuilderTests {
    private let ownUserID: String
    private let stringBuilder: RoomEventStringBuilder
    
    init() {
        ownUserID = "@alice:matrix.org"
        let stateEventStringBuilder = RoomStateEventStringBuilder(userID: ownUserID)
        let attributedStringBuilder = AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock)
        
        stringBuilder = RoomEventStringBuilder(stateEventStringBuilder: stateEventStringBuilder,
                                               messageEventStringBuilder: RoomMessageEventStringBuilder(attributedStringBuilder: attributedStringBuilder,
                                                                                                        style: .senderPrefixed,
                                                                                                        ownUserID: ownUserID),
                                               shouldPrefixSenderName: true)
    }
    
    @Test
    func senderPrefix() {
        let ownMessageString = stringBuilder.buildAttributedString(for: makeMessageItem(senderID: ownUserID, senderDisplayName: "Alice"))
        #expect(ownMessageString?.string == "You: Hello, World!", "Your own messages should be prefixed with 'You'")
        
        let otherMessageString = stringBuilder.buildAttributedString(for: makeMessageItem(senderID: "@bob:matrix.org", senderDisplayName: "Bob"))
        #expect(otherMessageString?.string == "Bob: Hello, World!", "Everyone else's messages should be prefixed with their display name.")
        
        let ambiguousMessageString = stringBuilder.buildAttributedString(for: makeMessageItem(senderID: "@charlie:matrix.org",
                                                                                              senderDisplayName: "Charlie",
                                                                                              senderDisplayNameAmbiguous: true))
        #expect(ambiguousMessageString?.string == "Charlie (@charlie:matrix.org): Hello, World!",
                "Messages from senders with ambiguous display names should include their user ID in the prefix.")
        
        let ownEmoteString = stringBuilder.buildAttributedString(for: makeMessageItem(senderID: ownUserID,
                                                                                      senderDisplayName: "Alice",
                                                                                      type: .emote,
                                                                                      message: "laughs"))
        #expect(ownEmoteString?.string == "* Alice laughs", "Your own emotes shouldn't contain 'You'")
        
        let otherEmoteString = stringBuilder.buildAttributedString(for: makeMessageItem(senderID: "@bob:matrix.org",
                                                                                        senderDisplayName: "Bob",
                                                                                        type: .emote,
                                                                                        message: "sighs"))
        #expect(otherEmoteString?.string == "* Bob sighs", "Everyone else's emotes should contain their display name.")
        
        let ownPollString = stringBuilder.buildAttributedString(for: makePollItem(senderID: ownUserID, senderDisplayName: "Alice"))
        #expect(ownPollString?.string == "You: Poll: Which is better?", "Your own polls should be prefixed with 'You'")
        
        let otherPollString = stringBuilder.buildAttributedString(for: makePollItem(senderID: "@bob:matrix.org", senderDisplayName: "Bob"))
        #expect(otherPollString?.string == "Bob: Poll: Which is better?", "Everyone else's polls should be prefixed with their display name.")
    }
    
    // MARK: - Helpers
    
    private enum MockMessageType { case textMessage, emote }
    
    private func makeMessageItem(senderID: String,
                                 senderDisplayName: String? = nil,
                                 senderDisplayNameAmbiguous: Bool = false,
                                 type: MockMessageType = .textMessage,
                                 message: String = "Hello, World!") -> EventTimelineItemProxy {
        let content = switch type {
        case .textMessage: makeTextContent(message: message)
        case .emote: makeEmoteContent(message: message)
        }
        
        return .init(item: .init(configuration: .init(eventID: "1234",
                                                      sender: senderID,
                                                      senderProfile: .ready(displayName: senderDisplayName,
                                                                            displayNameAmbiguous: senderDisplayNameAmbiguous,
                                                                            avatarUrl: nil,
                                                                            status: nil,
                                                                            call: nil),
                                                      isOwn: senderID == ownUserID,
                                                      content: .msgLike(content: .init(kind: .message(content: .init(msgType: content,
                                                                                                                     body: message,
                                                                                                                     isEdited: false,
                                                                                                                     mentions: nil)),
                                                                                       inReplyTo: nil,
                                                                                       threadRoot: nil,
                                                                                       threadSummary: nil)))),
                     uniqueID: .init("0"))
    }
    
    private func makeTextContent(message: String) -> MessageType {
        .text(content: .init(body: message, formatted: nil))
    }
    
    private func makeEmoteContent(message: String) -> MessageType {
        .emote(content: .init(body: message, formatted: nil))
    }
    
    private func makePollItem(senderID: String,
                              senderDisplayName: String? = nil,
                              senderDisplayNameAmbiguous: Bool = false,
                              question: String = "Which is better?") -> EventTimelineItemProxy {
        .init(item: .init(configuration: .init(eventID: "1234",
                                               sender: senderID,
                                               senderProfile: .ready(displayName: senderDisplayName,
                                                                     displayNameAmbiguous: senderDisplayNameAmbiguous,
                                                                     avatarUrl: nil,
                                                                     status: nil,
                                                                     call: nil),
                                               isOwn: senderID == ownUserID,
                                               content: .msgLike(content: .init(kind: .poll(question: question,
                                                                                            kind: .disclosed,
                                                                                            maxSelections: 1,
                                                                                            answers: [],
                                                                                            votes: [:],
                                                                                            endTime: nil,
                                                                                            hasBeenEdited: false),
                                                                                inReplyTo: nil,
                                                                                threadRoot: nil,
                                                                                threadSummary: nil)))),
              uniqueID: .init("0"))
    }
}

// AGENT-PLATFORM: the chat list's last-message line.
extension RoomEventStringBuilderTests {
    /// Only this server's agent's notice reads as a Spiral notice, as in the timeline (1.0.4, AD66): a member, or an
    /// `@agent-…` of another server, sending the same msgtype gets its plain body, so nobody can fake a «sign-in phrase
    /// changed» line in the chat list.
    @Test
    func aNoticePreviewsAsANoticeOnlyFromThisServersAgent() throws {
        let notice = try #require(SpiralNotice(msgtype: SpiralNotice.msgtype, data: #"{"com.spiral.notice":{"kind":"phrase_changed","device_name":"iPhone"}}"#))
        let stringBuilder = RoomEventStringBuilder(stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:spiral.md"),
                                                   messageEventStringBuilder: RoomMessageEventStringBuilder(attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                                                                                            style: .senderPrefixed,
                                                                                                            ownUserID: "@alice:spiral.md"),
                                                   shouldPrefixSenderName: true)
        
        for localAgent in ["@assistant-bob:spiral.md", "@agent-x:spiral.md"] {
            let fromAgent = EventTimelineItemProxy(item: .mockSpiralNotice(sender: localAgent), uniqueID: .init("0"))
            #expect(stringBuilder.buildAttributedString(for: fromAgent)?.string.hasSuffix(": \(notice.plainText)") == true, "\(localAgent)")
        }
        
        for stranger in ["@mallory:spiral.md", "@agent-x:other.org", "@assistant-bob:other.org"] {
            let fromStranger = EventTimelineItemProxy(item: .mockSpiralNotice(sender: stranger), uniqueID: .init("1"))
            let line = try #require(stringBuilder.buildAttributedString(for: fromStranger)?.string)
            #expect(line.hasSuffix(": fallback"), "\(stranger)")
            #expect(!line.contains(notice.plainText), "\(stranger)")
        }
    }
    
    /// A template's post previews under the title its card shows, in the reader's language.
    @Test
    func aTemplatePostPreviewsUnderTheReadersTitle() {
        let builder = RoomMessageEventStringBuilder(attributedStringBuilder: AttributedStringBuilder(mentionBuilder: PlainMentionBuilder(), permalinkBuilder: .mock),
                                                    style: .plain,
                                                    ownUserID: "@alice:spiral.md",
                                                    templateTitle: { $0 == "tpl-tug-of-war" ? "Tug of war" : nil })
        func line(appID: String) -> String {
            let post = InteractivePostContent(body: "", appId: appID, runtime: "1", title: "Перетягування каната", aspect: "1:1",
                                              stateChannel: "matrix", sha256: String(repeating: "a", count: 64),
                                              url: "mxc://spiral.md/abc", fileJson: nil)
            return String(builder.buildAttributedString(for: .interactivePost(content: post), senderID: "@bob:spiral.md",
                                                        senderDisplayName: "Bob", isOutgoing: false).characters)
        }
        
        #expect(line(appID: "tpl-tug-of-war").hasSuffix("Tug of war"))
        #expect(line(appID: "a1b2c3").hasSuffix("Перетягування каната"), "an agent's own post keeps its stored title")
    }
    
    // MARK: The room list's line for an agent's tools change (SDK spiral.14)
    
    private static let agent = TimelineItemSender(id: "@assistant-bob:matrix.org", displayName: "Bob · assistant")
    
    private static let toolsState = TimelineItemContent.state(stateKey: "@assistant-bob:matrix.org",
                                                              content: .custom(eventType: SpiralToolsTimeline.stateEventType))
    
    private func latestLine(_ content: TimelineItemContent,
                            sender: TimelineItemSender = agent,
                            row: SpiralToolsRow?,
                            asked: inout Int) -> String? {
        latestEventLine(content, sender: sender, rowEvent: .init(eventId: "$t", timestamp: 1_000, sender: sender.id, row: row), asked: &asked)
            .text.map { String($0.characters) }
    }
    
    /// The line for `content`, read at 1 000 ms, with Rust's one read of the latest event answering `rowEvent`.
    private func latestEventLine(_ content: TimelineItemContent,
                                 sender: TimelineItemSender = agent,
                                 rowEvent: SpiralLatestEventToolsRow?,
                                 asked: inout Int) -> LatestEventLine {
        stringBuilder.buildLatestEventLine(for: content, sender: sender, isOutgoing: false, timestamp: 1_000) {
            asked += 1
            return rowEvent
        }
    }
    
    /// Rust's row for the room's latest tools event reads as the timeline's row: the same formatter, the whole row,
    /// and no «Bob: » in front, though this builder prefixes every other line.
    @Test
    func aToolsLatestEventReadsAsItsTimelineRow() {
        let row = SpiralToolsRow(lines: [.turnedOn(byYou: false, tool: spiralToolPublicLabel(kind: "call_recording", targetLanguage: nil))],
                                 isByYou: false)
        var asked = 0
        let line = latestLine(Self.toolsState, row: row, asked: &asked)
        
        #expect(asked == 1)
        #expect(line == stringBuilder.stateEventStringBuilder.buildSpiralToolsRowString(row, sender: Self.agent))
        #expect(line == UntranslatedL10n.stateEventSpiralToolOn("Bob · assistant", UntranslatedL10n.screenAgentCapabilitiesCallRecordingTitle))
    }
    
    /// A row of the reader's own doing says «You», as the timeline's does.
    @Test
    func aToolsLatestEventByYouSaysYou() {
        let tool = spiralToolPublicLabel(kind: "call_recording", targetLanguage: nil)
        let row = SpiralToolsRow(lines: [.turnedOff(byYou: true, tool: tool)], isByYou: true)
        var asked = 0
        
        #expect(latestLine(Self.toolsState, row: row, asked: &asked)
            == UntranslatedL10n.stateEventSpiralToolOffByYou(UntranslatedL10n.screenAgentCapabilitiesCallRecordingTitle))
    }
    
    /// No row from Rust: the line the room showed before, never an empty one.
    @Test
    func aToolsLatestEventWithoutARowKeepsTheLineBefore() {
        var asked = 0
        let line = latestLine(Self.toolsState, row: nil, asked: &asked)
        
        #expect(asked == 1)
        #expect(line == stringBuilder.buildAttributedString(for: Self.toolsState, sender: Self.agent, isOutgoing: false).map { String($0.characters) })
        #expect(line?.isEmpty == false)
    }
    
    /// SDK spiral.23: the row is drawn only for the event `latestEvent()` gave, known by its time (the latest event
    /// carries no id): the same time, the row.
    @Test
    func aToolsRowForTheSameEventIsDrawn() {
        let row = SpiralToolsRow(lines: [.turnedOn(byYou: false, tool: spiralToolPublicLabel(kind: "call_recording", targetLanguage: nil))],
                                 isByYou: false)
        var asked = 0
        
        let line = latestEventLine(Self.toolsState, rowEvent: .init(eventId: "$t", timestamp: 1_000, sender: Self.agent.id, row: row), asked: &asked)
        
        #expect(asked == 1)
        #expect(line.timestamp == 1_000)
        #expect(line.text.map { String($0.characters) }
            == UntranslatedL10n.stateEventSpiralToolOn("Bob · assistant", UntranslatedL10n.screenAgentCapabilitiesCallRecordingTitle))
    }
    
    /// SDK spiral.25: two agents' tools events in the same millisecond. The one read's row carries its sender; a row
    /// under the same time but another sender is not `latestEvent()`'s, and drawn with its sender it would name the
    /// wrong agent. The line stays `latestEvent()`'s.
    @Test
    func aToolsRowUnderTheSameTimeButAnotherSenderFallsBack() {
        let row = SpiralToolsRow(lines: [.turnedOn(byYou: false, tool: spiralToolPublicLabel(kind: "call_recording", targetLanguage: nil))],
                                 isByYou: false)
        var asked = 0
        let before = stringBuilder.buildAttributedString(for: Self.toolsState, sender: Self.agent, isOutgoing: false).map { String($0.characters) }

        let line = latestEventLine(Self.toolsState,
                                   rowEvent: .init(eventId: "$t2", timestamp: 1_000, sender: "@assistant-carol:matrix.org", row: row),
                                   asked: &asked)

        #expect(asked == 1)
        #expect(line.timestamp == 1_000)
        #expect(line.text.map { String($0.characters) } == before)
    }
    
    /// The one read found a newer tools event, perhaps another agent's: its row names no agent of its own, so drawn
    /// with `latestEvent()`'s sender it could name the wrong one. The line stays `latestEvent()`'s, under its time;
    /// the next room list diff brings the newer event.
    @Test
    func aNewerToolsRowUnderAnotherTimeFallsBack() {
        let row = SpiralToolsRow(lines: [.turnedOn(byYou: false, tool: spiralToolPublicLabel(kind: "call_recording", targetLanguage: nil))],
                                 isByYou: false)
        var asked = 0
        let before = stringBuilder.buildAttributedString(for: Self.toolsState, sender: Self.agent, isOutgoing: false).map { String($0.characters) }
        
        let line = latestEventLine(Self.toolsState, rowEvent: .init(eventId: "$t2", timestamp: 2_500, sender: Self.agent.id, row: row), asked: &asked)
        
        #expect(asked == 1)
        #expect(line.timestamp == 1_000)
        #expect(line.text.map { String($0.characters) } == before)
    }
    
    /// The latest event moved on to one with no row, or there is none to read: the line is `latestEvent()`'s, under
    /// its own time.
    @Test
    func noRowFromTheOneReadKeepsTheLatestEventsLineAndTime() {
        var asked = 0
        let before = stringBuilder.buildAttributedString(for: Self.toolsState, sender: Self.agent, isOutgoing: false).map { String($0.characters) }
        
        let movedOn = latestEventLine(Self.toolsState, rowEvent: .init(eventId: "$m", timestamp: 2_500, sender: Self.agent.id, row: nil), asked: &asked)
        let nothing = latestEventLine(Self.toolsState, rowEvent: nil, asked: &asked)
        
        #expect(asked == 2)
        #expect(movedOn.timestamp == 1_000)
        #expect(movedOn.text.map { String($0.characters) } == before)
        #expect(nothing.timestamp == 1_000)
        #expect(nothing.text.map { String($0.characters) } == before)
    }
    
    /// Rust is asked only for a tools state event; every other latest event reads as before, prefix included.
    @Test
    func onlyAToolsStateEventAsksForTheRow() {
        let row = SpiralToolsRow(lines: [.updated], isByYou: false)
        let bob = TimelineItemSender(id: "@bob:matrix.org", displayName: "Bob")
        var asked = 0
        
        let message = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: makeTextContent(message: "Hi"),
                                                                                                body: "Hi",
                                                                                                isEdited: false,
                                                                                                mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        #expect(latestLine(message, sender: bob, row: row, asked: &asked) == "Bob: Hi")
        
        let otherCustomState = TimelineItemContent.state(stateKey: "", content: .custom(eventType: "org.example.state"))
        #expect(latestLine(otherCustomState, sender: bob, row: row, asked: &asked)
            == stringBuilder.buildAttributedString(for: otherCustomState, sender: bob, isOutgoing: false).map { String($0.characters) })
        
        #expect(asked == 0)
    }
}
