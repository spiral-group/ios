//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK

/// A chat as the app shows it now: as much of its room list entry as a call's row draws.
struct CallChatLook: Equatable {
    /// The title of a chat nobody else is in any more; nil for any other.
    let emptyTitle: String?
    let avatar: RoomAvatar
    let avatarURL: URL?
    let heroes: [UserProfile]
    
    func hero(_ userID: String) -> UserProfile? {
        heroes.first { $0.id == userID && $0.displayName?.isBlank == false }
    }
}

/// Somebody whose picture a row draws, or who rang a group, and whom the room list doesn't know: read once from their
/// membership of the chat.
struct CallPerson: Hashable {
    let roomID: String
    let userID: String
    
    /// What the chat says of them; either may be nil, and that is an answer too.
    struct Profile: Equatable {
        var name: String?
        var avatarURL: URL?
    }
}

/// Draws Rust's rows with the app's pictures and words; their names are Rust's, so that what is searched is what is seen. It
/// leaves out nothing and orders nothing.
///
/// A list may have two hundred rows and changes often, so a row that is the same as before is drawn once.
struct CallsScreenRowFactory {
    private struct Source: Equatable {
        let row: CallHistoryRow
        let look: CallChatLook?
        let profiles: [CallPerson.Profile?]
    }
    
    /// What «Yesterday» counts from.
    let today: () -> Date
    
    private var drawn = [String: (source: Source, row: CallsScreenRow)]()
    
    /// Read from the chats' memberships.
    var profiles = [CallPerson: CallPerson.Profile]()
    
    init(today: @escaping () -> Date = { .now }) {
        self.today = today
    }
    
    /// The rows, and whoever they name that nobody has read yet.
    mutating func rows(for rows: [CallHistoryRow], looks: [String: CallChatLook]) -> (rows: [CallsScreenRow], unknown: Set<CallPerson>) {
        var unknown = Set<CallPerson>()
        var next = [String: (source: Source, row: CallsScreenRow)](minimumCapacity: rows.count)
        let result = rows.map { row in
            let look = looks[row.roomID]
            let people = Self.people(in: row, look: look)
            unknown.formUnion(people.filter { profiles[$0] == nil })
            let source = Source(row: row, look: look, profiles: people.map { profiles[$0] })
            let drawnRow = if let known = drawn[row.id], known.source == source {
                known.row
            } else {
                draw(row, look: look)
            }
            next[row.id] = (source, drawnRow)
            return drawnRow
        }
        drawn = next
        return (result, unknown)
    }
    
    /// The day, the time zone or the language changed.
    mutating func forgetDrawnRows() {
        drawn.removeAll()
    }
    
    /// The account is gone.
    mutating func forgetEverything() {
        drawn.removeAll()
        profiles.removeAll()
    }
    
    // MARK: - Private
    
    /// Whom the row names and the room list doesn't: a direct chat's other side, as after they left, and in a group whoever
    /// rings it with nobody there yet.
    private static func people(in row: CallHistoryRow, look: CallChatLook?) -> [CallPerson] {
        var userIDs = [row.peerUserID].compactMap(\.self)
        if row.peerUserID == nil, row.isRungByCallerAlone { userIDs.append(row.callerUserID) }
        return userIDs.filter { look?.hero($0) == nil }.map { CallPerson(roomID: row.roomID, userID: $0) }
    }
    
    private func name(of userID: String, in row: CallHistoryRow, look: CallChatLook?) -> String? {
        look?.hero(userID)?.displayName ?? profiles[CallPerson(roomID: row.roomID, userID: userID)]?.name
    }
    
    private func draw(_ row: CallHistoryRow, look: CallChatLook?) -> CallsScreenRow {
        let name = row.peerUserID == nil ? look?.emptyTitle ?? row.name : row.name ?? row.peerUserID
        let callerName = row.peerUserID == nil ? self.name(of: row.callerUserID, in: row, look: look) ?? row.callerUserID : name ?? row.callerUserID
        
        return CallsScreenRow(id: row.id,
                              callIDs: row.callIDs,
                              roomID: row.roomID,
                              name: name,
                              avatar: avatar(for: row, name: name, look: look),
                              line: RoomListCallLine(historyCall: row.call, callerName: callerName),
                              time: row.rangAt.formattedForCalls(now: today()),
                              spokenTime: row.rangAt.formattedMinimal(now: today()),
                              isMissed: row.call.isMissed,
                              isOutgoing: row.call.isStartedByOwnUser,
                              isVoiceCall: row.call.kind == .voice,
                              tap: row.tap,
                              canDelete: row.canDelete,
                              spokenDetails: row.call.spokenDetails(callerName: callerName))
    }
    
    /// The chat's own, as in Chats. A direct chat the room list doesn't know the person of still shows that person.
    private func avatar(for row: CallHistoryRow, name: String?, look: CallChatLook?) -> RoomAvatar {
        guard let peerUserID = row.peerUserID, look?.hero(peerUserID) == nil else {
            return look?.avatar ?? .room(id: row.roomID, name: name, avatarURL: nil)
        }
        return if let avatarURL = look?.avatarURL {
            .direct(id: row.roomID, name: name, avatarURL: avatarURL)
        } else {
            .heroes([UserProfile(userID: peerUserID, displayName: name, avatarURL: profiles[CallPerson(roomID: row.roomID, userID: peerUserID)]?.avatarURL)])
        }
    }
}

extension CallChatLook {
    init(_ summary: RoomSummary) {
        self.init(emptyTitle: summary.emptyTitle,
                  avatar: summary.avatar, avatarURL: summary.avatarURL, heroes: summary.heroes)
    }
}

// MARK: - The words

private extension CallHistoryRow {
    var isRungByCallerAlone: Bool {
        if case .running(_, let isGroup, let callerAlone, _, _) = call.outcome { callerAlone && !isGroup && call.direction == .incoming } else { false }
    }
}

nonisolated extension RoomListCallLine {
    /// The room list's words, but for a ring that still goes: the row's title has the caller already, so it is «Incoming call»
    /// and not «Olena started a call» (`call-history-app-guide.md`, the words).
    init(historyCall call: SpiralCall, callerName: String) {
        var call = call
        if call.outcome == .ringing { call.outcome = .answered(lengthSecs: nil) }
        let line = Self(call: call, senderName: callerName)
        self.init(words: call.hasLength ? line.words.keepingTheLengthWhole : line.words, symbol: line.symbol, tone: line.tone, isRunning: line.isRunning)
    }
}

private nonisolated extension SpiralCall {
    /// The person rang, whatever came of it. Of a group call, and of one that only «ended», the words don't say who did, so
    /// nothing else does either; Android has the same.
    var isStartedByOwnUser: Bool {
        guard direction == .outgoing else { return false }
        return switch outcome {
        case .group, .groupDeclined, .ended: false
        case .running(_, let isGroup, _, _, _): !isGroup
        case .ringing, .answered, .cancelled, .declined, .missed: true
        }
    }
    
    var hasLength: Bool {
        switch outcome {
        case .answered(let lengthSecs), .group(let lengthSecs, _): lengthSecs != nil
        default: false
        }
    }
}

private nonisolated extension String {
    /// «Outgoing call · 1h 5m» breaks before «1h» at the most: neither the length nor its dot is parted from what it belongs to.
    var keepingTheLengthWhole: String {
        guard let separator = range(of: String.listSeparator, options: .backwards) else { return self }
        let mark = self[separator]
        let dot = mark.hasPrefix(" ") ? "\u{00A0}" + mark.dropFirst() : String(mark) // Arabic's «، » has no space before it.
        return String(self[..<separator.lowerBound]) + dot + self[separator.upperBound...].replacingOccurrences(of: " ", with: "\u{00A0}")
    }
}

// MARK: - The day

nonisolated extension Date {
    /// The time of a call today, the short weekday of the last six days, yesterday's too, and the date in figures before,
    /// with its year once that is over a year ago: narrow beside ⓘ, and only here. The room list keeps its longer words.
    func formattedForCalls(now: Date, locale: Locale = .current) -> String {
        let calendar = Calendar.current
        let date = Date.FormatStyle(locale: locale)
        if calendar.isDate(self, inSameDayAs: now) {
            return formatted(date.hour().minute())
        }
        if let sixDaysAgo = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), sixDaysAgo <= self {
            return formatted(date.weekday(.abbreviated))
        }
        let figures = date.day(.twoDigits).month(.twoDigits)
        if let oneYearAgo = calendar.date(byAdding: .year, value: -1, to: now), oneYearAgo <= self {
            return formatted(figures)
        }
        return formatted(figures.year(.twoDigits))
    }
}

private extension SpiralCall {
    /// The words, voice or video, and the length with its units written out.
    func spokenDetails(callerName: String) -> [String] {
        var withoutLength = self
        var length: UInt64?
        switch outcome {
        case .answered(let lengthSecs):
            length = lengthSecs
            withoutLength.outcome = .answered(lengthSecs: nil)
        case .group(let lengthSecs, let ownJoined):
            length = lengthSecs
            withoutLength.outcome = .group(lengthSecs: nil, ownJoined: ownJoined)
        default:
            break
        }
        let words = RoomListCallLine(historyCall: withoutLength, callerName: callerName).words
        let outgoing = UntranslatedL10n.screenNativeCallTileOutgoing
        return [words,
                // What the arrow shows where the words are of what came of it: a call cancelled, or declined.
                isStartedByOwnUser && words != outgoing ? outgoing : nil,
                kind == .voice ? L10n.actionVoiceCall : L10n.actionVideoCall,
                length.map { CallNotificationRoomTimelineItem.spokenLengthInLists(TimeInterval($0)) }].compactMap(\.self)
    }
}
