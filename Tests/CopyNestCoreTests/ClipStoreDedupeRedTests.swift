// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import GRDB
@testable import CopyNestCore

/// fix-16 red step, phase 1: the two dedupe defects that are expressible against the CURRENT
/// store API (`insert`, `enforceCapacity`), so they compile and FAIL today, before any new API
/// exists. Both survive to green unchanged (they touch only `insert`, `enforceCapacity`, and the
/// `last_seen_at` column), so the same tests turn green once fix-16 lands.
///   - E4 (`testInsertConflictThrowsAndDestroysNothing`): today `INSERT OR REPLACE` destroys the
///     older same-fingerprint row; fix-16 drops OR REPLACE so a collision throws instead.
///   - E6 (`testEvictionPicksLeastRecentlySeenNotFirstCaptured`): today eviction orders by
///     `captured_at`; fix-16 orders by `last_seen_at`.
final class ClipStoreDedupeRedTests: ClipStoreTestCase {
    private func makeTextItem(_ text: String, hash: Data, pinned: Bool = false) -> ClipItem {
        let bytes = Data(text.utf8)
        return ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .text,
            pinned: pinned,
            byteSize: bytes.count,
            contentHash: hash,
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
    }

    // SECURITY PIN (CLAUDE.md §6, data loss): no path may destroy a stored row as a side effect
    // of an insert. Today the UNIQUE `content_hash` + `INSERT OR REPLACE` silently deletes the
    // older same-fingerprint row (payloads cascade, pin lost, new UUID) -- a pinned secret
    // re-copied later becomes an unpinned, short-lived row. fix-16 drops OR REPLACE: a collision
    // throws a UNIQUE-constraint DatabaseError and the seeded row stays byte-intact.
    func testInsertConflictThrowsAndDestroysNothing() async throws {
        let hash = Data(repeating: 0xAB, count: 32)
        let first = makeTextItem("original pinned secret", hash: hash, pinned: true)
        try await store.insert(first)

        let second = makeTextItem("a different clip, same fingerprint", hash: hash)
        do {
            try await store.insert(second)
            XCTFail("a second insert on the UNIQUE content_hash must throw, never silently REPLACE the seeded row")
        } catch let error as DatabaseError {
            XCTAssertEqual(error.resultCode, .SQLITE_CONSTRAINT,
                           "a fingerprint collision surfaces as a UNIQUE-constraint error, not a destroy")
        }

        let rows = try await query.recent()
        XCTAssertTrue(rows.contains { $0.id == first.id },
                      "the originally-stored row must survive; OR REPLACE must not have deleted it")
        XCTAssertEqual(rows.first(where: { $0.id == first.id })?.pinned, true,
                       "the surviving row keeps its pin")
        XCTAssertFalse(rows.contains { $0.id == second.id },
                       "the colliding insert stored nothing")
    }

    // fix-16 C: capacity eviction must drop the least-recently-SEEN row, not the first-captured
    // one, so a frequently re-copied (bumped) row is never evicted as "oldest". Expressed pre-API
    // by setting `last_seen_at` directly (a bump is what would move it in production); the point
    // under test is the eviction ORDER BY, which today reads `captured_at` and must read
    // `last_seen_at`.
    func testEvictionPicksLeastRecentlySeenNotFirstCaptured() async throws {
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        let a = try await insertTextItem("first captured", capturedAt: base)
        let b = try await insertTextItem("middle", capturedAt: base.addingTimeInterval(1))
        let c = try await insertTextItem("last captured", capturedAt: base.addingTimeInterval(2))

        // A is the FIRST captured but the MOST recently seen (a later re-copy bumps last_seen_at).
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE items SET last_seen_at = ? WHERE id = ?",
                           arguments: [base.addingTimeInterval(100).timeIntervalSince1970, a.uuidString])
        }

        let evicted = try await store.enforceCapacity(maxItems: 2)

        XCTAssertEqual(evicted, [b],
                       "eviction drops the least recently seen row (B), not the bumped first-captured (A)")
        let rows = try await query.recent()
        XCTAssertTrue(rows.contains { $0.id == a }, "the bumped first-captured row survives eviction")
        XCTAssertTrue(rows.contains { $0.id == c })
        XCTAssertFalse(rows.contains { $0.id == b }, "the least recently seen row is the one evicted")
    }
}
