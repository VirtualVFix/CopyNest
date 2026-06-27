// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// The build-keyed policy and the level floor comparator the store enforces at write.
final class LogRetentionPolicyTests: XCTestCase {
    // Test 9: allows() is a >= floor; LogLevel orders debug < info < warning < error.
    func testPolicyAllowsIsFloorComparison() {
        XCTAssertFalse(LogRetentionPolicy.release.allows(.debug), "release floors at .info")
        XCTAssertTrue(LogRetentionPolicy.release.allows(.info))
        XCTAssertTrue(LogRetentionPolicy.release.allows(.warning))
        XCTAssertTrue(LogRetentionPolicy.release.allows(.error))
        XCTAssertTrue(LogRetentionPolicy.debug.allows(.debug), "debug keeps everything down to .debug")

        XCTAssertTrue(LogLevel.debug < .info)
        XCTAssertTrue(LogLevel.info < .warning)
        XCTAssertTrue(LogLevel.warning < .error)
    }

    func testBuildShapes() {
        XCTAssertEqual(LogRetentionPolicy.debug.maxEntries, 2_000)
        XCTAssertEqual(LogRetentionPolicy.debug.maxAge, 90 * 86_400)
        XCTAssertEqual(LogRetentionPolicy.debug.minLevel, .debug)
        XCTAssertEqual(LogRetentionPolicy.release.maxEntries, 500)
        XCTAssertEqual(LogRetentionPolicy.release.maxAge, 30 * 86_400)
        XCTAssertEqual(LogRetentionPolicy.release.minLevel, .info)
    }
}
