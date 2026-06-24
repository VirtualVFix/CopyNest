// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Compact single-unit time strings for the history panel. Deliberately coarse: one short token,
/// no locale phrasing, so rows stay scannable. The age column coarsens as a clip ages, which also
/// means it changes rarely (the panel refreshes it once per boundary, see `nextAgeBoundary`).
public enum RelativeTimeFormat {
    /// How old `date` is, as a row label: "now" (<=15s), "<1m" (<60s), "Nm" (<60m), "Nh" (<24h),
    /// "Nd" (<=99d), ">99d" beyond. No "ago" suffix. A clock-skewed future `date` reads "now".
    public static func age(of date: Date, now: Date = Date()) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed <= 15 { return "now" }
        if elapsed < 60 { return "<1m" }
        let minutes = Int(elapsed) / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        let days = hours / 24
        if days <= 99 { return "\(days)d" }
        return ">99d"
    }

    /// The next instant at which `age(of: date)` would change, so the panel can schedule exactly
    /// one refresh per boundary instead of polling: 15s (now -> "<1m"), then each whole minute,
    /// each whole hour, each whole day. Returns nil once the age is terminal (">99d"): there is no
    /// later boundary, so nothing more to schedule.
    public static func nextAgeBoundary(of date: Date, now: Date = Date()) -> Date? {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 15 { return date.addingTimeInterval(15) }
        if elapsed < 60 { return date.addingTimeInterval(60) }
        if elapsed < 3600 {
            let nextMinute = floor(elapsed / 60) + 1
            return date.addingTimeInterval(nextMinute * 60)
        }
        if elapsed < 86_400 {
            let nextHour = floor(elapsed / 3600) + 1
            return date.addingTimeInterval(nextHour * 3600)
        }
        let days = floor(elapsed / 86_400)
        if days < 99 { return date.addingTimeInterval((days + 1) * 86_400) }
        return nil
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
