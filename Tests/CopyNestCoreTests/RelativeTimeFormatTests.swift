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

    func testAgeSeconds() {
        XCTAssertEqual(ago(0), "1s ago")   // floored at 1s
        XCTAssertEqual(ago(1), "1s ago")
        XCTAssertEqual(ago(59), "59s ago")
    }

    func testAgeMinutes() {
        XCTAssertEqual(ago(60), "1m ago")
        XCTAssertEqual(ago(59 * 60), "59m ago")
    }

    func testAgeHours() {
        XCTAssertEqual(ago(60 * 60), "1h ago")
        XCTAssertEqual(ago(23 * 60 * 60), "23h ago")
    }

    func testAgeDays() {
        XCTAssertEqual(ago(24 * 60 * 60), "1d ago")
        XCTAssertEqual(ago(99 * 24 * 60 * 60), "99d ago")
        XCTAssertEqual(ago(100 * 24 * 60 * 60), "99d ago")   // capped at 99d
    }

    func testAgeFutureClampsToFloor() {
        // A capturedAt in the future shouldn't happen, but degrade to "1s ago".
        XCTAssertEqual(RelativeTimeFormat.age(of: now.addingTimeInterval(500), now: now), "1s ago")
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
