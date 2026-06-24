// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

final class RelativeTimeFormatTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func ago(_ seconds: TimeInterval) -> String {
        RelativeTimeFormat.age(of: now.addingTimeInterval(-seconds), now: now)
    }

    private func left(_ seconds: TimeInterval) -> String {
        RelativeTimeFormat.remaining(until: now.addingTimeInterval(seconds), now: now)
    }

    private func boundaryOffset(_ ageSeconds: TimeInterval) -> TimeInterval? {
        let captured = now.addingTimeInterval(-ageSeconds)
        return RelativeTimeFormat.nextAgeBoundary(of: captured, now: now)
            .map { $0.timeIntervalSince(now) }
    }

    func testAgeNowBucketCoversFirst15Seconds() {
        XCTAssertEqual(ago(0), "now")
        XCTAssertEqual(ago(15), "now")     // boundary is inclusive (<=15s)
        XCTAssertEqual(ago(16), "<1m")     // just past the 15s edge
        XCTAssertEqual(ago(59), "<1m")
    }

    func testAgeMinutes() {
        XCTAssertEqual(ago(60), "1m")
        XCTAssertEqual(ago(59 * 60), "59m")
    }

    func testAgeHours() {
        XCTAssertEqual(ago(60 * 60), "1h")
        XCTAssertEqual(ago(23 * 60 * 60), "23h")
    }

    func testAgeDays() {
        XCTAssertEqual(ago(24 * 60 * 60), "1d")
        XCTAssertEqual(ago(99 * 24 * 60 * 60), "99d")
        XCTAssertEqual(ago(100 * 24 * 60 * 60), ">99d")   // beyond the 99d cap
    }

    func testAgeFutureReadsAsNow() {
        // A capturedAt in the future shouldn't happen; degrade to "now", not a negative.
        XCTAssertEqual(RelativeTimeFormat.age(of: now.addingTimeInterval(500), now: now), "now")
    }

    func testNextAgeBoundaryWalksCoarseningBuckets() {
        // Fresh: flips to "<1m" at the 15s mark.
        XCTAssertEqual(boundaryOffset(0), 15)
        // In "<1m": a 30s-old item flips to "1m" at age 60s, i.e. 30s from now.
        XCTAssertEqual(boundaryOffset(30), 30)
        // In minutes: flips at the next whole minute (90s -> 120s, i.e. +30 from now).
        XCTAssertEqual(boundaryOffset(90), 30)
        // In hours: flips at the next whole hour (90m old -> 120m mark, +30m from now).
        XCTAssertEqual(boundaryOffset(90 * 60), 30 * 60)
        // In days: flips at the next whole day (36h old -> 48h mark, +12h from now).
        XCTAssertEqual(boundaryOffset(36 * 3600), 12 * 3600)
    }

    func testNextAgeBoundaryIsNilOnceTerminal() {
        // ">99d" has no later boundary, so nothing more to schedule.
        XCTAssertNil(RelativeTimeFormat.nextAgeBoundary(of: now.addingTimeInterval(-100 * 86_400), now: now))
    }

    func testRemainingIsBare() {
        XCTAssertEqual(left(0), "1s")
        XCTAssertEqual(left(59), "59s")
        XCTAssertEqual(left(60), "1m")
        XCTAssertEqual(left(59 * 60), "59m")
        XCTAssertEqual(left(60 * 60), "1h")
        XCTAssertEqual(left(23 * 60 * 60), "23h")
        XCTAssertEqual(left(24 * 60 * 60), "1d")
        XCTAssertEqual(left(99 * 24 * 60 * 60), "99d")
        XCTAssertEqual(left(100 * 24 * 60 * 60), "99d")   // capped at 99d
    }

    func testRemainingPastClampsToFloor() {
        // An already-expired item degrades to "1s" rather than a negative.
        XCTAssertEqual(RelativeTimeFormat.remaining(until: now.addingTimeInterval(-500), now: now), "1s")
    }
}
