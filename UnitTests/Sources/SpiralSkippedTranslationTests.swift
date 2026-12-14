//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane AU): the «Not translated» marker (`~/Projects/docs/DESIGNS/skipped-translation-marker.md`,
// its amendments agreed with iOS). A marker is trusted only from one of this server's agents that is a joined member,
// about a message of this room that isn't an agent's own, isn't redacted and no agent's Tool answered; one line per
// message whatever the number of markers.
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct SpiralSkippedTranslationTests {
    private static let me = "@me:spiral.md"
    private static let person = "@helena:spiral.md"
    private static let agent = "@agent-translator-1:spiral.md"
    private static let assistant = "@assistant-jacob:spiral.md"
    private static let parent = "$parent"

    // MARK: - The trust rule, one condition at a time

    @Test
    func aJoinedAgentsTranslateMarkerOnAPersonsMessageShowsTheLine() {
        #expect(notTranslated() == [Self.parent])
    }

    @Test
    func anAssistantIsAnAgentToo() {
        #expect(notTranslated(markers: [marker(from: Self.assistant)], joined: [Self.assistant]) == [Self.parent])
    }

    @Test
    func aPersonCantMarkAMessage() {
        #expect(notTranslated(markers: [marker(from: Self.person)], joined: [Self.person]).isEmpty)
    }

    @Test
    func anotherServersAgentCantMarkAMessage() {
        let foreignAgent = "@agent-translator-1:elsewhere.org"
        #expect(notTranslated(markers: [marker(from: foreignAgent)], joined: [foreignAgent]).isEmpty)
    }

    @Test
    func anAgentThatIsntJoinedCantMarkAMessage() {
        #expect(notTranslated(joined: []).isEmpty)
    }

    @Test
    func aMarkerWithoutTranslateDrawsNothing() {
        #expect(notTranslated(markers: [marker(kinds: ["summarize"])]).isEmpty)
        #expect(notTranslated(markers: [marker(kinds: [])]).isEmpty)
    }

    /// A message of another room, or one this timeline hasn't loaded, has no row to draw under.
    @Test
    func aMissingMessageDrawsNothing() {
        #expect(notTranslated(markers: [marker(parent: "$elsewhere")]).isEmpty)
    }

    @Test
    func aRedactedMessageDrawsNothing() {
        #expect(notTranslated(messages: [Self.parent: .init(senderID: Self.person, isRedacted: true)]).isEmpty)
    }

    @Test
    func anAgentsOwnMessageDrawsNothing() {
        #expect(notTranslated(messages: [Self.parent: .init(senderID: Self.assistant, isRedacted: false)]).isEmpty)
    }

    /// Amendment 6: one agent translates while another marks.
    @Test
    func aMessageAnAgentAnsweredDrawsNothing() {
        #expect(notTranslated(answered: [Self.parent]).isEmpty)
    }

    /// The author sees the line under their own message too, with the same words as everyone.
    @Test
    func theOwnMessageShowsTheLine() {
        #expect(notTranslated(messages: [Self.parent: .init(senderID: Self.me, isRedacted: false)]) == [Self.parent])
    }

    // MARK: - One line, and forward tolerance

    @Test
    func manyMarkersFromManyAgentsGiveOneLine() {
        let markers = [marker(), marker(), marker(from: Self.assistant), marker(from: Self.person)]
        #expect(notTranslated(markers: markers, joined: [Self.agent, Self.assistant]) == [Self.parent])
    }

    @Test
    func unknownKindsAndFieldsAreIgnored() throws {
        let content = try json(#"""
        {"m.relates_to": {"rel_type": "m.reference", "event_id": "$parent", "key": "x"},
         "com.spiral.tool.skipped": {"kinds": ["summarize", 7, "translate", {"a": 1}], "reason": "later"},
         "com.spiral.tool.skipped.v2": true}
        """#)
        let marker = try #require(SpiralSkippedTranslation.Marker(senderID: Self.agent, content: content))
        #expect(marker.kinds == ["summarize", "translate"])
        #expect(notTranslated(markers: [marker]) == [Self.parent])
    }

    @Test
    func onlyAReferenceToOneEventIsAMarker() throws {
        #expect(try SpiralSkippedTranslation.Marker(senderID: Self.agent, content: json(#"""
        {"m.relates_to": {"rel_type": "m.annotation", "event_id": "$parent"}, "com.spiral.tool.skipped": {"kinds": ["translate"]}}
        """#)) == nil)
        #expect(try SpiralSkippedTranslation.Marker(senderID: Self.agent, content: json(#"""
        {"m.relates_to": {"rel_type": "m.reference"}, "com.spiral.tool.skipped": {"kinds": ["translate"]}}
        """#)) == nil)
        #expect(try SpiralSkippedTranslation.Marker(senderID: Self.agent, content: json(#"""
        {"com.spiral.tool.skipped": {"kinds": ["translate"]}}
        """#)) == nil)
    }

    // MARK: - From the timeline's events

    @Test
    func theScanReadsMarkersFromTheirRawEvent() {
        let scan = SpiralSkippedTranslation.scan([SkippedMarkerFixtures.message(Self.parent, from: Self.person), SkippedMarkerFixtures.markerItem(id: "m1")],
                                                 joinedUserIDs: [Self.agent],
                                                 ownUserID: Self.me)
        #expect(scan.notTranslatedEventIDs == [Self.parent])
        #expect(scan.markerIDs == [.init("m1")])
    }

    /// Every marker is kept out of the rows, a marker the rule doesn't trust included.
    @Test
    func anUntrustedMarkerHasNoRowEither() {
        let scan = SpiralSkippedTranslation.scan([SkippedMarkerFixtures.message(Self.parent, from: Self.person), SkippedMarkerFixtures.markerItem(id: "m1", sender: Self.person)],
                                                 joinedUserIDs: [Self.agent, Self.person],
                                                 ownUserID: Self.me)
        #expect(scan.notTranslatedEventIDs.isEmpty)
        #expect(scan.markerIDs == [.init("m1")])
    }

    @Test
    func theScanSeesARedactedMessage() {
        let redacted = EventTimelineItem(configuration: .init(eventID: Self.parent, sender: Self.person))
        let scan = SpiralSkippedTranslation.scan([.event(.init(item: redacted, uniqueID: .init("p"))), SkippedMarkerFixtures.markerItem(id: "m1")],
                                                 joinedUserIDs: [Self.agent],
                                                 ownUserID: Self.me)
        #expect(scan.notTranslatedEventIDs.isEmpty)
    }

    /// Amendment 6: another agent's Tool output (`com.matrixagent.automation_output`) replying to the message answers it. An
    /// agent's ordinary reply doesn't.
    @Test
    func anAgentsToolOutputAnswersTheMessage() {
        let output = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Hallo","com.matrixagent.automation_output":"v=1"}}"#
        let plain = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Hallo"}}"#

        let answered = SpiralSkippedTranslation.scan([SkippedMarkerFixtures.message(Self.parent, from: Self.person),
                                                      SkippedMarkerFixtures.reply(to: Self.parent, from: Self.assistant, originalJSON: output),
                                                      SkippedMarkerFixtures.markerItem(id: "m1")],
                                                     joinedUserIDs: [Self.agent, Self.assistant],
                                                     ownUserID: Self.me)
        #expect(answered.notTranslatedEventIDs.isEmpty)

        let unanswered = SpiralSkippedTranslation.scan([SkippedMarkerFixtures.message(Self.parent, from: Self.person),
                                                        SkippedMarkerFixtures.reply(to: Self.parent, from: Self.assistant, originalJSON: plain),
                                                        SkippedMarkerFixtures.reply(to: Self.parent, from: Self.person, originalJSON: output),
                                                        SkippedMarkerFixtures.markerItem(id: "m1")],
                                                       joinedUserIDs: [Self.agent, Self.assistant],
                                                       ownUserID: Self.me)
        #expect(unanswered.notTranslatedEventIDs == [Self.parent], "a person's message can't pass for a Tool's output")
    }

    /// The SDK drops a redacted marker when it builds the timeline; one redacted while the room is open is redacted in
    /// place, its raw JSON gone, and must neither become a «Message deleted» row nor count as a redacted message.
    @Test
    func aMarkerRedactedInPlaceStillHasNoRow() {
        let redactedMarker = EventTimelineItem(configuration: .init(eventID: "$marker-m0", sender: Self.agent))
        let scan = SpiralSkippedTranslation.scan([SkippedMarkerFixtures.message(Self.parent, from: Self.person),
                                                  .event(.init(item: redactedMarker, uniqueID: .init("m0"))),
                                                  SkippedMarkerFixtures.markerItem(id: "m1")],
                                                 known: ["$marker-m0": .marker(nil)],
                                                 joinedUserIDs: [Self.agent],
                                                 ownUserID: Self.me)
        #expect(scan.markerIDs == [.init("m0"), .init("m1")])
        #expect(scan.notTranslatedEventIDs == [Self.parent])
    }
    
    /// A person's redacted message is still a redacted message, whatever its type was.
    @Test
    func aPersonsRedactedEventIsNoMarker() {
        let redacted = EventTimelineItem(configuration: .init(eventID: "$gone",
                                                              sender: Self.person,
                                                              originalJSON: #"{"type":"com.spiral.tool.skipped","content":{}}"#))
        let scan = SpiralSkippedTranslation.scan([.event(.init(item: redacted, uniqueID: .init("gone")))],
                                                 joinedUserIDs: [Self.agent],
                                                 ownUserID: Self.me)
        #expect(scan.markerIDs.isEmpty)
    }
    
    /// An agent's reply this device can't decrypt may be the translation: no line rather than a wrong one.
    @Test
    func anAgentsUndecryptableReplyAnswersTheMessage() {
        let scan = SpiralSkippedTranslation.scan([SkippedMarkerFixtures.message(Self.parent, from: Self.person),
                                                  SkippedMarkerFixtures.undecryptableReply(to: Self.parent, from: Self.assistant),
                                                  SkippedMarkerFixtures.markerItem(id: "m1")],
                                                 joinedUserIDs: [Self.agent, Self.assistant],
                                                 ownUserID: Self.me)
        #expect(scan.notTranslatedEventIDs.isEmpty)
    }
    
    /// A thread's message is in the thread's timeline, its marker (which names no thread) in the room's.
    @Test
    func theRoomsMarkersReachAThreadsMessages() {
        let scan = SpiralSkippedTranslation.scan([SkippedMarkerFixtures.message(Self.parent, from: Self.person)],
                                                 roomEvents: [SkippedMarkerFixtures.message("$other", from: Self.person),
                                                               SkippedMarkerFixtures.markerItem(id: "m1")],
                                                 joinedUserIDs: [Self.agent],
                                                 ownUserID: Self.me)
        #expect(scan.notTranslatedEventIDs == [Self.parent])
        #expect(scan.markerIDs.isEmpty, "the room's markers aren't the thread's rows")
    }
    
    /// 1.0.4 hardening: the pinned list's messages are in their own timeline, and the Tool's translation that answers
    /// one replies in the room's.
    @Test
    func aToolOutputInTheRoomAnswersAPinnedMessage() {
        let output = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Hallo","com.matrixagent.automation_output":"v=1"}}"#
        let pinned = [SkippedMarkerFixtures.message(Self.parent, from: Self.person)]
        
        let answered = SpiralSkippedTranslation.scan(pinned,
                                                     roomEvents: [SkippedMarkerFixtures.reply(to: Self.parent, from: Self.assistant, originalJSON: output),
                                                                  SkippedMarkerFixtures.markerItem(id: "m1")],
                                                     joinedUserIDs: [Self.agent, Self.assistant],
                                                     ownUserID: Self.me)
        let undecryptable = SpiralSkippedTranslation.scan(pinned,
                                                          roomEvents: [SkippedMarkerFixtures.undecryptableReply(to: Self.parent, from: Self.assistant),
                                                                       SkippedMarkerFixtures.markerItem(id: "m1")],
                                                          joinedUserIDs: [Self.agent, Self.assistant],
                                                          ownUserID: Self.me)
        
        #expect(answered.notTranslatedEventIDs.isEmpty)
        #expect(undecryptable.notTranslatedEventIDs.isEmpty)
    }
    
    // MARK: - The scan's cost (1.0.4 hardening)
    
    /// The room's markers name messages a thread or the pinned list doesn't have; their replies aren't read.
    @Test
    func aReplyToAMessageOfAnotherTimelineIsNotRead() throws {
        let output = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Hallo","com.matrixagent.automation_output":"v=1"}}"#
        let reply = SkippedMarkerFixtures.reply(to: "$elsewhere", from: Self.assistant, originalJSON: output)
        
        let scan = SpiralSkippedTranslation.scan([SkippedMarkerFixtures.message(Self.parent, from: Self.person)],
                                                 roomEvents: [reply,
                                                              SkippedMarkerFixtures.markerItem(id: "m1"),
                                                              SkippedMarkerFixtures.markerItem(id: "m2", parent: "$elsewhere")],
                                                 joinedUserIDs: [Self.agent, Self.assistant],
                                                 ownUserID: Self.me)
        
        #expect(scan.notTranslatedEventIDs == [Self.parent])
        #expect(try Self.rawJSONReads(reply) == 0)
    }
    
    /// An event's raw JSON is read once: the next scan takes what the last one learnt, and still finds the same line.
    @Test
    func aRebuildDoesntReadAKnownEventAgain() throws {
        let markerItem = SkippedMarkerFixtures.markerItem(id: "m1")
        let post = SkippedMarkerFixtures.otherEvent("$post", from: Self.person, type: "com.spiral.app")
        let roomMarker = SkippedMarkerFixtures.markerItem(id: "m2", parent: "$second")
        let items = [SkippedMarkerFixtures.message(Self.parent, from: Self.person), SkippedMarkerFixtures.message("$second", from: Self.person), markerItem, post]
        
        let first = SpiralSkippedTranslation.scan(items, roomEvents: [roomMarker], joinedUserIDs: [Self.agent], ownUserID: Self.me)
        #expect(first.learnt == ["$marker-m1": .marker(marker(parent: Self.parent)),
                                 "$post": .notMarker,
                                 "$marker-m2": .marker(marker(parent: "$second"))])
        let reads = try [markerItem, post, roomMarker].map(Self.rawJSONReads)
        
        let second = SpiralSkippedTranslation.scan(items, roomEvents: [roomMarker], known: first.learnt, joinedUserIDs: [Self.agent], ownUserID: Self.me)
        
        #expect(try [markerItem, post, roomMarker].map(Self.rawJSONReads) == reads)
        #expect(second.notTranslatedEventIDs == [Self.parent, "$second"])
        #expect(second.markerIDs == [.init("m1")])
        #expect(second.learnt.isEmpty)
    }
    
    // MARK: - Helpers
    
    /// How often the scan asked the SDK for the item's raw JSON.
    private static func rawJSONReads(_ item: TimelineItemProxy) throws -> Int {
        guard case let .event(event) = item else {
            Issue.record("Not an event")
            return -1
        }
        return try #require(event.item.lazyProvider as? LazyTimelineItemProviderSDKMock).debugInfoCallsCount
    }

    private func notTranslated(markers: [SpiralSkippedTranslation.Marker]? = nil,
                               messages: [String: SpiralSkippedTranslation.Message] = [Self.parent: .init(senderID: Self.person, isRedacted: false)],
                               answered: Set<String> = [],
                               joined: Set<String> = [Self.agent]) -> Set<String> {
        SpiralSkippedTranslation.notTranslatedEventIDs(markers: markers ?? [marker()],
                                                       messages: messages,
                                                       answeredEventIDs: answered,
                                                       joinedUserIDs: joined,
                                                       ownUserID: Self.me)
    }

    private func marker(from sender: String = Self.agent, parent: String = Self.parent, kinds: [String] = ["translate"]) -> SpiralSkippedTranslation.Marker {
        SpiralSkippedTranslation.Marker(senderID: sender, content: ["m.relates_to": ["rel_type": "m.reference", "event_id": parent],
                                                                    "com.spiral.tool.skipped": ["kinds": kinds]])!
    }

    private func json(_ string: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any])
    }
}

// MARK: - Timeline events

/// Timeline events as the SDK hands them over, for the scan and the controller.
@MainActor
enum SkippedMarkerFixtures {
    static func markerJSON(parent: String, kinds: String = #"["translate"]"#) -> String {
        #"{"type":"com.spiral.tool.skipped","content":{"m.relates_to":{"rel_type":"m.reference","event_id":"\#(parent)"},"com.spiral.tool.skipped":{"kinds":\#(kinds)}}}"#
    }

    static func markerItem(id: String, sender: String = "@agent-translator-1:spiral.md", parent: String = "$parent",
                    receipts: [String: Receipt] = [:]) -> TimelineItemProxy {
        var configuration = EventTimelineItemSDKMockConfiguration(eventID: "$marker-\(id)",
                                                                  sender: sender,
                                                                  readReceipts: receipts,
                                                                  originalJSON: markerJSON(parent: parent))
        configuration.content = .msgLike(content: .init(kind: .other(eventType: .roomMessage), inReplyTo: nil, threadRoot: nil, threadSummary: nil))
        return .event(.init(item: EventTimelineItem(configuration: configuration), uniqueID: .init(id)))
    }

    /// A custom message-like event that isn't a marker, e.g. an interactive post.
    static func otherEvent(_ eventID: String, from sender: String, type: String) -> TimelineItemProxy {
        var configuration = EventTimelineItemSDKMockConfiguration(eventID: eventID, sender: sender, originalJSON: #"{"type":"\#(type)","content":{}}"#)
        configuration.content = .msgLike(content: .init(kind: .other(eventType: .roomMessage), inReplyTo: nil, threadRoot: nil, threadSummary: nil))
        return .event(.init(item: EventTimelineItem(configuration: configuration), uniqueID: .init(eventID)))
    }

    static func message(_ eventID: String, from sender: String, isOwn: Bool = false, receipts: [String: Receipt] = [:]) -> TimelineItemProxy {
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: .text(content: .init(body: "Hi", formatted: nil)),
                                                                                               body: "Hi",
                                                                                               isEdited: false,
                                                                                               mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        let item = EventTimelineItem(configuration: .init(eventID: eventID, sender: sender, isOwn: isOwn, readReceipts: receipts, content: content))
        return .event(.init(item: item, uniqueID: .init(eventID)))
    }

    static func undecryptableReply(to parent: String, from sender: String) -> TimelineItemProxy {
        let inReplyTo = InReplyToDetailsSDKMock()
        inReplyTo.eventIdReturnValue = parent
        let content = TimelineItemContent.msgLike(content: .init(kind: .unableToDecrypt(msg: .unknown),
                                                                 inReplyTo: inReplyTo,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        let item = EventTimelineItem(configuration: .init(eventID: "$utd-\(parent)", sender: sender, content: content))
        return .event(.init(item: item, uniqueID: .init("utd-\(parent)")))
    }
    
    static func reply(to parent: String, from sender: String, originalJSON: String) -> TimelineItemProxy {
        let inReplyTo = InReplyToDetailsSDKMock()
        inReplyTo.eventIdReturnValue = parent
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: .text(content: .init(body: "Hallo", formatted: nil)),
                                                                                               body: "Hallo",
                                                                                               isEdited: false,
                                                                                               mentions: nil)),
                                                                 inReplyTo: inReplyTo,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        let eventID = "$reply-\(UUID().uuidString)"
        let item = EventTimelineItem(configuration: .init(eventID: eventID, sender: sender, originalJSON: originalJSON, content: content))
        return .event(.init(item: item, uniqueID: .init(eventID)))
    }
}
