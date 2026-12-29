//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): what a call notification amounts to (`call-outcome-vectors.json`, the SDK's
// `crates/spiral-platform/tests/vectors/call-outcome.json`, agreed with Android), run through the Rust FFI's
// `spiralCallOfContent` and through the chat's call tile, which only draws what Rust decided.
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralCallOutcomeVectorsTests {
    @Test
    func rustGivesEveryCaseTheAgreedCall() throws {
        let cases = try Self.cases()
        #expect(cases.count == 75) // spiral.12: a ring still going is an outcome of its own
        for vector in cases {
            let facts = vector.facts
            let ringTs = facts.ringTs
            let call = spiralCallOfContent(sender: facts.sender, ownUserId: facts.ownUserID, isDm: facts.isDM,
                                           ringTsMillis: ringTs, sendFailed: facts.sendFailed, content: facts.content)
            #expect(try call == vector.expect.call(ringTs: ringTs), "\(vector.name)")
        }
    }

    @Test
    func theTileDrawsEveryCaseAsAgreed() throws {
        for vector in try Self.cases() {
            let facts = vector.facts
            let expect = vector.expect
            let ringTs = facts.ringTs
            let tile = try Self.tile(for: facts, ringTs: ringTs)
            #expect(tile.ringsUntil == (expect.rings == true ? Self.date(ringTs + Self.lifetimeMs) : nil), "\(vector.name)")
            #expect(tile.isVoiceCall == (expect.kind == "voice"), "\(vector.name)")
            #expect(tile.isOutgoing == (expect.direction == "outgoing"), "\(vector.name)")

            switch tile.callState {
            case .active(let activeMembers, let callStartTimestamp, let isGroup, let isCallerAlone, let canJoin):
                #expect(expect.outcome == "running", "\(vector.name)")
                #expect(activeMembers == facts.people, "\(vector.name)")
                #expect(callStartTimestamp == expect.startedTs.map(Self.date), "\(vector.name)")
                #expect(isGroup == expect.isGroup, "\(vector.name)")
                #expect(isCallerAlone == expect.callerAlone, "\(vector.name)")
                #expect(canJoin == expect.canJoin, "\(vector.name)")
            case .tombstoned(let outcome):
                let words = try #require(Self.words(expect, facts: facts), "\(vector.name): \(expect.outcome) is no ended call")
                #expect(tile.tombstoneTitle(for: outcome) == words.title, "\(vector.name)")
                #expect(tile.tombstoneSubtitle(for: outcome) == words.subtitle, "\(vector.name)")
                #expect((outcome == .missed) == (expect.outcome == "missed" && expect.isMissed), "\(vector.name)")
                #expect((outcome == .ringing) == (expect.outcome == "ringing"), "\(vector.name)")
                #expect(tile.isMissed == expect.isMissed, "\(vector.name)")
            }
        }
    }

    // MARK: - The tile

    /// The ended tile's words for the agreed outcome, as the call tile has always worded them. The length comes from
    /// the facts' own timestamps, as the tile measured it before Rust did, not from Rust's answer.
    private static func words(_ expect: Expect, facts: Facts) -> (title: String, subtitle: String?)? {
        let start = expect.outcome == "answered" ? facts.outcome.answeredTs ?? facts.outcome.firstJoinedTs : facts.outcome.firstJoinedTs
        let length = start.flatMap { start in
            facts.outcome.endedTs.flatMap { end in length(TimeInterval(end > start ? end - start : 0) / 1000) }
        }
        return switch expect.outcome {
        case "ringing": (L10n.commonUserStartedACall(facts.sender), nil)
        // Never `missed` for a group: red and this title come from `is_missed`.
        case "group_declined" where expect.isMissed, "ended" where expect.isMissed: (UntranslatedL10n.screenNativeCallTileMissedGroup, nil)
        case "declined": (expect.byMe == true ? L10n.commonCallYouDeclined : L10n.commonCallDeclined, nil)
        case "group_declined", "ended": (UntranslatedL10n.screenNativeCallTileEnded, nil)
        case "missed": (UntranslatedL10n.screenNativeCallTileMissed, UntranslatedL10n.screenNativeCallTileCallBack)
        case "cancelled": (UntranslatedL10n.screenNativeCallTileCancelled, nil)
        case "answered": (expect.direction == "outgoing" ? UntranslatedL10n.screenNativeCallTileOutgoing : UntranslatedL10n.screenNativeCallTileIncoming,
                          length)
        case "group":
            (expect.isMissed ? UntranslatedL10n.screenNativeCallTileMissedGroup : UntranslatedL10n.screenNativeCallTileGroup,
             [length, expect.ownJoined == true ? nil : UntranslatedL10n.screenNativeCallTileNotJoined].compactMap(\.self).joined(separator: " · ").nilIfEmpty)
        default: nil
        }
    }

    /// A ring of mine the send queue gave up on is a local echo that failed for good.
    private static func tile(for facts: Facts, ringTs: UInt64) throws -> CallNotificationRoomTimelineItem {
        let factory = RoomTimelineItemFactory(userID: facts.ownUserID,
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: facts.ownUserID))
        let sendState: EventSendState? = facts.sendFailed ? .sendingFailed(error: .crossVerificationRequired, isRecoverable: false) : nil
        let item = EventTimelineItem(configuration: .init(sender: facts.sender, timestamp: ringTs, localSendState: sendState, content: facts.content))
        let proxy = EventTimelineItemProxy(item: item, uniqueID: .init("0"))
        return try #require(factory.buildTimelineItem(for: proxy, isDM: facts.isDM) as? CallNotificationRoomTimelineItem)
    }

    /// The tile's formatter, as it was before Rust decided the call.
    private static func length(_ duration: TimeInterval) -> String? {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: duration)
    }

    private static func date(_ millis: UInt64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
    }

    // MARK: - The vectors

    /// The SDK's `call-outcome.json` as it was agreed: a stale copy fails here.
    private static let vectorsSHA256 = "a94a289a818327753357225dcf7cd8a87b34cff0b3ccb8bc203bf642e34a13c7"

    /// The lifetime every vector's notification states.
    private static let lifetimeMs: UInt64 = 30000

    private static func cases() throws -> [Vector] {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "call-outcome-vectors", withExtension: "json"))
        let data = try Data(contentsOf: url)
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == vectorsSHA256)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(File.self, from: data).factsCases
    }

    private final class BundleToken { }

    private struct UnknownWord: Error { let word: String }

    private struct File: Decodable {
        let factsCases: [Vector]
    }

    private struct Vector: Decodable {
        let name: String
        let facts: Facts
        let expect: Expect
    }

    private struct Facts: Decodable {
        let sender: String
        let ownUserId: String
        let isDm: Bool
        let notificationType: String?
        let callIntent: String?
        let declinedBy: [String]
        let activeMembers: [String]
        let isJoined: Bool
        let outcome: Outcome
        /// How long the ring still rings from now; negative, how long ago it stopped.
        let ringsForMs: Int64
        let sendFailed: Bool

        var ownUserID: String {
            ownUserId
        }

        var isDM: Bool {
            isDm
        }

        /// The ring's timestamp that makes it ring for `ringsForMs` from now.
        var ringTs: UInt64 {
            UInt64(Int64(Date.now.timeIntervalSince1970 * 1000) + ringsForMs - Int64(SpiralCallOutcomeVectorsTests.lifetimeMs))
        }

        /// The call's members, each person once whatever their devices.
        var people: [String] {
            var seen = Set<String>()
            return activeMembers.filter { seen.insert($0).inserted }
        }

        var content: TimelineItemContent {
            .rtcNotification(callIntent: callIntent,
                             declinedBy: declinedBy,
                             activeMembers: activeMembers,
                             callStartTsMillis: nil,
                             isJoined: isJoined,
                             notificationType: notificationType,
                             lifetimeMs: SpiralCallOutcomeVectorsTests.lifetimeMs,
                             outcome: .init(answeredBy: outcome.answeredBy,
                                            answeredTsMillis: outcome.answeredTs,
                                            joinedBy: outcome.joinedBy,
                                            firstJoinedTsMillis: outcome.firstJoinedTs,
                                            ownUserJoined: outcome.ownUserJoined,
                                            endedTsMillis: outcome.endedTs,
                                            agentsAnswer: outcome.agentsAnswer))
        }
    }

    private struct Outcome: Decodable {
        let answeredBy: [String]
        let answeredTs: UInt64?
        let joinedBy: [String]
        let firstJoinedTs: UInt64?
        let ownUserJoined: Bool
        let endedTs: UInt64?
        let agentsAnswer: Bool
    }

    private struct Expect: Decodable {
        let outcome: String
        let kind: String
        let direction: String
        let lengthSecs: UInt64?
        let byMe: Bool?
        let ownJoined: Bool?
        let startedTs: UInt64?
        let isGroup: Bool?
        let callerAlone: Bool?
        let ownInCall: Bool?
        let canJoin: Bool?
        let rings: Bool?
        let isMissed: Bool

        func call(ringTs: UInt64) throws -> SpiralCall {
            let outcome: SpiralCallOutcome = switch outcome {
            case "running": try .running(startedTsMillis: startedTs, isGroup: #require(isGroup), callerAlone: #require(callerAlone), ownInCall: #require(ownInCall),
                                             canJoin: #require(canJoin))
            case "ringing": .ringing
            case "declined": try .declined(byMe: #require(byMe))
            case "missed": .missed
            case "cancelled": .cancelled
            case "answered": .answered(lengthSecs: lengthSecs)
            case "group": try .group(lengthSecs: lengthSecs, ownJoined: #require(ownJoined))
            case "group_declined": try .groupDeclined(byMe: #require(byMe))
            case "ended": .ended
            case let word: throw UnknownWord(word: word)
            }
            let kind: SpiralCallKind = switch kind {
            case "voice": .voice
            case "video": .video
            case let word: throw UnknownWord(word: word)
            }
            let direction: SpiralCallDirection = switch direction {
            case "incoming": .incoming
            case "outgoing": .outgoing
            case let word: throw UnknownWord(word: word)
            }
            return SpiralCall(outcome: outcome, kind: kind, direction: direction, isMissed: isMissed,
                              ringsUntilTsMillis: rings == true ? ringTs + SpiralCallOutcomeVectorsTests.lifetimeMs : nil)
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
