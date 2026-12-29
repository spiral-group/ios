//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK
import Synchronization // AGENT-PLATFORM (1.0.5)

nonisolated struct CallNotificationRoomTimelineItem: RoomTimelineItemProtocol, Equatable {
    let id: TimelineItemIdentifier
    let timestamp: Date
    let sender: TimelineItemSender
    let isDM: Bool
    let isVoiceCall: Bool
    
    /// Represents the state of the call notification - either tombstoned (ended) or active (ongoing)
    enum CallState: Equatable {
        /// A tombstoned/ended call notification
        case tombstoned(outcome: TombstonedOutcome)
        /// An active/ongoing call notification
        case active(activeMembers: [String],
                    callStartTimestamp: Date?,
                    isGroup: Bool, // AGENT-PLATFORM (1.0.5): Rust's, as is whether the caller is alone in it.
                    isCallerAlone: Bool,
                    // AGENT-PLATFORM (1.0.5, SDK spiral.5): Rust's `can_join`: somebody other than the own user is in it.
                    // Join shows when there is, and this device isn't in the call (the app's one fact).
                    canJoin: Bool)
    }

    // AGENT-PLATFORM (Brief 0063 G11/G12; decisions 171/172; 1.0.5): how an
    // ended call resolved, as Rust decided it (`SpiralCallOutcome`).
    // Missed and cancelled are DM rings only; a group call has no direction. Whether the call counts as missed is
    // `isMissed`, for a group's ring too.
    enum TombstonedOutcome: Equatable {
        /// DM: an MSC4310 decline references the ring.
        case declined(byMe: Bool)
        /// Group: someone declined a call nobody else joined; it reads as ended.
        case groupDeclined(byMe: Bool)
        /// Someone else's ring that still goes while the room doesn't have its call yet, in a group too: neither a
        /// running call nor a missed one. A read after `ringsUntil` says which.
        case ringing
        /// DM: someone else's ring nobody answered.
        case missed
        /// DM: my own ring that nobody answered, timed out or cancelled.
        case cancelled
        /// DM: the call was answered and has ended; `duration` from the
        /// answer to the end, when both are known.
        case answered(duration: TimeInterval?)
        /// Group: someone other than the starter joined; `duration` from
        /// that first join to the end, when both are known.
        case groupCall(duration: TimeInterval?, ownUserJoined: Bool)
        /// Not enough data to classify (a non-ring DM notification, a group
        /// call nobody else joined) — the plain "Call ended" tile.
        case unclassified
    }

    let callState: CallState
    /// G12 — whether WE rang: incoming and outgoing ended tiles differ.
    var isOutgoing = false
    /// AGENT-PLATFORM (1.0.5, SDK spiral.10): Rust's `is_missed`: a ring I neither joined nor declined, in a group too.
    /// Not while it still rings.
    var isMissed = false
    /// AGENT-PLATFORM (1.0.5): when Rust's answer turns with no event, a ring stopping; the timeline reads the
    /// tile again then (`TimelineController`).
    var ringsUntil: Date?

    var properties = RoomTimelineItemProperties()
}

// AGENT-PLATFORM (1.0.5): the tile draws Rust's answer (`spiralCallOfContent`), the room list's row
// (`Room.spiralLatestCall`) too; neither has a rule of its own.
nonisolated extension CallNotificationRoomTimelineItem.CallState {
    init(_ call: SpiralCall, activeMembers: [String]) {
        self = switch call.outcome {
        case .running(let startedTsMillis, let isGroup, let callerAlone, _, let canJoin):
            // A person on two devices is listed twice; the tile shows and counts people, as Rust does.
            .active(activeMembers: Self.people(activeMembers),
                    callStartTimestamp: startedTsMillis.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) },
                    isGroup: isGroup,
                    isCallerAlone: callerAlone,
                    canJoin: canJoin)
        case .ringing: .tombstoned(outcome: .ringing)
        case .declined(let byMe): .tombstoned(outcome: .declined(byMe: byMe))
        case .groupDeclined(let byMe): .tombstoned(outcome: .groupDeclined(byMe: byMe))
        case .missed: .tombstoned(outcome: .missed)
        case .cancelled: .tombstoned(outcome: .cancelled)
        case .answered(let lengthSecs): .tombstoned(outcome: .answered(duration: lengthSecs.map { TimeInterval($0) }))
        case .group(let lengthSecs, let ownJoined): .tombstoned(outcome: .groupCall(duration: lengthSecs.map { TimeInterval($0) }, ownUserJoined: ownJoined))
        case .ended: .tombstoned(outcome: .unclassified)
        }
    }

    private static func people(_ members: [String]) -> [String] {
        var seen = Set<String>()
        return members.filter { seen.insert($0).inserted }
    }
}

// AGENT-PLATFORM (calls-in-app walk F7; decisions 171/172): an ended tile's
// words live on the model so fixtures can check them. A tombstoned call has
// ended, so the fallback reads "Call ended"; upstream's "Call started" read as
// a call still running after everyone had left.
nonisolated extension CallNotificationRoomTimelineItem {
    func tombstoneTitle(for outcome: TombstonedOutcome) -> String {
        Self.tombstoneTitle(for: outcome, isOutgoing: isOutgoing, isMissed: isMissed, senderName: sender.displayName ?? sender.id)
    }

    /// The call-back affordance: a missed DM tile IS the redial button. A group's isn't: a tap would ring everyone.
    var callsBackOnTap: Bool {
        callState == .tombstoned(outcome: .missed)
    }

    static func tombstoneTitle(for outcome: TombstonedOutcome, isOutgoing: Bool, isMissed: Bool, senderName: String) -> String {
        switch outcome {
        // Rust's `.missed` is a DM's alone: any other outcome that counts as missed is a group's (operator 2026-12-22).
        case _ where isMissed && outcome != .missed:
            UntranslatedL10n.screenNativeCallTileMissedGroup
        case .declined(let byMe):
            byMe ? L10n.commonCallYouDeclined : L10n.commonCallDeclined
        case .ringing:
            L10n.commonUserStartedACall(senderName)
        case .missed:
            UntranslatedL10n.screenNativeCallTileMissed
        case .cancelled:
            UntranslatedL10n.screenNativeCallTileCancelled
        case .answered:
            isOutgoing
                ? UntranslatedL10n.screenNativeCallTileOutgoing
                : UntranslatedL10n.screenNativeCallTileIncoming
        case .groupCall:
            UntranslatedL10n.screenNativeCallTileGroup
        case .groupDeclined, .unclassified:
            UntranslatedL10n.screenNativeCallTileEnded
        }
    }

    /// A running call's title: the call, not the room. One's own ring that nobody joined yet reads as an outgoing
    /// call, not as one's own name.
    static func activeTitle(isGroup: Bool, isCallerAlone: Bool, isOutgoing: Bool, senderName: String) -> String {
        if isGroup {
            L10n.commonGroupCallInProgress
        } else if isCallerAlone {
            isOutgoing ? UntranslatedL10n.screenNativeCallTileOutgoing : L10n.commonUserStartedACall(senderName)
        } else {
            L10n.commonCallInProgress
        }
    }

    func tombstoneSubtitle(for outcome: TombstonedOutcome) -> String? {
        switch outcome {
        case .missed:
            return UntranslatedL10n.screenNativeCallTileCallBack
        case .answered(let duration):
            return duration.flatMap(Self.formattedLength)
        case .groupCall(let duration, let ownUserJoined):
            let parts = [duration.flatMap(Self.formattedLength),
                         ownUserJoined ? nil : UntranslatedL10n.screenNativeCallTileNotJoined].compactMap(\.self)
            return parts.isEmpty ? nil : parts.joined(separator: .listSeparator)
        case .ringing, .declined, .groupDeclined, .cancelled, .unclassified:
            return nil
        }
    }

    static func formattedLength(_ duration: TimeInterval) -> String? {
        lengthFormatter.withLock { $0.string(from: duration) }
    }

    /// A length as the lists of calls and of chats say it: from a minute on, the whole minutes that passed (operator 2026-12-23).
    /// The tile keeps its seconds.
    static func lengthInLists(_ duration: TimeInterval) -> TimeInterval {
        duration < 60 ? duration : (duration / 60).rounded(.down) * 60
    }

    /// In the language's short words, but for English, as on Android: the tile's hour is «г» in Ukrainian, a gram, and a minute alone
    /// is «4 m», metres, in Swedish.
    static func formattedLengthInLists(_ duration: TimeInterval, locale: Locale = .current) -> String {
        let width: Duration.UnitsFormatStyle.UnitWidth = locale.language.languageCode == .english ? .narrow : .condensedAbbreviated
        return Duration.seconds(lengthInLists(duration)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: width).locale(locale))
    }

    /// The same length as VoiceOver says it, its units in full words: «4 minutes», «1 година і 5 хвилин».
    static func spokenLengthInLists(_ duration: TimeInterval, locale: Locale = .current) -> String {
        Duration.seconds(lengthInLists(duration)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(locale))
    }

    /// Kept: a formatter is slow to make, and the Calls tab's list has a thousand rows. Rows are made off the main actor too.
    private static let lengthFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        return Mutex(formatter)
    }()
}
