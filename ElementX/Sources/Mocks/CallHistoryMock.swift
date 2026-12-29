//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, the Calls tab): a call history of Rust's shape, for previews and tests.
//

import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks

extension SpiralCallHistorySDKMock {
    struct Configuration {
        var all = SpiralCallHistoryState.mock()
        var missed = SpiralCallHistoryState.mock()
        var unseenMissed: UInt32 = 0
        /// Whether a list hears of its calls at once, as it does when the device has them.
        var answers = true
    }
    
    convenience init(_ configuration: Configuration) {
        self.init()
        subscribeFilterListenerClosure = { filter, listener in
            let list = filter == .all ? configuration.all : configuration.missed
            if configuration.answers { listener.onUpdate(state: list) }
            let subscription = SpiralCallHistorySubscriptionSDKMock()
            subscription.setQueryQueryClosure = { @Sendable query in // Not on the main thread, as the app asks.
                if configuration.answers { listener.onUpdate(state: list.searched(for: query)) }
            }
            return subscription
        }
        subscribeToUnseenMissedListenerClosure = { listener in
            listener.onUpdate(unseen: configuration.unseenMissed)
            return TaskHandleSDKMock()
        }
    }
}

nonisolated extension SpiralCallHistoryState {
    static func mock(rows: [SpiralCallRow] = [],
                     hasMore: Bool = false,
                     coverage: SpiralCallCoverage = .complete(sinceTsMillis: 0),
                     unreadCalls: UInt32 = 0,
                     query: String = "") -> SpiralCallHistoryState {
        .init(rows: rows, hasMore: hasMore, coverage: coverage, unreadCalls: unreadCalls, query: query)
    }
    
    /// As Rust answers: by the row's name, or in a direct chat by the person's handle.
    func searched(for query: String) -> SpiralCallHistoryState {
        var state = self
        state.query = query
        state.rows = rows.filter { spiralNameAnswers(query: query, names: [$0.name, $0.calls.first?.peerUserId].compactMap(\.self)) }
        return state
    }
}

nonisolated extension SpiralCallRow {
    /// A row of `count` calls: `id` is its oldest, as Rust has it.
    static func mock(_ id: String,
                     name: String? = "Olena Koval",
                     roomID: String = "!olena",
                     outcome: SpiralCallOutcome = .missed,
                     kind: SpiralCallKind = .voice,
                     isOutgoing: Bool = false,
                     isMissed: Bool = false,
                     peerUserID: String? = "@olena:spiral.md",
                     callerUserID: String? = nil,
                     isDM: Bool = true,
                     count: Int = 1,
                     rangAt: Date = .mock,
                     tap: SpiralCallTap? = nil,
                     canDelete: Bool = true) -> SpiralCallRow {
        let call = SpiralCall(outcome: outcome, kind: kind, direction: isOutgoing ? .outgoing : .incoming, isMissed: isMissed, ringsUntilTsMillis: nil)
        let calls = (0..<count).map { index in
            SpiralCallRecord(callId: index == count - 1 ? id : "\(id)-newer-\(index)",
                             roomId: roomID,
                             rangTsMillis: UInt64(rangAt.timeIntervalSince1970 * 1000) - UInt64(index) * 60000,
                             call: call,
                             callerUserId: isOutgoing ? "@me:spiral.md" : callerUserID ?? peerUserID ?? "@olena:spiral.md",
                             isDm: isDM,
                             peerUserId: isDM ? peerUserID : nil,
                             isAssistantCall: false,
                             participantUserIds: [],
                             assistantUserIds: [])
        }
        return .init(rowId: id, name: name, calls: calls, tap: tap ?? (isDM ? .callBack(kind: kind) : .openChat), canDelete: canDelete)
    }
}

/// The board's calls (`calls-tab-1.0.5-calls.png`) with their chats, on the day of `Date.mock`. No name begins with I or T:
/// the accessibility audit misreads so thin a letter on an avatar's gradient, which measures 3.2:1 and up.
enum CallHistoryFixture {
    static let rooms: [RoomSummary] = [
        .mock(id: "!team", name: "Design team"),
        person("maria", "Maria Bondar"),
        person("kateryna", "Kateryna Moroz"),
        person("olena", "Olena Koval"),
        person("oleh", "Oleh Melnyk"),
        person("maksym", "Maksym Hnatiuk"),
        person("anastasiia", "Anastasiia-Oleksandra Hrytsenko"),
        person("sofia", "Sofia Hrytsenko"),
        .mock(id: "!lviv", name: "Summer in Lviv"),
        person("assistant-olena", "Olena Koval · assistant")
    ]
    
    static let rows: [SpiralCallRow] = [
        .mock("1", name: "Design team", roomID: "!team", outcome: .running(startedTsMillis: nil, isGroup: true, callerAlone: false, ownInCall: false, canJoin: true),
              isDM: false, rangAt: ago(minutes: 11), canDelete: false),
        call("2", with: "maria", .missed, isMissed: true, count: 2, ago(minutes: 29)),
        call("3", with: "kateryna", .missed, kind: .video, isMissed: true, ago(minutes: 46)),
        call("4", with: "olena", .answered(lengthSecs: 250), kind: .video, isOutgoing: true, ago(minutes: 61)),
        call("5", with: "oleh", .answered(lengthSecs: 89), ago(days: 1)),
        call("6", with: "anastasiia", .missed, isMissed: true, count: 12, ago(days: 1)),
        call("7", with: "maksym", .declined(byMe: true), ago(days: 3)),
        call("8", with: "sofia", .cancelled, isOutgoing: true, ago(days: 3)),
        .mock("9", name: "Summer in Lviv", roomID: "!lviv", outcome: .group(lengthSecs: 1503, ownJoined: true), kind: .video, isDM: false, rangAt: ago(days: 4)),
        call("10", with: "assistant-olena", .answered(lengthSecs: 725), isOutgoing: true, ago(days: 5)),
        .mock("11", name: "Design team", roomID: "!team", outcome: .group(lengthSecs: 610, ownJoined: false), isMissed: true, isDM: false, rangAt: ago(days: 12))
    ]
    
    static let missedRows = rows.filter { $0.calls[0].call.isMissed }
    
    /// Olena rings now, and nobody has answered yet.
    static let ringingRow = SpiralCallRow.mock("0", outcome: .ringing, rangAt: .mock, tap: .openChat, canDelete: false)
    
    private static func person(_ name: String, _ displayName: String) -> RoomSummary {
        .mock(id: "!\(name)", name: displayName, isDirect: true, heroes: [.init(userID: "@\(name):spiral.md", displayName: displayName)])
    }
    
    private static func call(_ id: String, with name: String, _ outcome: SpiralCallOutcome, kind: SpiralCallKind = .voice, isOutgoing: Bool = false,
                             isMissed: Bool = false, count: Int = 1, _ rangAt: Date) -> SpiralCallRow {
        .mock(id, name: rooms.first { $0.id == "!\(name)" }?.name, roomID: "!\(name)", outcome: outcome, kind: kind, isOutgoing: isOutgoing, isMissed: isMissed, peerUserID: "@\(name):spiral.md", count: count, rangAt: rangAt)
    }
    
    private static func ago(days: Int = 0, minutes: Int = 0) -> Date {
        Date.mock.addingTimeInterval(-Double(days) * 86400 - Double(minutes) * 60)
    }
}
