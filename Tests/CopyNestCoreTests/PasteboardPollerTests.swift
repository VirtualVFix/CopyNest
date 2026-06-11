// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
@testable import CopyNestCore

/// The poller must not tick for a changeCount CopyNest itself produced (its own paste
/// re-place), otherwise the pasted clip is re-captured as a duplicate top row. A real
/// copy right after must still tick.
final class PasteboardPollerTests: XCTestCase {
    private func fastSettings() -> AppSettings {
        var s = AppSettings.default
        s.pollingIdleHz = 200 // 5 ms poll interval so the test doesn't wait on the 1 Hz idle rate
        return s
    }

    func testSkippedChangeCountDoesNotTickButNextChangeDoes() async {
        let snapshot = MutableSnapshot(changeCount: 0)
        let poller = PasteboardPoller(snapshot: snapshot, settings: fastSettings())

        let sawSkipped = expectation(description: "ticked for the skipped self-write (must not happen)")
        sawSkipped.isInverted = true
        let sawReal = expectation(description: "ticked for the following real change")

        await poller.skipChangeCount(5)
        await poller.start { snap in
            switch snap.changeCount {
            case 5: sawSkipped.fulfill()
            case 6: sawReal.fulfill()
            default: break
            }
        }

        snapshot.set(5) // our own paste write
        await fulfillment(of: [sawSkipped], timeout: 0.4)

        snapshot.set(6) // a genuine copy
        await fulfillment(of: [sawReal], timeout: 1.0)

        await poller.stop()
    }
}

/// Test snapshot with a thread-safe, settable changeCount (the poller reads it off its own
/// task while the test writes it).
private final class MutableSnapshot: PasteboardSnapshotting, @unchecked Sendable {
    private let lock = NSLock()
    private var _changeCount: Int

    init(changeCount: Int) { self._changeCount = changeCount }

    func set(_ value: Int) {
        lock.lock(); defer { lock.unlock() }
        _changeCount = value
    }

    var changeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _changeCount
    }

    func types() -> [String] { [] }
    func data(forType type: String) -> Data? { nil }
    func string(forType type: String) -> String? { nil }
}
#endif
