//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

/// A row's call button rings somebody's phone, so a tap counts only when the rows stood still under the finger, and once: the
/// rule of the calls' rows beside it (`CallTapGuard`), with its times.
struct ContactTapGuard {
    private var rows = [String]()
    private var movedAt: ContinuousClock.Instant?
    private var calledAt: ContinuousClock.Instant?
    
    /// What stands where from now on, from the top: a card and a heading move the rows as a person does.
    mutating func setRows(_ rows: [String], at now: ContinuousClock.Instant) {
        guard rows != self.rows else { return }
        // Rows that come under the others move nothing; the first ones take the placeholders' places.
        if self.rows.isEmpty || !rows.starts(with: self.rows) { movedAt = now }
        self.rows = rows
    }
    
    /// Whether the tap calls; asked once a tap.
    mutating func allowsCall(byFinger: Bool, at now: ContinuousClock.Instant) -> Bool {
        if let calledAt, now - calledAt < CallTapGuard.secondTap { return false }
        if byFinger, let movedAt, now - movedAt < CallTapGuard.movedRows { return false }
        calledAt = now
        return true
    }
}
