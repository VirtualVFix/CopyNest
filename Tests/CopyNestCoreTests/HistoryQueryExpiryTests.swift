// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import GRDB
@testable import CopyNestCore

/// TTL enforcement at the query layer: expired unpinned rows are invisible to
/// `recent()` and unpasteable via `pasteRequest`, and `purgeExpired` deletes them
/// (ciphertext included) while sparing pinned rows. Pinning means "keep past TTL"
/// (ui-03 rule). All tests inject a fixed `now`, so nothing depends on the clock.
final class HistoryQueryExpiryTests: ClipStoreTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    func testExpiredUnpinnedRowHiddenFromRecent() async throws {
        try await insertTextItem("expired", expiresAt: now.addingTimeInterval(-60))
        let liveID = try await insertTextItem("live")
        let rows = try await query.recent(now: now)
        XCTAssertEqual(rows.map(\.id), [liveID])
    }

    func testExpiredPinnedRowStaysVisible() async throws {
        let pinnedID = try await insertTextItem("pinned secret", expiresAt: now.addingTimeInterval(-60), pinned: true)
        let rows = try await query.recent(now: now)
        XCTAssertEqual(rows.map(\.id), [pinnedID], "a pinned row survives past its TTL by design")
    }

    func testFutureAndNilExpiryVisible() async throws {
        let futureID = try await insertTextItem("future", expiresAt: now.addingTimeInterval(60))
        let foreverID = try await insertTextItem("forever")
        let rows = try await query.recent(now: now)
        XCTAssertEqual(Set(rows.map(\.id)), [futureID, foreverID])
    }

    func testRowExpiringExactlyNowIsStillVisible() async throws {
        // Filter is `>= now`, purge is `< now`: at the boundary instant the row is
        // visible AND not yet purgeable, so the two can never disagree.
        let id = try await insertTextItem("boundary", expiresAt: now)
        let rows = try await query.recent(now: now)
        XCTAssertEqual(rows.map(\.id), [id])
    }

    func testPurgeExpiredDeletesExpiredUnpinnedOnly() async throws {
        let expiredID = try await insertTextItem("expired", expiresAt: now.addingTimeInterval(-60))
        let pinnedID = try await insertTextItem("pinned", expiresAt: now.addingTimeInterval(-60), pinned: true)
        let liveID = try await insertTextItem("live")
        try await store.purgeExpired(now: now)
        let remaining = try await store.dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM items").compactMap(UUID.init(uuidString:))
        }
        XCTAssertEqual(Set(remaining), [pinnedID, liveID])
        XCTAssertFalse(remaining.contains(expiredID))
    }

    func testPurgeExpiredRemovesPayloadCiphertext() async throws {
        let expiredID = try await insertTextItem("expired", expiresAt: now.addingTimeInterval(-60))
        try await store.purgeExpired(now: now)
        let payloadCount = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM payloads WHERE item_id = ?",
                             arguments: [expiredID.uuidString]) ?? -1
        }
        XCTAssertEqual(payloadCount, 0, "the FK cascade must remove the ciphertext with the row")
    }

    func testPasteRequestReturnsNilForExpiredUnpinnedRow() async throws {
        let id = try await insertTextItem("expired", expiresAt: now.addingTimeInterval(-60))
        let request = try await query.pasteRequest(for: id, now: now)
        XCTAssertNil(request, "an expired row must not be decryptable for paste")
    }

    func testPasteRequestStillWorksForExpiredPinnedRow() async throws {
        let id = try await insertTextItem("pinned past TTL", expiresAt: now.addingTimeInterval(-60), pinned: true)
        let request = try await query.pasteRequest(for: id, now: now)
        XCTAssertEqual(request?.plainText, "pinned past TTL")
    }
}
