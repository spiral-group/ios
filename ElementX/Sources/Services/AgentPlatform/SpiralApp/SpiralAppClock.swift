//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, SDK spiral.25; agreed with Android 2026-12-09): one
// clock for every time a post hands Rust or keeps for the asking ceiling — the
// touches, `touch_at`, `now_s`, `sent_at`, a question's ask and answer, and
// `SpiralWriteStart`. It counts the time the phone sleeps, as Android's
// `elapsedRealtime` does and as `Task.sleep(for:)` waits: a ceiling timer that
// fires after a locked screen finds the clock past the ceiling too.
//

import Foundation

enum SpiralAppClock {
    /// Seconds on `CLOCK_MONOTONIC`, which keeps counting while the phone sleeps. (`mach_continuous_time` is
    /// `CLOCK_MONOTONIC_RAW`, the same clock without the system's rate adjustments.)
    static func now() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }
}
