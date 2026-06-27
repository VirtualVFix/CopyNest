// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// The AppLog forwarder: the injected seam app-action call sites write to. Each level helper stamps
/// a metadata-only LogEntry(source: .app) with the injected timestamp and hands it to the sink.
final class AppLogTests: XCTestCase {
    // Test 19: info/debug/warning/error forward the right level + category + message, source .app,
    // with the injected timestamp.
    func testAppLogForwardsLevelsAndCategory() {
        let fixed = Date(timeIntervalSince1970: 1_234)
        final class Box: @unchecked Sendable { var entries: [LogEntry] = [] }
        let box = Box()
        let log = AppLog(now: { fixed }, sink: { box.entries.append($0) })

        log.info("capture", "stored")
        log.debug("capture", "noisy")
        log.warning("folder-access", "stale")
        log.error("maintenance", "boom")

        XCTAssertEqual(box.entries.map(\.level), [.info, .debug, .warning, .error])
        XCTAssertEqual(box.entries.map(\.category), ["capture", "capture", "folder-access", "maintenance"])
        XCTAssertEqual(box.entries.map(\.message), ["stored", "noisy", "stale", "boom"])
        XCTAssertTrue(box.entries.allSatisfy { $0.source == .app }, "AppLog stamps source .app")
        XCTAssertTrue(box.entries.allSatisfy { $0.timestamp == fixed }, "the injected clock stamps every entry")
    }

    func testNoopAppLogDropsEverything() {
        // A defaulted, unwired call site uses NoopAppLog: it compiles and silently drops.
        let noop = NoopAppLog()
        noop.info("capture", "ignored")   // must not crash
    }
}
