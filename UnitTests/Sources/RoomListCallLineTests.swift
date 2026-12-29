//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, the room list design's concept A): the room list's line for a call, drawn from Rust's
// answer (`Room.spiralLatestCall`) in the call tile's own words.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct RoomListCallLineTests {
    @Test
    func everyOutcomeReadsAsItsTileWithItsSymbolAndColour() {
        let cases = [
            Case(.running(startedTsMillis: nil, isGroup: false, callerAlone: true, ownInCall: false, canJoin: true), .incoming, "phone.fill", "video.fill", L10n.commonUserStartedACall("Taras"), .success),
            Case(.running(startedTsMillis: nil, isGroup: false, callerAlone: true, ownInCall: true, canJoin: false), .outgoing, "phone.fill", "video.fill", UntranslatedL10n.screenNativeCallTileOutgoing, .success),
            Case(.running(startedTsMillis: 1000, isGroup: false, callerAlone: false, ownInCall: true, canJoin: true), .incoming, "phone.fill", "video.fill", L10n.commonCallInProgress, .success),
            Case(.running(startedTsMillis: 1000, isGroup: true, callerAlone: false, ownInCall: false, canJoin: true), .incoming, "phone.fill", "video.fill", L10n.commonGroupCallInProgress, .success),
            Case(.missed, .incoming, "phone.arrow.down.left", "arrow.down.left.video", UntranslatedL10n.screenNativeCallTileMissed, .critical, isMissed: true),
            // It still rings, before the caller's membership arrives, in a group too: not missed yet.
            Case(.ringing, .incoming, "phone", "video", L10n.commonUserStartedACall("Taras"), .secondary, ringsUntil: 1000),
            // A group's ring I neither joined nor declined has a title of its own, in red (operator 2026-12-22).
            Case(.group(lengthSecs: 725, ownJoined: false), .incoming, "phone.arrow.down.left", "arrow.down.left.video", "\(UntranslatedL10n.screenNativeCallTileMissedGroup) · 12m", .critical, isMissed: true),
            Case(.groupDeclined(byMe: false), .incoming, "phone.arrow.down.left", "arrow.down.left.video", UntranslatedL10n.screenNativeCallTileMissedGroup, .critical, isMissed: true),
            Case(.ended, .incoming, "phone.arrow.down.left", "arrow.down.left.video", UntranslatedL10n.screenNativeCallTileMissedGroup, .critical, isMissed: true),
            Case(.answered(lengthSecs: 89), .incoming, "phone.arrow.down.left", "arrow.down.left.video", "\(UntranslatedL10n.screenNativeCallTileIncoming) · 1m", .secondary),
            Case(.answered(lengthSecs: 1458), .outgoing, "phone.arrow.up.right", "arrow.up.right.video", "\(UntranslatedL10n.screenNativeCallTileOutgoing) · 24m", .secondary),
            Case(.answered(lengthSecs: nil), .incoming, "phone.arrow.down.left", "arrow.down.left.video", UntranslatedL10n.screenNativeCallTileIncoming, .secondary),
            Case(.cancelled, .outgoing, "phone.arrow.up.right", "arrow.up.right.video", UntranslatedL10n.screenNativeCallTileCancelled, .secondary),
            Case(.declined(byMe: true), .incoming, "phone.down", "video.slash", L10n.commonCallYouDeclined, .secondary),
            Case(.declined(byMe: false), .outgoing, "phone.down", "video.slash", L10n.commonCallDeclined, .secondary),
            Case(.groupDeclined(byMe: true), .incoming, "phone.down", "video.slash", UntranslatedL10n.screenNativeCallTileEnded, .secondary),
            Case(.groupDeclined(byMe: false), .incoming, "phone", "video", UntranslatedL10n.screenNativeCallTileEnded, .secondary),
            Case(.group(lengthSecs: 725, ownJoined: true), .incoming, "phone", "video", "\(UntranslatedL10n.screenNativeCallTileGroup) · 12m", .secondary),
            Case(.group(lengthSecs: 725, ownJoined: false), .outgoing, "phone", "video", "\(UntranslatedL10n.screenNativeCallTileGroup) · 12m", .secondary),
            Case(.group(lengthSecs: nil, ownJoined: true), .incoming, "phone", "video", UntranslatedL10n.screenNativeCallTileGroup, .secondary),
            Case(.ended, .incoming, "phone", "video", UntranslatedL10n.screenNativeCallTileEnded, .secondary)
        ]
        for item in cases {
            for (kind, symbol) in [(SpiralCallKind.voice, item.voice), (.video, item.video)] {
                let line = RoomListCallLine(call: SpiralCall(outcome: item.outcome, kind: kind, direction: item.direction, isMissed: item.isMissed, ringsUntilTsMillis: item.ringsUntil), senderName: "Taras")
                let isRunning = if case .running = item.outcome { true } else { false }
                // A length is read with its units spelled out; without one the words are read as they are.
                let spoken = item.words.firstMatch(of: /^(.*) · (\d+)m$/).map { "\($0.1), \($0.2) \($0.2 == "1" ? "minute" : "minutes")" }
                #expect(line == RoomListCallLine(words: item.words, symbol: symbol, tone: item.tone, isRunning: isRunning, spokenWords: spoken), "\(item.outcome) \(kind) \(item.direction)")
            }
        }
    }

    /// The minutes are those that passed; a call under a minute keeps its seconds.
    @Test(arguments: zip([0, 29, 59, 60, 299, 3599, 3600, 3959, 90061], ["0s", "29s", "59s", "1m", "4m", "59m", "1h", "1h 5m", "25h 1m"]))
    func theLengthIsInWholeMinutes(lengthSecs: UInt64, length: String) {
        let call = SpiralCall(outcome: .answered(lengthSecs: lengthSecs), kind: .voice, direction: .incoming, isMissed: false, ringsUntilTsMillis: nil)
        #expect(RoomListCallLine(call: call, senderName: "Taras").words == "\(UntranslatedL10n.screenNativeCallTileIncoming) · \(length)")
    }

    /// The operator's own words for it, «4 хв» and «1 год 5 хв»; the abbreviated hour would be «1 г».
    @Test(arguments: zip([29, 250, 3959], ["29 с", "4 хв", "1 год 5 хв"]))
    func theLengthHasTheLanguagesShortWords(lengthSecs: TimeInterval, length: String) {
        let text = CallNotificationRoomTimelineItem.formattedLengthInLists(lengthSecs, locale: Locale(identifier: "uk_UA"))
        #expect(text.replacing(/\s/, with: " ") == length)
    }

    /// VoiceOver's, for the chat list and the Calls tab alike.
    @Test(arguments: zip([29, 250, 3959, 7260], [["29 seconds", "29 секунд"], ["4 minutes", "4 хвилини"], ["1 hour, 5 minutes", "1 година і 5 хвилин"], ["2 hours, 1 minute", "2 години і 1 хвилина"]]))
    func theSpokenLengthHasFullWords(lengthSecs: TimeInterval, lengths: [String]) {
        for (locale, length) in zip(["en_GB", "uk_UA"], lengths) {
            let text = CallNotificationRoomTimelineItem.spokenLengthInLists(lengthSecs, locale: Locale(identifier: locale))
            #expect(text.replacing(/\s/, with: " ") == length)
        }
    }

    /// Beside Persian digits a «·» reads as a zero: Arabic-script languages join the length with «، ».
    @Test
    func theLengthIsJoinedByTheLanguagesSeparator() {
        defer { Bundle.overrideLocalizations = nil }
        let call = SpiralCall(outcome: .answered(lengthSecs: 89), kind: .voice, direction: .incoming, isMissed: false, ringsUntilTsMillis: nil)

        Bundle.overrideLocalizations = ["fa"]
        #expect(RoomListCallLine(call: call, senderName: "Taras").words == "تماس ورودی\u{060C} 1m")
        Bundle.overrideLocalizations = ["ar"]
        #expect(RoomListCallLine(call: call, senderName: "Taras").words == "مكالمة واردة\u{060C} 1m")
        Bundle.overrideLocalizations = ["en"]
        #expect(RoomListCallLine(call: call, senderName: "Taras").words == "Incoming call \u{00B7} 1m")
    }

    @Test
    func aCallRowReadsRustsAnswer() async {
        let line = await Self.builder.buildLatestCallLine(for: Self.call, sender: TimelineItemSender(id: "@taras:spiral.md", displayName: "Taras")) {
            SpiralCall(outcome: .running(startedTsMillis: nil, isGroup: false, callerAlone: true, ownInCall: false, canJoin: true), kind: .voice, direction: .incoming, isMissed: false, ringsUntilTsMillis: nil)
        }
        #expect(line == RoomListCallLine(words: L10n.commonUserStartedACall("Taras"), symbol: "phone.fill", tone: .success, isRunning: true))
    }

    /// No answer from Rust: no call line, so the row keeps today's «Call started».
    @Test
    func aCallRowWithoutAnAnswerKeepsTodaysLine() async {
        let sender = TimelineItemSender(id: "@taras:spiral.md", displayName: "Taras")
        let line = await Self.builder.buildLatestCallLine(for: Self.call, sender: sender) { nil }
        #expect(line == nil)
        #expect(Self.builder.buildAttributedString(for: Self.call, sender: sender, isOutgoing: false).map { String($0.characters) }
            == "Taras: \(L10n.commonCallStarted)")
    }

    @Test
    func anotherEventAsksRustNothing() async {
        var asked = false
        let line = await Self.builder.buildLatestCallLine(for: .callInvite, sender: TimelineItemSender(id: "@taras:spiral.md")) {
            asked = true
            return SpiralCall(outcome: .missed, kind: .voice, direction: .incoming, isMissed: true, ringsUntilTsMillis: nil)
        }
        #expect(line == nil)
        #expect(!asked)
    }

    // MARK: - Helpers

    private struct Case {
        let outcome: SpiralCallOutcome
        let direction: SpiralCallDirection
        let voice: String
        let video: String
        let words: String
        let tone: RoomListCallLine.Tone
        let isMissed: Bool
        let ringsUntil: UInt64?

        init(_ outcome: SpiralCallOutcome, _ direction: SpiralCallDirection, _ voice: String, _ video: String, _ words: String,
             _ tone: RoomListCallLine.Tone, isMissed: Bool = false, ringsUntil: UInt64? = nil) {
            self.outcome = outcome
            self.direction = direction
            self.voice = voice
            self.video = video
            self.words = words
            self.tone = tone
            self.isMissed = isMissed
            self.ringsUntil = ringsUntil
        }
    }

    private static let call = TimelineItemContent.rtcNotification(callIntent: "audio",
                                                                  declinedBy: [],
                                                                  activeMembers: [],
                                                                  callStartTsMillis: nil,
                                                                  isJoined: false,
                                                                  notificationType: "ring",
                                                                  lifetimeMs: 30000,
                                                                  outcome: .init(answeredBy: [],
                                                                                 answeredTsMillis: nil,
                                                                                 joinedBy: [],
                                                                                 firstJoinedTsMillis: nil,
                                                                                 ownUserJoined: false,
                                                                                 endedTsMillis: nil,
                                                                                 agentsAnswer: false))

    private static let builder = RoomEventStringBuilder(stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@me:spiral.md"),
                                                        messageEventStringBuilder: RoomMessageEventStringBuilder(attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                                                                                                 style: .senderPrefixed,
                                                                                                                 ownUserID: "@me:spiral.md"),
                                                        shouldPrefixSenderName: true)
}
