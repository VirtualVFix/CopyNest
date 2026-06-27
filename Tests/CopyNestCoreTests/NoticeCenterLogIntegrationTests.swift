// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
@testable import CopyNestCore

/// The real seam: NoticeCenter.onLog -> LogStore. Proves the full trail (post, snooze, re-trigger,
/// close, resolve) reconstructs in order. Order is pinned by stamping the entry synchronously at
/// emit time (a monotonic tick), the same shape the AppDelegate wiring uses so near-simultaneous
/// transitions keep their post order even though each append rides its own Task.
@MainActor
final class NoticeCenterLogIntegrationTests: XCTestCase {
    private final class SettingsBox { var settings: AppSettings = .default }

    func testEndToEndNoticeTrailThroughCenter() async throws {
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        let box = SettingsBox()
        let center = NoticeCenter(settings: { box.settings }, mutate: { transform in transform(&box.settings) })

        var handles: [Task<Void, Never>] = []
        var tick = 0
        center.onLog = { event in
            tick += 1
            let entry = LogStore.makeEntry(for: event, now: Date(timeIntervalSince1970: Double(tick)))
            handles.append(Task { await log.append(entry) })
        }

        let notice = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        center.post(notice)       // .posted
        center.snooze(notice)     // .snoozed
        center.post(notice)       // re-arm -> .reTriggered
        center.dismiss(notice)    // .closed
        center.resolve(notice)    // .resolved

        for handle in handles { await handle.value }
        let chronological = (await log.recent()).reversed().map(\.message)
        XCTAssertEqual(chronological, [
            "Image skipped: over 10 MB cap",
            "Snoozed notice: oversizedImageSkipped",
            "Re-triggered: Image skipped: over 10 MB cap",
            "Closed notice: oversizedImageSkipped",
            "Resolved notice: oversizedImageSkipped",
        ])
    }
}
