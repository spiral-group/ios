//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0083, batch P4-F, decision 346): the top of a Feed page: the system's soft scroll edge effect,
// as the room's, and a title that stays readable over what scrolls under it.
//

import Compound
import SwiftUI

extension View {
    /// The system's soft scroll edge effect under the bar. iOS 18 keeps its bar's material.
    @ViewBuilder func feedSoftTopEdge() -> some View {
        if #available(iOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    /// The same at both ends of a post, where words would otherwise show through the comment field's glass.
    @ViewBuilder func feedSoftEdges() -> some View {
        if #available(iOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            self
        }
    }

    /// The page's small centred title: plain at rest, as on Chats, and on glass once content has scrolled under it.
    ///
    /// - Parameter pill: What takes the title's place while it's there.
    func feedBarTitle(_ title: String, pill: FeedBarPill? = nil) -> some View {
        modifier(FeedBarTitleModifier(title: title, pill: pill))
    }
}

/// The new posts pill (decision 289): the words, the count for when they don't fit, and what a tap does.
struct FeedBarPill {
    let title: String
    let count: String
    let action: () -> Void
}

private struct FeedBarTitleModifier: ViewModifier {
    let title: String
    let pill: FeedBarPill?

    @State private var isOverContent = false
    /// How many of the title's shapes the bar has drawn: one takes another's place, so there may be two for a moment.
    @State private var titlesInBar = 0

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if titlesInBar == 0 {
                    // The bar drops an item with no width: where it has no title, VoiceOver finds the page's heading here.
                    Color.clear.frame(height: 1)
                        .allowsHitTesting(false)
                        .accessibilityElement()
                        .accessibilityLabel(title)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { FeedBarTitle(title: title, isOverContent: isOverContent, titlesInBar: $titlesInBar, pill: pill) }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > CompoundDesignTokens.space1X
            } action: { _, isOverContent in
                withAnimation(.easeOut(duration: 0.2)) { self.isOverContent = isOverContent }
            }
    }
}

struct FeedBarTitle: ToolbarContent {
    let title: String
    let isOverContent: Bool
    var titlesInBar: Binding<Int> = .constant(1)
    var pill: FeedBarPill?

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            FeedBarCentre(title: title, isOverContent: isOverContent, titlesInBar: titlesInBar, pill: pill)
        }
        .backportSharedBackgroundVisibility(.hidden)
    }
}

/// The title, or the pill in its place, each fading into the other.
private struct FeedBarCentre: View {
    let title: String
    let isOverContent: Bool
    @Binding var titlesInBar: Int
    let pill: FeedBarPill?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let pill {
                FeedBarPillButton(pill: pill)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
            } else {
                FeedBarTitleLabel(title: title, isOverContent: isOverContent, titlesInBar: $titlesInBar)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0), value: pill?.title)
    }
}

/// The existing accent fill: `glassProminent` draws no glass in a principal toolbar item (tried on iOS 27), and 346 rules
/// out tinting it by hand. The words go down to the arrow and the count when the bar has no room for them; VoiceOver always
/// gets the words.
private struct FeedBarPillButton: View {
    let pill: FeedBarPill

    var body: some View {
        Button(action: pill.action) {
            ViewThatFits(in: .horizontal) {
                label(pill.title)
                label(pill.count)
            }
            .font(.compound.bodySMSemibold)
            .foregroundStyle(.compound.textOnSolidPrimary)
            .frame(minHeight: CompoundDesignTokens.space11X) // A 44 pt target around the capsule.
            .contentShape(.rect)
        }
        .buttonStyle(FeedPressButtonStyle())
        .accessibilityLabel(pill.title)
        .accessibilityIdentifier(A11yIdentifiers.feedScreen.newPostsPill)
    }

    private func label(_ text: String) -> some View {
        // Not a `Label`: a toolbar draws one as its icon alone.
        HStack(spacing: CompoundDesignTokens.space1_5X) {
            CompoundIcon(\.arrowUp, size: .xSmall, relativeTo: .compound.bodySMSemibold)
            Text(text)
                .lineLimit(1)
        }
        .fixedSize()
        .padding(.horizontal, CompoundDesignTokens.space4X)
        .padding(.vertical, CompoundDesignTokens.space2X)
        .background(.compound.bgActionPrimaryRest, in: .capsule)
    }
}

/// iOS gives a principal item no shared glass of its own, so the label takes `glassEffect` itself (346), and `.identity`
/// at rest, which lets the glass form and melt with the transition. Before iOS 26 the bar is opaque and needs none.
private struct FeedBarTitleLabel: View {
    let title: String
    let isOverContent: Bool
    @Binding var titlesInBar: Int

    var body: some View {
        if #available(iOS 26, *) {
            fittingLabel
                // The glass's own primary, which turns light or dark with what's under it.
                .foregroundStyle(.primary)
                .frame(minHeight: CompoundDesignTokens.space11X)
                .glassEffect(isOverContent ? .regular : .identity, in: .capsule)
        } else {
            label
                .foregroundStyle(.compound.textPrimary)
        }
    }

    /// The list's column of an iPhone on its side has some 54 points for the title between the buttons: first the glass comes
    /// closer to it. A long one is cut while enough of it stays to be read, and goes where a letter or two would («Стрічка»).
    /// The glass is put on what was chosen: within the choice, a title over content was once left undrawn.
    private var fittingLabel: some View {
        ViewThatFits(in: .horizontal) {
            label
                .padding(.horizontal, CompoundDesignTokens.space4X)
            label
                .padding(.horizontal, CompoundDesignTokens.space2X)
            label
                .padding(.horizontal, CompoundDesignTokens.space2X)
                .frame(minWidth: 0, idealWidth: CompoundDesignTokens.space24X, maxWidth: .infinity)
            Color.clear.frame(width: 0, height: 0) // No width, so no glass either.
        }
    }

    private var label: some View {
        Text(title)
            .font(.compound.bodyLGSemibold)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .onAppear { titlesInBar += 1 }
            .onDisappear { titlesInBar -= 1 }
    }
}

/// Answers on touch down, and settles on release.
struct FeedPressButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(duration: 0.2, bounce: 0), value: configuration.isPressed)
    }
}

/// A post's time, short enough to share the name's line. The system's own words in all 41 languages.
///
/// AGENT-PLATFORM (1.0.4, defects 2026-11-25 # 16, W12 § 11.1): the count is the feed's one rule, Android's, not
/// Foundation's calendar rounding, which read 28 days as «1mo» and 340 days as «1y» depending on the day. Every age the
/// feed shows or speaks (posts, comments, Activity, notices) goes through `amount(_:now:)`.
struct FeedShortTime: View {
    let date: Date
    /// Pinned in snapshots (`EnvironmentValues.relativeTimeAnchor`); the clock otherwise.
    @Environment(\.relativeTimeAnchor) private var pinnedNow

    var body: some View {
        if let pinnedNow {
            label(now: pinnedNow)
        } else {
            SwiftUI.TimelineView(AgeSchedule(date: date)) { context in
                label(now: context.date)
            }
        }
    }

    private func label(now: Date) -> some View {
        Text(Self.shortTime(date, now: now))
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel(Self.spokenTime(date, now: now))
    }

    /// A unit of a post's age.
    nonisolated enum Unit: Equatable {
        case second, minute, hour, day, week, month, year
    }

    /// A post's age as a count of one unit.
    nonisolated struct Amount: Equatable {
        let value: Int
        let unit: Unit
    }

    /// The count and unit of a post's age (W12 § 11.1): seconds to 59; minutes and hours rounded half up; from 23.5
    /// hours whole days below 7 days (at least 1), whole weeks below 30 days, months of 30 days below 365 days, then
    /// years of 365 days. A post at or ahead of the clock is a second old.
    static func amount(_ date: Date, now: Date) -> Amount {
        let seconds = now.timeIntervalSince(shownDate(date, now: now))
        if seconds < 60 {
            return Amount(value: max(1, Int(seconds)), unit: .second)
        }
        if seconds < 3570 {
            return Amount(value: max(1, Int((seconds / 60).rounded(.toNearestOrAwayFromZero))), unit: .minute)
        }
        if seconds < 84600 {
            return Amount(value: max(1, Int((seconds / 3600).rounded(.toNearestOrAwayFromZero))), unit: .hour)
        }
        let days = max(1, Int((seconds / 86400).rounded(.down)))
        if days < 7 {
            return Amount(value: days, unit: .day)
        }
        if days < 30 {
            return Amount(value: days / 7, unit: .week)
        }
        if days < 365 {
            return Amount(value: days / 30, unit: .month)
        }
        return Amount(value: days / 365, unit: .year)
    }

    /// The time as the card shows it, in the short style the Agents tab's times use («4 wk. ago», «5 min. ago»).
    ///
    /// AGENT-PLATFORM (1.0.4, operator 2026-11-29): the abbreviated style put a minus on a past age in some languages
    /// («-5 мин» in Russian, «-5 min» in French); the short one has no minus in any of the app's 41 languages.
    static func shortTime(_ date: Date, now: Date = .now, locale: Locale = .current) -> String {
        format(amount(date, now: now), unitsStyle: .short, dateTimeStyle: .numeric, locale: locale)
    }

    /// The time as VoiceOver says it in a row's own label, by the same count as the shown time («4 weeks ago»). Numeric,
    /// as W12 § 11.1 says: named words («yesterday», «last year») would say other than the card.
    static func spokenTime(_ date: Date, now: Date = .now) -> String {
        format(amount(date, now: now), unitsStyle: .full, dateTimeStyle: .numeric, locale: .current)
    }

    /// A post the server stamped a moment ahead of this phone's clock, or at this very second, is shown a second old:
    /// the relative style words a zero or future difference as «in 0 s».
    static func shownDate(_ date: Date, now: Date) -> Date {
        min(date, now.addingTimeInterval(-1))
    }

    private static func format(_ amount: Amount,
                               unitsStyle: RelativeDateTimeFormatter.UnitsStyle,
                               dateTimeStyle: RelativeDateTimeFormatter.DateTimeStyle,
                               locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = unitsStyle
        formatter.dateTimeStyle = dateTimeStyle
        formatter.locale = locale
        // A past count: the formatter words a negative component as «… ago».
        let value = -amount.value
        let components = switch amount.unit {
        case .second: DateComponents(second: value)
        case .minute: DateComponents(minute: value)
        case .hour: DateComponents(hour: value)
        case .day: DateComponents(day: value)
        case .week: DateComponents(weekOfMonth: value)
        case .month: DateComponents(month: value)
        case .year: DateComponents(year: value)
        }
        return formatter.localizedString(from: components)
    }

    /// Redraws a time while it shows: every second under a minute, then once a minute (W12 § 11.1), so a day's count
    /// turns over on time too.
    nonisolated struct AgeSchedule: TimelineSchedule {
        let date: Date

        func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
            Entries(date: date, upcoming: startDate)
        }

        struct Entries: Sequence, IteratorProtocol {
            let date: Date
            var upcoming: Date

            mutating func next() -> Date? {
                let current = upcoming
                let age = current.timeIntervalSince(date)
                let step: TimeInterval = age < 60 ? 1 : 60
                upcoming = current.addingTimeInterval(step)
                return current
            }
        }
    }
}

/// A row's title with its time: on one line, the time trailing; stacked, the time under the title, as Chats' rows are at
/// accessibility sizes, where the time beside it crushed the title to a letter a line.
struct FeedTitleAndTime<Title: View, Time: View>: View {
    let isStacked: Bool
    @ViewBuilder let title: Title
    @ViewBuilder let time: Time

    var body: some View {
        if isStacked {
            VStack(alignment: .leading, spacing: CompoundDesignTokens.space0_5X) {
                title
                time
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: CompoundDesignTokens.space2X) {
                title
                Spacer(minLength: 0)
                time
            }
        }
    }
}
