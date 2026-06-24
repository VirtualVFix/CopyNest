// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// A `TimelineSchedule` whose entries are exactly the instants a clip's age label changes:
/// the current instant, then each `RelativeTimeFormat.nextAgeBoundary` (15s, then per minute,
/// hour, day). It ends when the age is terminal (">99d"), so the row stops waking after that.
/// View-local on purpose: age ticking is cosmetic, so it stays out of the view model's
/// security-critical expiry scheduling (which drops expired secrets) entirely.
struct AgeTimelineSchedule: TimelineSchedule {
    let capturedAt: Date

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        AnySequence { () -> AnyIterator<Date> in
            var next: Date? = startDate
            return AnyIterator {
                guard let current = next else { return nil }
                next = RelativeTimeFormat.nextAgeBoundary(of: capturedAt, now: current)
                return current
            }
        }
    }
}

/// The relative-age label for a row ("now", "<1m", "5m", "3h", "2d", ">99d"), refreshing itself
/// on the age-bucket boundaries so an open panel coarsens its ages live without the view model
/// polling. Inherits the surrounding `font`/`foregroundStyle`, so callers style it like the
/// `Text` it replaced.
struct RelativeAgeText: View {
    let capturedAt: Date

    var body: some View {
        TimelineView(AgeTimelineSchedule(capturedAt: capturedAt)) { context in
            Text(RelativeTimeFormat.age(of: capturedAt, now: context.date))
        }
    }
}
#endif
