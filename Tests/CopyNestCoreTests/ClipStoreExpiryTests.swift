// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import GRDB
@testable import CopyNestCore

/// ui-07: `ClipStore.setExpiry(_:id:)` is one metadata UPDATE that slots into the
/// existing fix-02 expiry machinery with no predicate changes. These cases prove the
/// new boundary takes effect through the SAME gate every other path reads
/// (`notExpiredCondition` via `recent(now:)`, `purgeExpired`'s `< now`), that clearing
/// the TTL (nil = keep forever) makes a row permanent, that shortening it then purging
/// removes the ciphertext by FK cascade, and that pinning still exempts a row from a
/// past-dated `expires_at` end to end. All tests inject a fixed `now`; nothing depends
/// on the wall clock.
final class ClipStoreExpiryTests: ClipStoreTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    // 1. Setting a future boundary on a no-TTL row moves the gate: the row is visible at
    // `now`, hidden one second past the new boundary. The query gate reads the new value.
    func testSetExpiryFutureMovesTheBoundary() async throws {
        let id = try await insertTextItem("expiring soon", expiresAt: nil)
        let beforeSet = try await query.recent(now: now).map(\.id)
        XCTAssertEqual(beforeSet, [id], "precondition: visible with no TTL")

        try await store.setExpiry(now.addingTimeInterval(3600), id: id)

        let beforeBoundary = try await query.recent(now: now).map(\.id)
        XCTAssertEqual(beforeBoundary, [id], "still visible before the boundary")
        let pastBoundary = try await query.recent(now: now.addingTimeInterval(3601)).map(\.id)
        XCTAssertFalse(pastBoundary.contains(id), "hidden one second past the new boundary (the gate reads the new value)")
    }

    // 2. Clearing the TTL (nil) makes a row permanent: visible far past its old boundary,
    // and purgeExpired leaves it (a NULL expires_at is never purgeable).
    func testSetExpiryNilMakesRowPermanent() async throws {
        let id = try await insertTextItem("was expiring", expiresAt: now.addingTimeInterval(60))

        try await store.setExpiry(nil, id: id)

        let farFuture = now.addingTimeInterval(10 * 86_400)
        let visibleFarFuture = try await query.recent(now: farFuture).map(\.id)
        XCTAssertEqual(visibleFarFuture, [id], "a cleared TTL keeps the row visible far past the old boundary")
        let purged = try await store.purgeExpired(now: farFuture)
        XCTAssertFalse(purged.contains(id), "a NULL expires_at row is never purged")
        let remaining = try await store.dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM items").compactMap(UUID.init(uuidString:))
        }
        XCTAssertTrue(remaining.contains(id), "the row survives the purge")
    }

    // 3. Shortening the TTL into the past, then purging past that boundary, deletes the
    // row AND its payload ciphertext (FK cascade), and reports the id for index pruning.
    func testSetExpiryThenPurgeDeletesCiphertext() async throws {
        let id = try await insertTextItem("doomed", expiresAt: now.addingTimeInterval(86_400))

        try await store.setExpiry(now.addingTimeInterval(-60), id: id)
        let purged = try await store.purgeExpired(now: now)

        XCTAssertEqual(purged, [id], "purge reports exactly the now-expired id (for search-index pruning)")
        let itemCount = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM items WHERE id = ?", arguments: [id.uuidString]) ?? -1
        }
        XCTAssertEqual(itemCount, 0, "the item row is gone")
        let payloadCount = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM payloads WHERE item_id = ?", arguments: [id.uuidString]) ?? -1
        }
        XCTAssertEqual(payloadCount, 0, "the FK cascade removed the ciphertext with the row")
    }

    // 4. A pinned row stays visible and unpurged even with a past-dated expires_at set via
    // the API: the pin exemption (pinning means "keep past TTL") holds end to end.
    func testSetExpiryOnPinnedRowStaysVisible() async throws {
        let id = try await insertTextItem("pinned past TTL", expiresAt: nil, pinned: true)

        try await store.setExpiry(now.addingTimeInterval(-60), id: id)

        let stillVisible = try await query.recent(now: now).map(\.id)
        XCTAssertEqual(stillVisible, [id], "a pinned row survives a past-dated TTL by the existing predicate")
        let purged = try await store.purgeExpired(now: now)
        XCTAssertFalse(purged.contains(id), "purge spares a pinned row regardless of its expires_at")
        let remaining = try await store.dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM items").compactMap(UUID.init(uuidString:))
        }
        XCTAssertEqual(remaining, [id], "the pinned row is still in the store after the purge")
    }
}
