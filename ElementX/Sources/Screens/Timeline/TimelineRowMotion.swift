//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SwiftUI

/// AGENT-PLATFORM (Brief 0083, question 359): whether a row changing just now goes there smoothly. A row touched folds out or
/// takes a reaction, and the rows beside a new one regroup as it slides in. Anything else comes from the network, a quote loading
/// or someone's reaction, and moves nothing but what it must, at once.
final class TimelineRowMotion {
    private static let afterTouch: Duration = .seconds(1)
    private static let afterArrival: Duration = .milliseconds(400)
    
    private var deadline: ContinuousClock.Instant?
    
    var isAnimated: Bool {
        deadline.map { .now < $0 } ?? false
    }
    
    var animation: Animation? {
        isAnimated ? .elementDefault : nil
    }
    
    func noteTouch() {
        deadline = .now + Self.afterTouch
    }
    
    func noteArrival() {
        deadline = max(deadline ?? .now, .now + Self.afterArrival)
    }
    
    /// A drag starts with a touch, but it isn't one on a row.
    func noteDrag() {
        deadline = nil
    }
}

/// AGENT-PLATFORM (1.0.4): the day the timeline's day separators are named against («Today», «Yesterday»). A separator drawn
/// before midnight kept saying «Today» after it, beside the new day's own «Today»: rows are only drawn again when they
/// change. Observable by itself, so a new day redraws the separators and leaves the other rows alone.
@Observable
final class TimelineToday {
    private(set) var date: Date
    /// The day `date` named and the time zone it was named in: a day is a day of a place.
    @ObservationIgnored private var day: DateComponents
    @ObservationIgnored private var timeZone: TimeZone

    init(date: Date = .now, calendar: Calendar = .current) {
        self.date = date
        day = calendar.dateComponents([.era, .year, .month, .day], from: date)
        timeZone = calendar.timeZone
    }

    /// Moves on to `now` when it is another day, or the same moment in another time zone: a separator named in Kyiv after
    /// its midnight is named again in London, where it may still be yesterday. The same day in the same place changes
    /// nothing, so nothing is drawn again.
    func moveOn(to now: Date = .now, calendar: Calendar = .current) {
        let nowDay = calendar.dateComponents([.era, .year, .month, .day], from: now)
        guard nowDay != day || calendar.timeZone != timeZone else { return }
        day = nowDay
        timeZone = calendar.timeZone
        date = now
    }
}

extension EnvironmentValues {
    @Entry var timelineRowMotion = TimelineRowMotion()
    /// AGENT-PLATFORM (1.0.4): `nil` outside a room's timeline, where a separator is named against the moment it's drawn.
    @Entry var timelineToday: TimelineToday?
}
