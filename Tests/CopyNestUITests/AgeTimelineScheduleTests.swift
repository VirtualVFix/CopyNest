// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
import SwiftUI
@testable import CopyNestCore
@testable import CopyNestUI

/// The schedule that drives the row's self-refreshing age label. It must wake exactly on the
/// age-bucket boundaries (15s, then per minute, hour, day) and stop once the age is terminal, so
/// an open panel coarsens its ages live without a view-model timer (the cosmetic ticking is kept
/// out of the security-critical expiry scheduling).
final class AgeTimelineScheduleTests: XCTestCase {
    private let captured = Date(timeIntervalSince1970: 1_000_000)

    private func offsets(from start: Date, count: Int) -> [TimeInterval] {
        let schedule = AgeTimelineSchedule(capturedAt: captured)
        return schedule.entries(from: start, mode: .normal)
            .prefix(count)
            .map { $0.timeIntervalSince(captured) }
    }

    func testFreshClipWakesOnCoarseningBoundaries() {
        // From the capture instant: render now, then flip at 15s, 60s, then each whole minute.
        XCTAssertEqual(offsets(from: captured, count: 5), [0, 15, 60, 120, 180])
    }

    func testWakesAtNextWholeHourThenDay() {
        // Start 90 minutes in: next wake is the 120-minute mark, then each hour up to a day.
        let start = captured.addingTimeInterval(90 * 60)
        XCTAssertEqual(offsets(from: start, count: 3), [90 * 60.0, 120 * 60.0, 180 * 60.0])
    }

    func testTerminalAgeStopsWaking() {
        // Past the 99-day cap the label is ">99d" forever, so the schedule yields only the
        // current instant and then ends -- the row stops scheduling refreshes.
        let start = captured.addingTimeInterval(100 * 86_400)
        let entries = Array(
            AgeTimelineSchedule(capturedAt: captured)
                .entries(from: start, mode: .normal)
                .prefix(5)
        )
        XCTAssertEqual(entries, [start], "a terminal age wakes once (the current frame) then stops")
    }
}
#endif
