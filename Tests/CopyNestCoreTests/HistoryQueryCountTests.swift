// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import GRDB
@testable import CopyNestCore

/// ui-08: `HistoryQuery.count(now:)` is the menu-bar header's source. It carries the SAME
/// `notExpiredCondition` visibility gate `recent()` uses (the seventh carrier), so the
/// header counts exactly the rows the panel would show: expired-unpinned excluded,
/// pinned-past-TTL still counted. It is metadata-only -- a `COUNT(*)` over `items`, no
/// payload read, no decrypt -- so it can never over-report or leak an expired secret's
/// existence. The count-matches-visible invariant is the security point (the header must
/// not claim a row the gate hides), asserted directly against `recent`. Injected `now`,
/// no sleeps.
final class HistoryQueryCountTests: ClipStoreTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    // 1. N rows with no TTL: count == N, and equals recent().count (the same gate, the
    // same instant -> the header can never disagree with the list).
    func testCountMatchesVisibleRows() async throws {
        try await insertTextItem("one")
        try await insertTextItem("two")
        try await insertTextItem("three")

        let count = try await query.count(now: now)
        let visible = try await query.recent(now: now).count
        XCTAssertEqual(count, 3, "every non-expiring row is counted")
        XCTAssertEqual(count, visible, "count must match exactly what recent would show")
    }

    // 2. An expired unpinned row is NOT counted -- the gate, same as recent. The header
    // must never report a row the panel hides.
    func testCountExcludesExpiredUnpinned() async throws {
        try await insertTextItem("live")
        try await insertTextItem("expired", expiresAt: now.addingTimeInterval(-60))

        let count = try await query.count(now: now)
        let visible = try await query.recent(now: now).count
        XCTAssertEqual(count, 1, "the expired unpinned row is excluded from the count")
        XCTAssertEqual(count, visible, "count tracks the gated recent set")
    }

    // 3. A pinned row past its TTL IS counted: the pin exemption ("keep past TTL") holds
    // for the header too, exactly as it does for recent.
    func testCountIncludesPinnedPastTTL() async throws {
        try await insertTextItem("live")
        try await insertTextItem("pinned past ttl", expiresAt: now.addingTimeInterval(-60), pinned: true)

        let count = try await query.count(now: now)
        let visible = try await query.recent(now: now).count
        XCTAssertEqual(count, 2, "a pinned row survives its TTL and is still counted")
        XCTAssertEqual(count, visible, "count tracks the gated recent set, pin exemption included")
    }

    // 4. Metadata-only: a credential-only store counts correctly with no decrypt (the SQL
    // has no payload join -- review-verified), and an empty store returns 0, never nil.
    func testCountIsMetadataOnly() async throws {
        let empty = try await query.count(now: now)
        XCTAssertEqual(empty, 0, "an empty store counts 0, not nil")

        try await insertTextItem("ghp_secrettoken000000000000000000000000", primaryType: .credential)
        try await insertTextItem("sk-anothersecret00000000000000000000000", primaryType: .credential)

        let count = try await query.count(now: now)
        let visible = try await query.recent(now: now).count
        XCTAssertEqual(count, 2, "credential rows count by metadata alone, no payload read")
        XCTAssertEqual(count, visible,
                       "even a secret-only store: the header matches the gated visible set")
    }

    // MARK: - fix-10: recent(limit: 0) is the popover's zero-decrypt path when locked

    // 5. `HistoryQuery` holds a concrete `CryptoBox` (no injectable spy seam), so a decrypt-count
    // proof can't be mechanical. `recent(limit:)` only decrypts a preview per FETCHED row
    // (`previewText` runs inside the row-mapping loop, never before it), so a `LIMIT 0` fetches
    // zero rows and therefore performs zero decrypts. This pins that structurally against a
    // POPULATED store (including a credential row, so a locked popover can't even glimpse that
    // one exists): `PopoverLockPolicy.recentFetchLimit(isLocked: true, configured:)` always
    // returns 0, and this proves 0 really means "nothing comes back," not just "nothing shown."
    func testRecentWithZeroLimitReturnsNothingFromAPopulatedStore() async throws {
        try await insertTextItem("one")
        try await insertTextItem("two")
        try await insertTextItem("ghp_secrettoken000000000000000000000000", primaryType: .credential)

        let zeroLimit = try await query.recent(limit: 0, now: now)
        XCTAssertTrue(zeroLimit.isEmpty, "a 0 limit returns no rows at all, the popover's locked feed")

        let unlimited = try await query.recent(now: now)
        XCTAssertEqual(unlimited.count, 3, "precondition: the store really has rows to hide")
    }
}
