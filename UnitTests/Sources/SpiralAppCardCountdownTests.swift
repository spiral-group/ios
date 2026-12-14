//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, § 5.79): the countdown a post's card draws.
// AGENT-PLATFORM (W9 § 6.7, decided 2026-12-03): the forms it reads, through the
// shared Rust crate (1.0.4, I2 on iOS).
//

import MatrixRustSDK
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct SpiralAppCardCountdownTests {
    /// Draws while its moment is ahead, and nothing once it has passed.
    ///
    /// It was a `TimelineView(.explicit([moment]))` gated on
    /// `context.date < moment`, and the first render of an explicit schedule
    /// is dated at its first entry — the moment itself — so on the phone the
    /// card said nothing with twelve days to go.
    @Test
    func aCountdownDrawsUntilItsMoment() {
        let ahead = ImageRenderer(content: SpiralAppCardCountdown(moment: .now.addingTimeInterval(12 * 24 * 3600)))
        #expect((ahead.uiImage?.size.width ?? 0) > 0)

        let past = ImageRenderer(content: SpiralAppCardCountdown(moment: .now.addingTimeInterval(-60)))
        #expect((past.uiImage?.size.width ?? 0) == 0)
    }

    // MARK: - The countdown's forms (W9 § 6.7, decided 2026-12-03)

    // Read by the shared Rust crate since I2 on iOS (1.0.4): the vectors'
    // `countdown_to` cases run in `SpiralAppStateVectorsTests`; these are the
    // crate's Foundation table and its cut, through the same FFI.

    /// The countdown the crate reads from a summary carrying `text`, in Unix
    /// milliseconds.
    private static func milliseconds(of text: String) -> Int64? {
        let post = SpiralAppPostState(postEventId: "$post", ownUserId: "@me:x")
        let summary = String(decoding: (try? JSONSerialization.data(withJSONObject: ["line": "x", "countdown_to": text])) ?? Data(), as: UTF8.self)
        let event = "{\"type\":\"com.spiral.app.action\",\"event_id\":\"$1\",\"sender\":\"@a:x\",\"origin_server_ts\":1,"
            + "\"content\":{\"m.relates_to\":{\"rel_type\":\"m.reference\",\"event_id\":\"$post\"},\"seq\":1,\"summary\":\(summary)}}"
        _ = post.absorb(rawEvents: [event])
        return post.snapshot(language: "en").summary?.countdownToMs
    }

    /// Past the millisecond a fraction is cut off, as the shared crate cuts it (`summary.rs`, `milliseconds`):
    /// Foundation alone rounds `.999999999` up to the next second, a millisecond apart from Android.
    @Test("A fraction past the millisecond is cut off, not rounded up")
    func aFractionPastTheMillisecondIsCutOff() {
        let cut: [(String, Int64)] = [
            ("2027-01-01T00:00:00.999999999Z", 1_798_761_600_999), ("2027-01-01T00:00:00.99999999Z", 1_798_761_600_999),
            ("2027-01-01T00:00:00.9995Z", 1_798_761_600_999), ("2027-01-01T00:00:00.0009Z", 1_798_761_600_000),
            ("2027-01-01T00:00:00.123999999Z", 1_798_761_600_123), ("2027-01-01T23:59:59.99999999+02:00", 1_798_840_799_999),
            ("2027-01-01T23:59:59.9999999GMT+2", 1_798_840_799_999)
        ]
        for (text, wanted) in cut {
            #expect(Self.milliseconds(of: text) == wanted, "\(text)")
        }
    }

    /// What Foundation's `Date.ISO8601FormatStyle` reads, per the shared
    /// crate's table (`summary.rs`, `FOUNDATION`, run on macOS 2026-12-03),
    /// which the crate reads alike: every form both read stays read here, to
    /// the millisecond, and every form neither reads stays none.
    @Test
    func everyFormBothReadStaysRead() {
        let foundation: [(String, Int64?)] = [
            ("2027-01-01T00:00:00Z", 1_798_761_600_000), ("2027-01-01T00:00:00z", 1_798_761_600_000),
            ("2027-01-01T00:00:00.123Z", 1_798_761_600_123), ("2027-01-01T00:00:00.1Z", 1_798_761_600_100),
            ("2027-01-01T00:00:00.0Z", 1_798_761_600_000), ("2027-01-01T00:00:00.123456789Z", 1_798_761_600_123),
            ("2027-01-01T00:00:00.9999Z", 1_798_761_600_999), ("2027-01-01T00:00:00.1111111111Z", nil),
            ("2027-01-01T00:00:00.Z", nil), ("2027-01-01T00:00:00,5Z", nil),
            ("2027-01-01T00:00:00+02:00", 1_798_754_400_000), ("2027-01-01T00:00:00+0200", 1_798_754_400_000),
            ("2027-01-01T00:00:00+02", 1_798_754_400_000), ("2027-01-01T00:00:00+2", 1_798_754_400_000),
            ("2027-01-01T00:00:00+2:00", 1_798_754_400_000), ("2027-01-01T00:00:00+02:0", 1_798_754_400_000),
            ("2027-01-01T00:00:00+020", 1_798_754_400_000), ("2027-01-01T00:00:00+002", 1_798_761_480_000),
            ("2027-01-01T00:00:00+125", 1_798_718_100_000), ("2027-01-01T00:00:00+1:5", 1_798_757_700_000),
            ("2027-01-01T00:00:00+02:00:30", 1_798_754_370_000), ("2027-01-01T00:00:00+020030", 1_798_754_370_000),
            ("2027-01-01T00:00:00+00:60", 1_798_758_000_000), ("2027-01-01T00:00:00+00:99", 1_798_755_660_000),
            ("2027-01-01T00:00:00-05:30", 1_798_781_400_000), ("2027-01-01T00:00:00-0", 1_798_761_600_000),
            ("2027-01-01T00:00:00+18:00", 1_798_696_800_000), ("2027-01-01T00:00:00-18:00", 1_798_826_400_000),
            ("2027-01-01T00:00:00+18:01", nil), ("2027-01-01T00:00:00+18:00:01", nil), ("2027-01-01T00:00:00+19", nil),
            ("2027-01-01T00:00:00.5+02:00", 1_798_754_400_500), ("2027-01-01T00:00:00GMT", 1_798_761_600_000),
            ("2027-01-01T00:00:00gmt", 1_798_761_600_000), ("2027-01-01T00:00:00UTC", 1_798_761_600_000),
            ("2027-01-01T00:00:00GMT+2", 1_798_754_400_000), ("2027-01-01T00:00:00GMT-3", 1_798_772_400_000),
            ("2027-01-01T00:00:00UTC+5", 1_798_743_600_000), ("2027-01-01T00:00:00GMT+02:00", 1_798_754_400_000),
            ("2027-01-01T00:00:00GMT+", nil), ("2027-01-01T00:00:00UT", nil), ("2027-01-01T00:00:00EST", nil),
            ("2027-01-01T00:00:00+", nil), ("2027-01-01T00:00:00+:30", nil), ("2027-01-01T00:00:00", nil),
            ("2027-01-01T00:00:00.5", nil), ("2027-01-01 00:00:00Z", nil), ("2027-01-01t00:00:00z", nil),
            ("2027-01-01T00:00Z", nil), ("20270101T000000Z", nil), ("2027/01/01T00:00:00Z", nil),
            ("2027-01-01T00:00:00 Z", nil), (" 2027-01-01T00:00:00Z", nil), ("+2027-01-01T00:00:00Z", nil),
            ("-2027-01-01T00:00:00Z", nil), ("2027-01-01T00:00:00\u{2212}02:00", nil),
            ("2027-13-01T00:00:00Z", nil), ("2027-00-10T00:00:00Z", nil), ("2027-01-00T00:00:00Z", nil),
            ("2027-01-32T00:00:00Z", nil), ("2027-02-29T00:00:00Z", 1_803_859_200_000),
            ("2027-02-31T00:00:00Z", 1_804_032_000_000), ("2027-04-31T00:00:00Z", 1_809_129_600_000),
            ("2028-02-29T00:00:00Z", 1_835_395_200_000), ("2027-01-01T24:00:00Z", 1_798_848_000_000),
            ("2027-01-01T25:00:00Z", 1_798_851_600_000), ("2027-01-01T23:60:00Z", 1_798_848_000_000),
            ("2027-01-01T23:59:60Z", 1_798_848_000_000), ("2027-01-01T23:59:99Z", 1_798_848_039_000),
            ("1969-12-31T23:59:59Z", -1000), ("1583-01-01T00:00:00+05:00", -12_212_571_600_000),
            ("1582-10-14T23:59:59Z", nil), ("1000-06-01T00:00:00Z", nil),
            ("27-01-01T00:00:00Z", nil), ("2027-01-01T00:00:00+02:3x", nil), ("2027-01-01T00:00:00Z+02:00", nil)
        ]
        for (text, wanted) in foundation {
            #expect(Self.milliseconds(of: text) == wanted, "\(text)")
        }
    }
}
