//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, § 5.73): the NSE reads «your move» off the
// action's own JSON.
// AGENT-PLATFORM (W9 § 6.8, decided 2026-12-03): only an action pushes, and
// the line for the empty language comes first.
// AGENT-PLATFORM (1.0.4, I2 on iOS): read by the shared Rust crate; the
// vectors' `push` cases run in `SpiralAppStateVectorsTests`.
//

import Foundation
@testable import Spiral
import Testing
import UserNotifications

struct SpiralActionNotificationTests {
    private static func raw(type: String = SpiralAppPostSession.actionEventType,
                            mentions: [String]? = ["@bob:spiral.md"],
                            line: Any? = "emm2 placed O",
                            kind: String? = nil,
                            relatesTo: [String: Any]? = ["rel_type": "m.reference", "event_id": "$post"]) -> String {
        var content: [String: Any] = ["seq": 3, "op": ["set": ["path": "cells", "value": []]]]
        if let relatesTo { content["m.relates_to"] = relatesTo }
        if let mentions { content["m.mentions"] = ["user_ids": mentions] }
        var summary: [String: Any] = ["notify": "ping"]
        if let line { summary["line"] = line }
        if let kind { summary["notify_kind"] = kind }
        content["summary"] = summary
        let event: [String: Any] = ["type": type, "sender": "@emm2:spiral.md", "event_id": "$move", "origin_server_ts": 1, "content": content]
        let data = (try? JSONSerialization.data(withJSONObject: event)) ?? Data()
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    @Test
    func aMoveNamingTheReaderIsTheirMove() throws {
        let action = try #require(SpiralActionNotification(rawEvent: Self.raw(), receiverID: "@bob:spiral.md", language: "en"))
        #expect(action.body == "\(UntranslatedL10n.notificationInteractivePostYourMove) · emm2 placed O")
    }

    @Test
    func aMoveNestedPastWhatTheAppReadsIsNoNotification() {
        // The crate's reader nests no deeper than 127 levels, and recurses
        // nowhere: the extension's thread has little stack. The event is level 1.
        let nested = { (depth: Int) in
            String(Self.raw().dropLast()) + ",\"x\":" + String(repeating: "[", count: depth) + "1" + String(repeating: "]", count: depth) + "}"
        }
        #expect(SpiralActionNotification(rawEvent: nested(126), receiverID: "@bob:spiral.md") != nil)
        #expect(SpiralActionNotification(rawEvent: nested(127), receiverID: "@bob:spiral.md") == nil)
        #expect(SpiralActionNotification(rawEvent: nested(5000), receiverID: "@bob:spiral.md") == nil)
        #expect(SpiralActionNotification(rawEvent: "{\u{0}\"\u{0}", receiverID: "@bob:spiral.md") == nil)
    }

    @Test
    func aMoveNamingSomeoneElseOrAnotherEventIsNot() {
        #expect(SpiralActionNotification(rawEvent: Self.raw(), receiverID: "@carol:spiral.md") == nil)
        #expect(SpiralActionNotification(rawEvent: Self.raw(mentions: nil), receiverID: "@bob:spiral.md") == nil)
        #expect(SpiralActionNotification(rawEvent: Self.raw(type: "m.room.message"), receiverID: "@bob:spiral.md") == nil)
        #expect(SpiralActionNotification(rawEvent: "not json", receiverID: "@bob:spiral.md") == nil)
    }

    /// The number rule (W9 § 6.8): what the app's fold doesn't count as an
    /// action pushes nobody either. The rule reads the content, not `unsigned`.
    @Test
    func aMoveTheNumberRuleRefusesIsNoNotification() throws {
        let raw = Self.raw()
        #expect(raw.contains(#""value":[]"#))
        for literal in ["0.5", "1.0", "1e3", "-0", "9007199254740992"] {
            let forged = raw.replacingOccurrences(of: #""value":[]"#, with: #""value":[\#(literal)]"#)
            #expect(SpiralActionNotification(rawEvent: forged, receiverID: "@bob:spiral.md") == nil, "\(literal)")
        }
        let integer = raw.replacingOccurrences(of: #""value":[]"#, with: #""value":[9007199254740991,-3,0]"#)
        #expect(SpiralActionNotification(rawEvent: integer, receiverID: "@bob:spiral.md") != nil)

        let unsigned = String(raw.dropLast()) + #","unsigned":{"age":0.5}}"#
        #expect(SpiralActionNotification(rawEvent: unsigned, receiverID: "@bob:spiral.md") != nil)
    }

    /// D16: more than 50 mentions, or one longer than 255 bytes, is none.
    @Test
    func tooManyOrTooLongMentionsPushNobody() {
        let others = (0..<49).map { String(format: "@p%02d:x", $0) }
        #expect(SpiralActionNotification(rawEvent: Self.raw(mentions: others + ["@bob:spiral.md"]), receiverID: "@bob:spiral.md") != nil)
        #expect(SpiralActionNotification(rawEvent: Self.raw(mentions: others + ["@p49:x", "@bob:spiral.md"]), receiverID: "@bob:spiral.md") == nil)

        let at255 = "@" + String(repeating: "a", count: 252) + ":x"
        let at256 = "@" + String(repeating: "a", count: 253) + ":x"
        #expect(at255.utf8.count == 255)
        #expect(SpiralActionNotification(rawEvent: Self.raw(mentions: [at255, "@bob:spiral.md"]), receiverID: "@bob:spiral.md") != nil)
        #expect(SpiralActionNotification(rawEvent: Self.raw(mentions: [at256, "@bob:spiral.md"]), receiverID: "@bob:spiral.md") == nil)
    }

    /// The app says why it pinged; the push says it first (§ 5.74). No kind
    /// is a game from before kinds, and meant «your move».
    @Test
    func theKindSaysWhyThePushCame() throws {
        let body = { (kind: String?, line: Any?) throws -> String in
            try #require(SpiralActionNotification(rawEvent: Self.raw(line: line, kind: kind), receiverID: "@bob:spiral.md", language: "en")).body
        }
        #expect(try body(nil, "x") == "\(UntranslatedL10n.notificationInteractivePostYourMove) · x")
        #expect(try body("record", "emm2 · 42") == "\(UntranslatedL10n.notificationInteractivePostRecord) · emm2 · 42")
        #expect(try body("challenge", nil) == UntranslatedL10n.notificationInteractivePostChallenge)
        #expect(try body("result", "X wins") == "\(UntranslatedL10n.notificationInteractivePostResult) · X wins")
        #expect(try body("mention", "Alice gave you «milk»") == "Alice gave you «milk»", "a plain mention is its line")
        #expect(try body("mention", nil) == UntranslatedL10n.notificationInteractivePostMention)
        #expect(try body("an-unknown-kind", "x") == "\(UntranslatedL10n.notificationInteractivePostYourMove) · x")
    }

    /// A line written per language is read in the reader's (§ 5.68).
    @Test
    func aLinePerLanguageIsReadInTheReaders() throws {
        let line = { (language: String) in
            SpiralActionNotification(rawEvent: Self.raw(line: ["uk": "emm2 поставив O", "en": "emm2 placed O"]),
                                     receiverID: "@bob:spiral.md", language: language)?.line
        }
        #expect(line("uk") == "emm2 поставив O")
        #expect(line("de") == "emm2 placed O", "English when the reader's is not there")
    }

    /// The reader's language by its primary subtag, in any case, with a
    /// hyphen or Java's underscore, as the shared Rust crate reads it.
    @Test(arguments: ["uk", "uk-UA", "uk_UA", "UK"])
    func aLineIsReadByThePrimarySubtag(language: String) throws {
        let action = try #require(SpiralActionNotification(rawEvent: Self.raw(line: ["uk": "emm2 поставив O", "en": "emm2 placed O"]),
                                                           receiverID: "@bob:spiral.md", language: language))
        #expect(action.line == "emm2 поставив O")
    }

    /// L1: any member's line reaches the push, so it is a line, not a page.
    @Test
    func aLongLineIsCutForThePush() throws {
        let long = String(repeating: "я", count: 5000)
        let plain = try #require(SpiralActionNotification(rawEvent: Self.raw(line: long), receiverID: "@bob:spiral.md", language: "en"))
        let byLanguage = try #require(SpiralActionNotification(rawEvent: Self.raw(line: ["uk": long]), receiverID: "@bob:spiral.md", language: "uk"))

        for line in [plain.line, byLanguage.line] {
            #expect(line?.unicodeScalars.count == 200, "the crate's MAX_SUMMARY_LINE_SCALARS")
            #expect(line?.hasSuffix("…") == true)
        }
    }

    @Test
    func aMoveWithoutALineIsStillYourMove() throws {
        let action = try #require(SpiralActionNotification(rawEvent: Self.raw(line: nil), receiverID: "@bob:spiral.md", language: "en"))
        #expect(action.body == UntranslatedL10n.notificationInteractivePostYourMove)
    }

    /// A move names its post by `m.reference`; that is where a tap goes (§ 5.82).
    /// An event that names no post is no action, and pings nobody (decided
    /// 2026-12-03): the post would show nothing of it.
    @Test
    func aMoveNamesThePostItWasMadeIn() throws {
        let action = { (relatesTo: [String: Any]?) in
            SpiralActionNotification(rawEvent: Self.raw(relatesTo: relatesTo), receiverID: "@bob:spiral.md")
        }
        #expect(try #require(action(["rel_type": "m.reference", "event_id": "$post"])).postEventID == "$post")
        #expect(action(nil) == nil, "a move that names no post is no action")
        #expect(action(["rel_type": "m.thread", "event_id": "$root"]) == nil, "only a reference is the post")
        #expect(action(["rel_type": "m.reference", "event_id": ""]) == nil, "an empty id names no post")
    }

    // MARK: - The decided push (W9 § 6.8, 2026-12-03)

    // swiftlint:disable line_length

    /// D7 and D8 (W9 § 6.8): a hand-written event the shared Rust crate refuses pings nobody here either — a
    /// timestamp not written as an integer, or a member named twice, `m.mentions` among them.
    @Test("A forged timestamp or a member named twice pings nobody (D7, D8)")
    func aForgedTimestampOrADuplicateMemberPingsNobody() {
        let event = { (timestamp: String, contentExtra: String) in
            #"{"type":"com.spiral.app.action","event_id":"$1","sender":"@a:x","origin_server_ts":\#(timestamp),"content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,"op":{"set":{"path":"a","value":1}},"m.mentions":{"user_ids":["@b:x"]}\#(contentExtra)}}"#
        }
        #expect(SpiralActionNotification(rawEvent: event("1", ""), receiverID: "@b:x") != nil)
        for timestamp in ["true", "1.0", "1e3", "-0", "\"1\""] {
            #expect(SpiralActionNotification(rawEvent: event(timestamp, ""), receiverID: "@b:x") == nil, "\(timestamp)")
        }
        for extra in [#","m.mentions":{"user_ids":["@c:x"]}"#, #","summary":{"line":"a","line":"b"}"#] {
            #expect(SpiralActionNotification(rawEvent: event("1", extra), receiverID: "@b:x") == nil, "\(extra)")
        }
    }

    // swiftlint:enable line_length

    /// The body follows the line: a blank line for the empty language leaves
    /// the kind alone, though English has one.
    @Test
    func aBlankLineForTheEmptyLanguageLeavesTheKindAlone() throws {
        let action = try #require(SpiralActionNotification(rawEvent: Self.raw(line: ["": " ", "en": "hi"]), receiverID: "@bob:spiral.md", language: "en"))
        #expect(action.line == nil)
        #expect(action.body == UntranslatedL10n.notificationInteractivePostYourMove)
    }

    /// A tap on a game's ping opens the room on its post — the road a link to a
    /// message takes; any other notification keeps its own road.
    @Test
    func aTapOnAPingOpensTheRoomOnItsPost() {
        let ping = UNMutableNotificationContent()
        ping.roomID = "!room:spiral.md"
        ping.receiverID = "@bob:spiral.md"
        ping.eventID = "$move"
        ping.spiralPostEventID = "$post"
        #expect(ping.spiralPostRoute == .event(eventID: "$post", roomID: "!room:spiral.md", via: []))

        let message = UNMutableNotificationContent()
        message.roomID = "!room:spiral.md"
        message.receiverID = "@bob:spiral.md"
        message.eventID = "$message"
        #expect(message.spiralPostRoute == nil)
    }

    /// The receipt that clears the mention: reading the newest item of the
    /// live timeline reads to the end, past a hidden move (§ 5.73).
    @Test
    func readingTheNewestLiveItemReadsTheRoomToTheEnd() {
        let items: [RoomTimelineItemProtocol] = [Self.text("t1"), Self.text("t2"), SeparatorRoomTimelineItem(id: .virtual(uniqueID: .init("v3")), timestamp: .mock)]
        #expect(TimelineController.readsToTheEnd(items[1].id, in: items, kind: .live))
        #expect(!TimelineController.readsToTheEnd(items[0].id, in: items, kind: .live), "an older item reads only to itself")
        #expect(!TimelineController.readsToTheEnd(items[1].id, in: items, kind: .detached), "a timeline focused on the past is not the end")
        #expect(!TimelineController.readsToTheEnd(items[1].id, in: items, kind: .thread(rootEventID: "t1")))
    }

    private static func text(_ eventID: String) -> TextRoomTimelineItem {
        TextRoomTimelineItem(id: .event(uniqueID: .init(UUID().uuidString), eventOrTransactionID: .eventID(eventID)),
                             timestamp: .mock, isOutgoing: false, isEditable: false, canBeRepliedTo: true,
                             sender: .init(id: ""), content: .init(body: "x"))
    }
}
