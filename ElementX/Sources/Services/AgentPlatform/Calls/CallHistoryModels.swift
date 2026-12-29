//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, the Calls tab): Rust's call history in the app's own types. Which calls there are, how they are
// grouped, what is missed, what a tap does and what may be deleted is Rust's (`SpiralCallHistory`); nothing is added here.
//
// Who called whom is private: no type here prints its content, and nobody logs one.
//

import Foundation
import MatrixRustSDK

nonisolated enum CallHistoryFilter: Hashable {
    case all
    case missed
    
    var rustValue: SpiralCallFilter {
        switch self {
        case .all: .all
        case .missed: .missed
        }
    }
}

/// How much of the account's history a list is made from. Only `complete` lets the app say that there are no calls.
nonisolated enum CallHistoryCoverage: Equatable {
    /// This device's own history is still being read.
    case loading
    /// Older calls are being asked of the server: «Loading older calls…» is true now, and only now.
    case filling
    /// There are older calls, and nothing is loading until the person scrolls to the end again.
    case resting
    case waitingForNetwork
    case complete
    
    init(_ coverage: SpiralCallCoverage) {
        self = switch coverage {
        case .loading: .loading
        case .filling: .filling
        case .resting: .resting
        case .waitingForNetwork: .waitingForNetwork
        case .complete: .complete
        }
    }
}

/// A list as it is now, whole.
nonisolated struct CallHistoryState: Equatable {
    /// What Rust left these rows by. The filter just chosen may still be on its way.
    let filter: CallHistoryFilter
    /// The letters these rows answer; empty for the filter's own list.
    let query: String
    let rows: [CallHistoryRow]
    let hasMore: Bool
    let coverage: CallHistoryCoverage
    /// How many calls rang whose keys haven't come: with any, an empty list isn't «no calls».
    let unreadCalls: Int
}

nonisolated extension CallHistoryState {
    init(_ state: SpiralCallHistoryState, filter: CallHistoryFilter) {
        self.init(filter: filter,
                  query: state.query,
                  rows: state.rows.compactMap(CallHistoryRow.init),
                  hasMore: state.hasMore,
                  coverage: .init(state.coverage),
                  unreadCalls: Int(state.unreadCalls))
    }
}

/// A call, or neighbouring calls of one chat, all missed or all not.
nonisolated struct CallHistoryRow: Identifiable, Equatable {
    enum Tap: Equatable {
        case callBack(isVoiceCall: Bool)
        case openChat
    }
    
    /// Rust's for the row: it stays when a newer call joins it.
    let id: String
    /// Whom or what the row names, which is what a search looks in; nil when nothing is known.
    let name: String?
    /// The calls of the row as it is drawn, the newest first and never none: what deleting it deletes.
    let callIDs: [String]
    let roomID: String
    /// The direct chat's other side, a person or an assistant; nil in a group and in a chat with oneself.
    let peerUserID: String?
    let callerUserID: String
    /// What the row says: its newest call.
    let call: SpiralCall
    let rangAt: Date
    let tap: Tap
    let canDelete: Bool
}

nonisolated extension CallHistoryRow {
    init?(_ row: SpiralCallRow) {
        // Never empty, by Rust's word.
        guard let newest = row.calls.first else { return nil }
        let tap: Tap = switch row.tap {
        case .callBack(let kind): .callBack(isVoiceCall: kind == .voice)
        case .openChat: .openChat
        }
        self.init(id: row.rowId,
                  name: row.name,
                  callIDs: row.calls.map(\.callId),
                  roomID: newest.roomId,
                  peerUserID: newest.isDm ? newest.peerUserId : nil,
                  callerUserID: newest.callerUserId,
                  call: newest.call,
                  rangAt: Date(timeIntervalSince1970: TimeInterval(newest.rangTsMillis) / 1000),
                  tap: tap,
                  canDelete: row.canDelete)
    }
}

nonisolated extension CallHistoryState: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "CallHistoryState(\(rows.count) rows, \(coverage))"
    }
    
    var debugDescription: String {
        description
    }
}

nonisolated extension CallHistoryRow: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "CallHistoryRow(\(callIDs.count))"
    }
    
    var debugDescription: String {
        description
    }
}
