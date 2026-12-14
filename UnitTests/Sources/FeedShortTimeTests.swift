//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (1.0.3). A post the server stamped a moment ahead of the
// phone's clock read «in 0 s» right after it was published (Stage-B, 2026-11-23).
// 1.0.4 (defects 2026-11-25 # 16, W12 § 11.1): from a day on Foundation rounded
// to calendar units that depend on "now" (28 days read «1mo», 29.4–50 days
// «2mo», 1.5 days «2d» or «1d» by the hour, 340 days «1y» in March). The feed
// now has one rule, Android's: up to a day as measured (minutes and hours
// rounded half up), then floored days < 7, weeks < 30 days, months < 365
// days, years. The vectors test the (count, unit), not the words.
// 1.0.4 (operator, 2026-11-29): the shown age is the short style, «5 min. ago»,
// as the Agents tab's; the narrow one read «-5 мин» in Russian.
//

import Foundation
@testable import Spiral
import Testing

struct FeedShortTimeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test
    func aPostStampedAheadOfTheClockIsShownASecondOld() {
        let ahead = now.addingTimeInterval(0.8)
        #expect(FeedShortTime.shownDate(ahead, now: now) == now.addingTimeInterval(-1))
    }

    @Test
    func aPastPostKeepsItsOwnTime() {
        let past = now.addingTimeInterval(-90)
        #expect(FeedShortTime.shownDate(past, now: now) == past)
    }

    @Test(arguments: [0.8, 0.0])
    func aNewPostReadsAsPastNotFuture(secondsAhead: Double) {
        let ahead = now.addingTimeInterval(secondsAhead)
        let shown = FeedShortTime.shownDate(ahead, now: now)
        let style = Date.AnchoredRelativeFormatStyle(anchor: shown, presentation: .numeric, unitsStyle: .wide)
            .locale(Locale(identifier: "en_US"))
        #expect(!style.format(now).hasPrefix("in "))
    }

    @Test(arguments: [0.8, 120.0])
    func voiceOverNeverSaysANewPostIsInTheFuture(secondsAhead: Double) {
        let spoken = FeedShortTime.spokenTime(now.addingTimeInterval(secondsAhead), now: now)
        #expect(!spoken.lowercased().contains("in "))
    }
}

/// Defects 2026-11-25 # 16: a post's age is counted by one rule, whatever "now" is.
struct FeedRelativeTimeTests {
    /// The two "now"s Foundation's calendar rounding disagreed on (W12 § 11.1): 1 March 2026 00:00 UTC and
    /// 15 January 2027 08:00 UTC.
    private static let nows = [Date(timeIntervalSince1970: 1_772_323_200), Date(timeIntervalSince1970: 1_800_000_000)]
    nonisolated private static let day = 86_400.0

    /// W12 § 11.1, Android's rule: seconds to 59; minutes from 60 s, rounded half up; hours rounded half up; from
    /// 23.5 h days, `max(1, floor(s / 86400))` below 7 days; weeks `floor(d / 7)` below 30 days; months `floor(d / 30)`
    /// below 365 days; years `floor(d / 365)`.
    @Test(arguments: [
        (1.0, 1, FeedShortTime.Unit.second),
        (59, 59, .second),
        (60, 1, .minute),
        (89, 1, .minute),
        (90, 2, .minute),
        (3569, 59, .minute),
        (3570, 1, .hour),
        (5399, 1, .hour),
        (5400, 2, .hour),
        (84599, 23, .hour),
        (84600, 1, .day),
        (86460, 1, .day),
        (1.5 * day, 1, .day),
        (2 * day - 1, 1, .day),
        (2 * day, 2, .day),
        (7 * day - 1, 6, .day),
        (7 * day, 1, .week),
        (14 * day - 1, 1, .week),
        (14 * day, 2, .week),
        (21 * day, 3, .week),
        (28 * day, 4, .week),
        (29.4 * day, 4, .week),
        (30 * day - 1, 4, .week),
        (30 * day, 1, .month),
        (50 * day, 1, .month),
        (60 * day - 1, 1, .month),
        (60 * day, 2, .month),
        (340 * day, 11, .month),
        (365 * day - 1, 12, .month),
        (365 * day, 1, .year),
        (730 * day - 1, 1, .year),
        (730 * day, 2, .year)
    ] as [(TimeInterval, Int, FeedShortTime.Unit)]) // swiftlint:disable:this large_tuple
    func aPostsAgeIsCountedByOneRuleWhateverTheDate(age: TimeInterval, value: Int, unit: FeedShortTime.Unit) {
        for now in Self.nows {
            let amount = FeedShortTime.amount(now.addingTimeInterval(-age), now: now)
            #expect(amount == FeedShortTime.Amount(value: value, unit: unit), "\(age) s before \(now)")
        }
    }

    /// Never the future and never zero: a post stamped at this second or ahead of the clock is a second old.
    @Test(arguments: [0.0, 0.4, 30.0])
    func aPostAtOrAheadOfTheClockIsASecondOld(secondsAhead: TimeInterval) {
        for now in Self.nows {
            #expect(FeedShortTime.amount(now.addingTimeInterval(secondsAhead), now: now) == FeedShortTime.Amount(value: 1, unit: .second))
        }
    }

    /// The shown time and VoiceOver's say the same count: 28 days is four weeks on the card and to VoiceOver, on
    /// either "now" (the English test simulator).
    @Test
    func theShownAndSpokenTimesFollowTheSameRule() {
        for now in Self.nows {
            let date = now.addingTimeInterval(-28 * Self.day)
            #expect(FeedShortTime.shortTime(date, now: now, locale: Locale(identifier: "en_US")).hasPrefix("4"), "\(now)")
            #expect(FeedShortTime.spokenTime(date, now: now).contains("4 weeks"), "\(now)")
        }
    }

    /// W12 § 11.1 is numeric: at a day, a week and a year VoiceOver says the card's count, never «yesterday» for a
    /// post of 23.5 hours or «last year» beside «1 yr. ago».
    @Test(arguments: [
        (84600.0, "1 day ago", "1 day ago"),
        (7 * day, "1 wk. ago", "1 week ago"),
        (365 * day, "1 yr. ago", "1 year ago")
    ])
    func theShownAndSpokenTimesAreNumericAtTheBoundaries(age: TimeInterval, shown: String, spoken: String) {
        for now in Self.nows {
            let date = now.addingTimeInterval(-age)
            #expect(FeedShortTime.shortTime(date, now: now, locale: Locale(identifier: "en_US")) == shown, "\(age) s before \(now)")
            #expect(FeedShortTime.spokenTime(date, now: now) == spoken, "\(age) s before \(now)")
        }
    }

    /// The plan's 1.0.4 item (operator, 2026-11-29): the narrow style put a minus on a past age in some languages
    /// («-5 мин», «-5 min»). The shown age is the short style the Agents tab's times use, «5 min. ago».
    @Test(arguments: ["ru_RU", "fr_FR", "uk_UA", "en_US"])
    func theShownTimeIsTheShortStyleWithNoMinusInAnyLanguage(localeID: String) {
        let locale = Locale(identifier: localeID)
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        formatter.dateTimeStyle = .numeric
        formatter.locale = locale
        let ages: [(TimeInterval, DateComponents)] = [
            (5 * 60, DateComponents(minute: -5)),
            (3 * 3600, DateComponents(hour: -3)),
            (2 * Self.day, DateComponents(day: -2)),
            (21 * Self.day, DateComponents(weekOfMonth: -3)),
            (120 * Self.day, DateComponents(month: -4)),
            (365 * Self.day, DateComponents(year: -1))
        ]
        for now in Self.nows {
            for (age, components) in ages {
                let shown = FeedShortTime.shortTime(now.addingTimeInterval(-age), now: now, locale: locale)
                #expect(!shown.contains("-") && !shown.contains("\u{2212}"), "\(localeID): \(shown)")
                #expect(shown == formatter.localizedString(from: components), "\(localeID), \(age) s")
            }
        }
    }

    /// English reads as the Agents tab does.
    @Test
    func theShownTimeReadsAsTheAgentsTabInEnglish() {
        let english = Locale(identifier: "en_US")
        let now = Self.nows[0]
        let shown = [5 * 60, 3 * 3600, 2 * Self.day, 21 * Self.day, 120 * Self.day, 365 * Self.day].map {
            FeedShortTime.shortTime(now.addingTimeInterval(-$0), now: now, locale: english)
        }
        #expect(shown == ["5 min. ago", "3 hr. ago", "2 days ago", "3 wk. ago", "4 mo. ago", "1 yr. ago"])
        #expect(FeedShortTime.shortTime(now.addingTimeInterval(-5 * 60), now: now, locale: english)
            == AgentRelativeTime.string(for: now.addingTimeInterval(-5 * 60), now: now, locale: english))
    }

    /// The label redraws every second under a minute, then once a minute, a day on too: a day's count turns over
    /// within a minute.
    @Test
    func theTimeRedrawsEverySecondThenOnceAMinute() {
        let posted = Self.nows[0]
        let underAMinute = Array(FeedShortTime.AgeSchedule(date: posted).entries(from: posted, mode: .normal).prefix(3))
        #expect(underAMinute == [posted, posted.addingTimeInterval(1), posted.addingTimeInterval(2)])

        for age: TimeInterval in [60, 3 * 3600, 2 * Self.day, 400 * Self.day] {
            let start = posted.addingTimeInterval(age)
            let entries = Array(FeedShortTime.AgeSchedule(date: posted).entries(from: start, mode: .normal).prefix(3))
            #expect(entries == [start, start.addingTimeInterval(60), start.addingTimeInterval(120)], "\(age) s old")
        }
    }
}
