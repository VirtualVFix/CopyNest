// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// The debug screen-capture opt-in is a security-relevant escape hatch, so its
/// resolver is tested directly: off unless explicitly enabled, and enabled by any
/// of the three documented mechanisms.
final class ScreenCapturePolicyTests: XCTestCase {
    func testDefaultIsProtected() {
        let allowed = ScreenCapturePolicy.resolve(arguments: [], environment: [:], userDefaultsFlag: false)
        XCTAssertFalse(allowed, "protected windows must not be capturable unless explicitly opted in")
    }

    func testUserDefaultsFlagEnables() {
        let allowed = ScreenCapturePolicy.resolve(arguments: [], environment: [:], userDefaultsFlag: true)
        XCTAssertTrue(allowed)
    }

    func testLaunchFlagEnables() {
        let allowed = ScreenCapturePolicy.resolve(
            arguments: ["CopyNest", ScreenCapturePolicy.launchFlag],
            environment: [:],
            userDefaultsFlag: false
        )
        XCTAssertTrue(allowed)
    }

    func testEnvironmentTruthyValuesEnable() {
        for value in ["1", "YES", "true", "y", "on"] {
            let allowed = ScreenCapturePolicy.resolve(
                arguments: [],
                environment: [ScreenCapturePolicy.environmentKey: value],
                userDefaultsFlag: false
            )
            XCTAssertTrue(allowed, "\(value) should enable capture")
        }
    }

    func testEnvironmentFalsyValuesStayProtected() {
        for value in ["0", "no", "false", ""] {
            let allowed = ScreenCapturePolicy.resolve(
                arguments: [],
                environment: [ScreenCapturePolicy.environmentKey: value],
                userDefaultsFlag: false
            )
            XCTAssertFalse(allowed, "\(value) must not enable capture")
        }
    }
}
