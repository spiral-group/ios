//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK

nonisolated struct RoomEventStringBuilder {
    let stateEventStringBuilder: RoomStateEventStringBuilder
    let messageEventStringBuilder: RoomMessageEventStringBuilder
    let shouldPrefixSenderName: Bool
    
    func buildAttributedString(for eventItemProxy: EventTimelineItemProxy) -> AttributedString? {
        buildAttributedString(for: eventItemProxy.content,
                              sender: eventItemProxy.sender,
                              isOutgoing: eventItemProxy.isOwn)
    }
    
    func buildAttributedString(for content: TimelineItemContent, sender: TimelineItemSender, isOutgoing: Bool) -> AttributedString? {
        let displayName = sender.disambiguatedDisplayName ?? sender.id
        
        switch content {
        case .msgLike(let messageLikeContent):
            switch messageLikeContent.kind {
            case .message(let messageContent):
                return messageEventStringBuilder.buildAttributedString(for: messageContent.msgType, senderID: sender.id, senderDisplayName: displayName, isOutgoing: isOutgoing)
            case .sticker:
                if messageEventStringBuilder.style == .typeBolded {
                    var string = AttributedString(L10n.commonSticker)
                    string.bold()
                    return string
                }
                return prefix(L10n.commonSticker, with: displayName, isOutgoing: isOutgoing)
            case .poll(let question, _, _, _, _, _, _):
                if messageEventStringBuilder.style == .typeBolded {
                    let questionPlaceholder = "{question}"
                    var finalString = AttributedString(L10n.commonPollSummary(questionPlaceholder))
                    finalString.bold()
                    let normalString = AttributedString(question)
                    finalString.replace(questionPlaceholder, with: normalString)
                    return finalString
                }
                return prefix(L10n.commonPollSummary(question), with: displayName, isOutgoing: isOutgoing)
            case .redacted:
                return prefix(L10n.commonMessageRemoved, with: displayName, isOutgoing: isOutgoing)
            case .unableToDecrypt(let encryptedMessage):
                let errorMessage = switch encryptedMessage {
                case .megolmV1AesSha2(_, .sentBeforeWeJoined): L10n.commonUnableToDecryptNoAccess
                case .megolmV1AesSha2(_, .verificationViolation): L10n.commonUnableToDecryptVerificationViolation
                case .megolmV1AesSha2(_, .unknownDevice), .megolmV1AesSha2(_, .unsignedDevice): L10n.commonUnableToDecryptInsecureDevice
                default: L10n.commonWaitingForDecryptionKey
                }
                return prefix(errorMessage, with: displayName, isOutgoing: isOutgoing)
            case .liveLocation:
                return messageEventStringBuilder.buildAttributedStringForLiveLocation(senderDisplayName: displayName, isOutgoing: isOutgoing)
            case .other:
                return nil // We shouldn't receive these without asking for custom event types.
            }
        case .failedToParseMessageLike, .failedToParseState:
            return prefix(L10n.commonUnsupportedEvent, with: displayName, isOutgoing: isOutgoing)
        case .state(let stateKey, let state):
            return stateEventStringBuilder
                .buildString(for: state, stateKey: stateKey, sender: sender, isOutgoing: isOutgoing) // AGENT-PLATFORM: stateKey
                .map(AttributedString.init)
        case .roomMembership(let userID, let displayName, let change, let reason):
            return stateEventStringBuilder
                .buildString(for: change, reason: reason, memberUserID: userID, memberDisplayName: displayName, sender: sender, isOutgoing: isOutgoing)
                .map(AttributedString.init)
        case .profileChange(let displayName, let prevDisplayName, let avatarUrl, let prevAvatarUrl):
            return stateEventStringBuilder
                .buildProfileChangeString(displayName: displayName,
                                          previousDisplayName: prevDisplayName,
                                          avatarURLString: avatarUrl,
                                          previousAvatarURLString: prevAvatarUrl,
                                          memberID: sender.id,
                                          memberDisplayName: sender.disambiguatedDisplayName ?? sender.id,
                                          memberIsYou: isOutgoing)
                .map(AttributedString.init)
        case .callInvite:
            return prefix(L10n.commonUnsupportedCall, with: displayName, isOutgoing: isOutgoing)
        case .rtcNotification:
            return prefix(L10n.commonCallStarted, with: displayName, isOutgoing: isOutgoing)
        }
    }
    
    private func prefix(_ eventSummary: String, with senderDisplayName: String, isOutgoing: Bool) -> AttributedString {
        guard shouldPrefixSenderName else {
            return AttributedString(eventSummary)
        }
        let attributedEventSummary = AttributedString(eventSummary.trimmingCharacters(in: .whitespacesAndNewlines))
        
        var attributedSenderDisplayName = AttributedString(isOutgoing ? L10n.commonYou : senderDisplayName)
        attributedSenderDisplayName.bold()
        
        // Don't include the message body in the markdown otherwise it makes tappable links.
        return attributedSenderDisplayName + ": " + attributedEventSummary
    }
    
    static func pinnedEventStringBuilder(userID: String) -> Self {
        RoomEventStringBuilder(stateEventStringBuilder: .init(userID: userID),
                               messageEventStringBuilder: .init(attributedStringBuilder: AttributedStringBuilder(cacheKey: "pinnedEvents", mentionBuilder: PlainMentionBuilder(), rendersEmoticonsAsImages: false),
                                                                style: .typeBolded,
                                                                ownUserID: userID, // AGENT-PLATFORM (1.0.4)
                                                                templateTitle: readerLanguageTemplateTitle), // AGENT-PLATFORM
                               shouldPrefixSenderName: false)
    }
    
    // periphery:ignore - might be useful to have
    static func threadListEventStringBuilder(userID: String) -> Self {
        RoomEventStringBuilder(stateEventStringBuilder: .init(userID: userID),
                               messageEventStringBuilder: .init(attributedStringBuilder: AttributedStringBuilder(cacheKey: "threadList", mentionBuilder: PlainMentionBuilder(), rendersEmoticonsAsImages: false),
                                                                style: .plain,
                                                                ownUserID: userID, // AGENT-PLATFORM (1.0.4)
                                                                templateTitle: readerLanguageTemplateTitle), // AGENT-PLATFORM
                               shouldPrefixSenderName: false)
    }
    
    /// AGENT-PLATFORM: the app's previews title a template's post as its card does.
    static let readerLanguageTemplateTitle: @Sendable (String) -> String? = { SpiralAppTemplateTitles.standard.title(forAppID: $0) }
}

// MARK: - AGENT-PLATFORM (1.0.4, SDK spiral.14; spiral.23)

/// The room list's last line and the time it is shown under (ms).
nonisolated struct LatestEventLine {
    let text: AttributedString?
    let timestamp: UInt64
}

nonisolated extension RoomEventStringBuilder {
    /// The room list's last line for the room's latest event, `content` at `timestamp`. When it is an agent's
    /// `com.spiral.tools` state event, the line is the row the timeline draws for it, worded by the timeline's own
    /// formatter: complete, naming its actor, so no sender prefix, in group rooms too. Rust reads that row with the
    /// event it was decided for in one read (`latestToolsRow`: `Room.spiralLatestToolsRowWithEvent()`). The row names
    /// no agent of its own: its actor is `sender`, `latestEvent()`'s. So the row is drawn only for that same event,
    /// known by its time and its sender together (`LatestEventValue.remote` has no id; spiral.25): two tools changes
    /// in one millisecond by different agents never draw one's row under the other's name. A row under another time
    /// or sender is another event; the line stays `content`'s until the next room list diff brings it. Without a row,
    /// `content` reads as any other event, under its own time.
    func buildLatestEventLine(for content: TimelineItemContent,
                              sender: TimelineItemSender,
                              isOutgoing: Bool,
                              timestamp: UInt64,
                              latestToolsRow: () -> SpiralLatestEventToolsRow?) -> LatestEventLine {
        if case .state(_, .custom(let eventType)) = content,
           eventType == SpiralToolsTimeline.stateEventType,
           let latest = latestToolsRow(),
           latest.timestamp == timestamp,
           latest.sender == sender.id,
           let row = latest.row {
            return LatestEventLine(text: AttributedString(stateEventStringBuilder.buildSpiralToolsRowString(row, sender: sender)),
                                   timestamp: timestamp)
        }
        return LatestEventLine(text: buildAttributedString(for: content, sender: sender, isOutgoing: isOutgoing), timestamp: timestamp)
    }
}

// MARK: - AGENT-PLATFORM (1.0.4, Q1)

nonisolated extension RoomEventStringBuilder {
    /// The room list's last line when the room's latest event is an Interactive Post's move: Rust's line for the
    /// reader (`Room.spiralLatestMoveLine`), drawn here. Nil for any other latest event, and for a move Rust has no
    /// line for: no Swift fallback.
    func buildLatestMoveAttributedString(for content: TimelineItemContent,
                                         moveLine: () async -> SpiralMoveLine?) async -> AttributedString? {
        guard case .msgLike(let messageLike) = content,
              case .other(let eventType) = messageLike.kind,
              eventType.description == SpiralAppPostSession.actionEventType,
              let move = await moveLine() else {
            return nil
        }
        return buildMoveAttributedString(move)
    }

    /// A move's line as the room list draws a message: Rust names the mover in every room, DMs included
    /// (spiral.21, operator 2026-12-08), and the mover is drawn as a message's sender is — «You» for the
    /// reader's own, else the name, bold, then «: ». Rust has already isolated and disambiguated the name.
    /// No mover (an event with no sender to name): the line alone.
    func buildMoveAttributedString(_ move: SpiralMoveLine) -> AttributedString {
        let line = AttributedString(move.line.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let sender = move.sender else { return line }
        var name = AttributedString((sender.isOwn ? L10n.commonYou : sender.displayName) + ":")
        name.bold()
        return name + " " + line
    }
}
