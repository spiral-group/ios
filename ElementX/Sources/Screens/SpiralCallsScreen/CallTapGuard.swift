//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

/// A tap on a row rings somebody's phone at once, so it counts only on a row that stood still under the finger, and once.
/// Rows that come under the others move nothing. Android's has the same times.
struct CallTapGuard {
    /// A second tap within it is the same one.
    static let secondTap = Duration.seconds(1)
    /// A finger on its way to a row that isn't there any more lands within it.
    static let movedRows = Duration.milliseconds(500)
    
    private var rows = [(id: String, newestCallID: String?, tap: CallHistoryRow.Tap)]()
    private var movedAt: ContinuousClock.Instant?
    private var calledAt: ContinuousClock.Instant?
    
    /// The rows as they are drawn from now on.
    mutating func setRows(_ rows: [CallsScreenRow], at now: ContinuousClock.Instant) {
        let next = rows.map { (id: $0.id, newestCallID: $0.callIDs.first, tap: $0.tap) }
        // A new call that joins a row changes its first call, an older one just read its ID; either way it is the row it was,
        // while a tap on it does the same: a ring to look at that became a missed call to return isn't. Nor are the first
        // rows, which take the placeholders' places.
        let stoodStill = !self.rows.isEmpty && self.rows.count <= next.count
            && zip(self.rows, next).allSatisfy { ($0.id == $1.id || $0.newestCallID == $1.newestCallID) && $0.tap == $1.tap }
        if !stoodStill { movedAt = now }
        self.rows = next
    }
    
    /// Something above the rows came or went.
    mutating func rowsMoved(at now: ContinuousClock.Instant) {
        movedAt = now
    }
    
    /// Whether the tap calls; asked once a tap.
    mutating func allowsCall(byFinger: Bool, at now: ContinuousClock.Instant) -> Bool {
        if let calledAt, now - calledAt < Self.secondTap { return false }
        if byFinger, let movedAt, now - movedAt < Self.movedRows { return false }
        calledAt = now
        return true
    }
}
