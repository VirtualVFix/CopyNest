// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Compact single-unit time strings for the history panel. Deliberately coarse:
/// one unit, no locale phrasing, so rows stay scannable. Buckets are 1-59s, 1-59m,
/// 1-23h, 1-99d; the day bucket is capped at 99d.
public enum RelativeTimeFormat {
    /// How long ago `date` was, e.g. "5m ago". Floored at "1s ago" so a just-copied
    /// item (or a clock-skewed future `date`) never shows 0 or a negative.
    public static func age(of date: Date, now: Date = Date()) -> String {
        unit(now.timeIntervalSince(date)) + " ago"
    }

    /// Time left until `date`, bare (no "ago"/"in"), for TTL countdowns: "42s", "3h".
    /// An already-past expiry degrades to "1s".
    public static func remaining(until date: Date, now: Date = Date()) -> String {
        unit(date.timeIntervalSince(now))
    }

    private static func unit(_ interval: TimeInterval) -> String {
        let seconds = Int(max(0, interval))
        if seconds < 60 { return "\(max(1, seconds))s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        return "\(min(99, hours / 24))d"
    }
}
