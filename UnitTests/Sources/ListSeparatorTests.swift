//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
@testable import SpiralComponents
import Testing

/// Beside Persian digits a «·» reads as a zero (۰), so «۴ · ۲» reads as «۴۰۲»: Spiral's inline lists join with the
/// language's list separator, «، » in Arabic-script languages and « · » everywhere else.
@Suite(.serialized)
final class ListSeparatorTests {
    deinit {
        Bundle.overrideLocalizations = nil
    }

    @Test
    func theSeparatorIsTheLanguages() {
        Bundle.overrideLocalizations = ["en"]
        #expect(String.listSeparator == " \u{00B7} ")
        Bundle.overrideLocalizations = ["uk"]
        #expect(String.listSeparator == " \u{00B7} ")
        for language in ["ar", "fa", "ur"] {
            Bundle.overrideLocalizations = [language]
            #expect(String.listSeparator == "\u{060C} ", "\(language)")
        }
    }

    @Test
    func anAgentsChatsAndToolsKeepTheDotAwayFromPersianDigits() {
        Bundle.overrideLocalizations = ["fa"]
        let facts = Self.agent.chatsAndTools
        #expect(facts.contains("۴") && facts.contains("۲"))
        #expect(!Self.hasDotBesideADigit(facts), "\(facts)")

        Bundle.overrideLocalizations = ["en"]
        #expect(Self.agent.chatsAndTools == "4 chats \u{00B7} 2 tools")
    }

    /// The Agents tab's row: «● Online · 4 chats · 2 tools», the status joined to the facts the same way.
    @Test
    func anAgentCardsStatusLineJoinsByTheLanguagesSeparator() {
        Bundle.overrideLocalizations = ["fa"]
        let line = String(SpiralAgentStatusLine.text(statusTitle: UntranslatedL10n.screenAgentSpaceAgentPresenceOnline,
                                                     details: Self.agent.chatsAndTools,
                                                     separator: .listSeparator).characters)
        #expect(!line.contains("\u{00B7}"), "\(line)")
        #expect(line.components(separatedBy: "\u{060C} ").count == 3, "\(line)")

        Bundle.overrideLocalizations = ["en"]
        let english = SpiralAgentStatusLine.text(statusTitle: "Online", details: Self.agent.chatsAndTools, separator: .listSeparator)
        #expect(String(english.characters) == "Online\u{00A0}\u{00B7} 4 chats\u{00A0}\u{00B7} 2 tools")
    }

    @Test
    func anActivityRowJoinsByTheLanguagesSeparator() {
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        var item = AgentActivityListItem(id: "a", capabilityName: "messenger.reply_in_room", policyDecision: .allowedDirect,
                                         outcome: .executed, title: "Replied", reason: nil, roomName: "Room 7", createdAt: createdAt)
        item.agentName = "Agent 2"
        let now = createdAt.addingTimeInterval(300)

        Bundle.overrideLocalizations = ["fa"]
        let persian = AgentActivityScreen.rowDescription(for: item, now: now)
        #expect(!persian.contains("\u{00B7}"), "\(persian)")
        #expect(persian.hasPrefix("Agent 2\u{060C} "), "\(persian)")

        Bundle.overrideLocalizations = ["en"]
        #expect(AgentActivityScreen.rowDescription(for: item, now: now)
            == "Agent 2 \u{00B7} \(AgentRelativeTime.string(for: createdAt, now: now)) \u{00B7} Room 7")
    }

    @Test
    func anotherAssistantsStatusJoinsByTheLanguagesSeparator() {
        Bundle.overrideLocalizations = ["fa"]
        let persian = NativeCallAssistantsCopy.foreignStatus(translatesYou: nil, translates: "English", talks: false, records: true, takesNotes: true)
        #expect(!persian.contains("\u{00B7}"), "\(persian)")
        #expect(persian.components(separatedBy: "\u{060C} ").count == 3, "\(persian)")

        Bundle.overrideLocalizations = ["en"]
        #expect(NativeCallAssistantsCopy.foreignStatus(translatesYou: nil, translates: "English", talks: false, records: true, takesNotes: true)
            == [UntranslatedL10n.screenNativeCallAssistantsForeignTranslates("English"),
                UntranslatedL10n.screenNativeCallAssistantsForeignStatusAlsoRecords,
                UntranslatedL10n.screenNativeCallAssistantsForeignStatusAlsoNotes].joined(separator: " \u{00B7} "))
    }

    @Test
    func anActionNotificationJoinsByTheLanguagesSeparator() throws {
        let content: [String: Any] = ["seq": 3,
                                      "m.relates_to": ["rel_type": "m.reference", "event_id": "$post"],
                                      "m.mentions": ["user_ids": ["@bob:spiral.md"]],
                                      "summary": ["notify": "ping", "line": "3 in a row"]]
        let event: [String: Any] = ["type": SpiralAppPostSession.actionEventType, "sender": "@emm2:spiral.md", "event_id": "$move",
                                    "origin_server_ts": 1, "content": content]
        let raw = try #require(String(bytes: JSONSerialization.data(withJSONObject: event), encoding: .utf8))

        Bundle.overrideLocalizations = ["fa"]
        let persian = try #require(SpiralActionNotification(rawEvent: raw, receiverID: "@bob:spiral.md", language: "fa")).body
        #expect(persian == "\(UntranslatedL10n.notificationInteractivePostYourMove)\u{060C} 3 in a row")

        Bundle.overrideLocalizations = ["en"]
        let english = try #require(SpiralActionNotification(rawEvent: raw, receiverID: "@bob:spiral.md", language: "en")).body
        #expect(english == "\(UntranslatedL10n.notificationInteractivePostYourMove) \u{00B7} 3 in a row")
    }

    /// The viewer's title capsule: «12 Dec, 14:03 · 3 of 12», the time beside the position's first digit.
    @Test
    func theMediaViewersLinesJoinByTheLanguagesSeparator() {
        let position = TimelineMediaPreviewPosition(number: 3, count: 12)

        Bundle.overrideLocalizations = ["fa"]
        let subtitle = MediaViewerText.subtitle(date: "12 Dec, 14:03", position: position)
        #expect(subtitle == "12 Dec, 14:03\u{060C} \(UntranslatedL10n.screenMediaViewerPosition(3, 12))")
        #expect(subtitle.contains("۳") && !Self.hasDotBesideADigit(subtitle), "\(subtitle)")
        let details = MediaViewerText.fileDetails(contentType: "PDF", fileSize: 2_400_000)
        #expect(details?.hasPrefix("PDF\u{060C} ") == true, "\(details ?? "")")

        Bundle.overrideLocalizations = ["en"]
        #expect(MediaViewerText.subtitle(date: "12 Dec, 14:03", position: position) == "12 Dec, 14:03 \u{00B7} 3 of 12")
        #expect(MediaViewerText.subtitle(date: "12 Dec, 14:03", position: nil) == "12 Dec, 14:03")
        #expect(MediaViewerText.fileDetails(contentType: "PDF", fileSize: 2_400_000)
            == "PDF \u{00B7} \(UInt(2_400_000).formatted(.byteCount(style: .file)))")
        #expect(MediaViewerText.fileDetails(contentType: nil, fileSize: nil) == nil)
    }

    /// Another assistant's status and its translation row: «… · you listen».
    @Test
    func anotherAssistantsListeningLinesJoinByTheLanguagesSeparator() {
        Bundle.overrideLocalizations = ["fa"]
        let status = NativeCallAssistantsCopy.foreignStatus("Status 2", isHeard: true)
        #expect(status == "Status 2\u{060C} \(UntranslatedL10n.screenNativeCallAssistantsForeignYouListen)")
        let detail = NativeCallAssistantsCopy.foreignTranslationDetail(languages: "English", isHeard: true)
        #expect(detail == "\(UntranslatedL10n.screenNativeCallAssistantsForeignForLanguage("English"))\u{060C} "
            + UntranslatedL10n.screenNativeCallAssistantsForeignYouListen)

        Bundle.overrideLocalizations = ["en"]
        #expect(NativeCallAssistantsCopy.foreignStatus("Status 2", isHeard: true)
            == "Status 2 \u{00B7} \(UntranslatedL10n.screenNativeCallAssistantsForeignYouListen)")
        #expect(NativeCallAssistantsCopy.foreignStatus("Status 2", isHeard: false) == "Status 2")
        #expect(NativeCallAssistantsCopy.foreignTranslationDetail(languages: "English", isHeard: true)
            == "\(UntranslatedL10n.screenNativeCallAssistantsForeignForLanguage("English")) \u{00B7} "
            + UntranslatedL10n.screenNativeCallAssistantsForeignYouListen)
        #expect(NativeCallAssistantsCopy.foreignTranslationDetail(languages: "English", isHeard: false)
            == UntranslatedL10n.screenNativeCallAssistantsForeignForLanguage("English"))
    }

    @Test
    func aStoppedTracksLineJoinsByTheLanguagesSeparator() {
        Bundle.overrideLocalizations = ["fa"]
        #expect(NativeCallTranslationCopy.stoppedDetail
            == "\(UntranslatedL10n.screenNativeCallCapsuleStopped)\u{060C} \(UntranslatedL10n.screenNativeCallCapsuleContinue)")

        Bundle.overrideLocalizations = ["en"]
        #expect(NativeCallTranslationCopy.stoppedDetail
            == "\(UntranslatedL10n.screenNativeCallCapsuleStopped) \u{00B7} \(UntranslatedL10n.screenNativeCallCapsuleContinue)")
    }

    /// A tile's caption: a name that ends in a digit, then «On hold» or «Reconnecting».
    @Test
    func aTilesCaptionJoinsByTheLanguagesSeparator() {
        Bundle.overrideLocalizations = ["fa"]
        #expect(NativeCallVideoTileView.captionLine(name: "Taras 2", isOnHold: true, isReconnecting: false)
            == "Taras 2\u{060C} \(UntranslatedL10n.screenNativeCallStatusOnHold)")
        #expect(NativeCallVideoTileView.captionLine(name: "Taras 2", isOnHold: false, isReconnecting: true)
            == "Taras 2\u{060C} \(UntranslatedL10n.screenNativeCallParticipantReconnecting)")

        Bundle.overrideLocalizations = ["en"]
        #expect(NativeCallVideoTileView.captionLine(name: "Taras 2", isOnHold: true, isReconnecting: false)
            == "Taras 2 \u{00B7} \(UntranslatedL10n.screenNativeCallStatusOnHold)")
        #expect(NativeCallVideoTileView.captionLine(name: "Taras 2", isOnHold: false, isReconnecting: true)
            == "Taras 2 \u{00B7} \(UntranslatedL10n.screenNativeCallParticipantReconnecting)")
        #expect(NativeCallVideoTileView.captionLine(name: "Taras 2", isOnHold: false, isReconnecting: false) == "Taras 2")
        #expect(NativeCallVideoTileView.captionLine(name: nil, isOnHold: true, isReconnecting: false) == nil)
    }

    /// The room event naming an agent's tools, every one by name.
    @Test
    func anAgentsToolsJoinByTheLanguagesSeparator() {
        let builder = RoomStateEventStringBuilder(userID: "@alice:matrix.org")
        let sender = TimelineItemSender(id: "@assistant-bob:matrix.org", displayName: "Bob")
        let row = SpiralToolsRow(lines: [.snapshot(tools: [spiralToolPublicLabel(kind: "call_recording", targetLanguage: nil),
                                                           spiralToolPublicLabel(kind: "call_summary", targetLanguage: nil)])],
                                 isByYou: false)
        let tools = { [UntranslatedL10n.screenAgentCapabilitiesCallRecordingTitle, UntranslatedL10n.screenAgentCapabilitiesCallSummaryTitle] }

        Bundle.overrideLocalizations = ["fa"]
        #expect(builder.buildSpiralToolsRowString(row, sender: sender)
            == UntranslatedL10n.stateEventSpiralToolsActive("Bob", tools().joined(separator: "\u{060C} ")))

        Bundle.overrideLocalizations = ["en"]
        #expect(builder.buildSpiralToolsRowString(row, sender: sender)
            == UntranslatedL10n.stateEventSpiralToolsActive("Bob", tools().joined(separator: " \u{00B7} ")))
    }

    /// The translations join the same way: «۲ از ۵، رایگان», never «۲ از ۵ · رایگان».
    @Test
    func noArabicScriptTranslationPutsADotBesideADigit() throws {
        for language in ["ar", "fa", "ur"] {
            let url = try #require(Bundle.lprojBundle(for: language)?.url(forResource: "Untranslated", withExtension: "strings"))
            let strings = try #require(NSDictionary(contentsOf: url) as? [String: String])
            let dotted = strings.filter { $0.value.contains("\u{00B7}") }.keys.sorted()
            #expect(dotted.isEmpty, "\(language): \(dotted)")
        }

        Bundle.overrideLocalizations = ["fa"]
        let partial = UntranslatedL10n.screenNativeCallTranslatePartialBy(2, 5, "Taras")
        #expect(partial.contains("۵"))
        #expect(!Self.hasDotBesideADigit(partial), "\(partial)")
    }

    // MARK: - Helpers

    private static let agent = AgentSpaceAgentCard(agentID: "agent-1", matrixUserID: "@assistant-owner:spiral.md", displayName: "A",
                                                   avatarMXC: nil, kind: "personal_assistant", visibility: "public",
                                                   lifecycleState: "active", roomCount: 4, activeToolCount: 2)

    /// A «·» with a digit of any script next to it, across the spaces between them.
    private static func hasDotBesideADigit(_ text: String) -> Bool {
        let characters = Array(text)
        return characters.indices.contains { index in
            guard characters[index] == "\u{00B7}" else { return false }
            let before = characters[..<index].last { !$0.isWhitespace }
            let after = characters[characters.index(after: index)...].first { !$0.isWhitespace }
            return [before, after].contains { $0?.isNumber == true }
        }
    }
}
