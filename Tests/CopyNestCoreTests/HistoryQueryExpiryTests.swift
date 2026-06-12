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

    // feature-03: purge reports EXACTLY the ids it deleted so the caller can prune the
    // search index. The expired-pinned and live rows are absent from the report and
    // verifiably still in the store; the expired-unpinned row is reported and gone.
    func testPurgeExpiredReturnsExactlyPurgedIDs() async throws {
        let expiredID = try await insertTextItem("expired", expiresAt: now.addingTimeInterval(-60))
        let pinnedID = try await insertTextItem("pinned", expiresAt: now.addingTimeInterval(-60), pinned: true)
        let liveID = try await insertTextItem("live")

        let purged = try await store.purgeExpired(now: now)

        XCTAssertEqual(purged, [expiredID], "purge returns exactly the expired unpinned id")
        XCTAssertFalse(purged.contains(pinnedID), "a pinned-expired row is spared, so it isn't reported")
        XCTAssertFalse(purged.contains(liveID), "a live row isn't reported")

        let remaining = try await store.dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM items").compactMap(UUID.init(uuidString:))
        }
        XCTAssertEqual(Set(remaining), [pinnedID, liveID], "the reported row is the one actually deleted")
    }

    // feature-03: enforceCapacity reports the oldest-unpinned ids it evicted, and an
    // empty list when the store is under capacity (nothing pruned -> nothing to forward).
    func testEnforceCapacityReturnsEvictedIDs() async throws {
        let oldest = try await insertTextItem("oldest", expiresAt: nil)
        // Distinct captured_at so ORDER BY captured_at ASC is deterministic.
        let middle = try await insertTextItem("middle")
        let newest = try await insertTextItem("newest")
        // Touch captured_at to force a strict ordering independent of insert timing.
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE items SET captured_at = ? WHERE id = ?", arguments: [1.0, oldest.uuidString])
            try db.execute(sql: "UPDATE items SET captured_at = ? WHERE id = ?", arguments: [2.0, middle.uuidString])
            try db.execute(sql: "UPDATE items SET captured_at = ? WHERE id = ?", arguments: [3.0, newest.uuidString])
        }

        let underCapacity = try await store.enforceCapacity(maxItems: 3)
        XCTAssertEqual(underCapacity, [], "at or under capacity, nothing is evicted or reported")

        let evicted = try await store.enforceCapacity(maxItems: 1)
        XCTAssertEqual(Set(evicted), [oldest, middle], "the two oldest unpinned rows are evicted and reported")
        XCTAssertFalse(evicted.contains(newest), "the newest survives and isn't reported")

        let remaining = try await store.dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM items").compactMap(UUID.init(uuidString:))
        }
        XCTAssertEqual(remaining, [newest], "the reported ids are exactly the ones deleted")
    }
}
