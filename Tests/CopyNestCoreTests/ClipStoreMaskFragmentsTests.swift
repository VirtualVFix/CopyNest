// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import GRDB
@testable import CopyNestCore

/// feature-17 (2026-07-05 revision): the v5 `mask_head`/`mask_tail` columns are stored metadata,
/// not a decrypt result -- these tests exercise the store-side lifecycle: migration, the
/// insert -> `recent()` round trip, the `touchLastSeen` dedupe-bump refresh, the style-downgrade
/// purge, and the panic-wipe invariant (a secret's fragments die with its row, no separate wipe
/// path needed since they live on `items` itself).
final class ClipStoreMaskFragmentsTests: ClipStoreTestCase {
    @discardableResult
    private func insertItem(
        _ text: String,
        primaryType: PrimaryType = .credential,
        charCount: Int? = nil,
        maskHead: String? = nil,
        maskTail: String? = nil,
        expiresAt: Date? = nil,
        capturedAt: Date = Date(),
        pinned: Bool = false
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: primaryType,
            capturedAt: capturedAt,
            expiresAt: expiresAt,
            pinned: pinned,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID),
            charCount: charCount,
            maskHead: maskHead,
            maskTail: maskTail
        )
        try await store.insert(item)
        return item.id
    }

    // MARK: - Migration

    func testV5MigrationIsRegistered() {
        XCTAssertTrue(store.appliedMigrationsThisLaunch.contains("v5"),
                      "a fresh in-memory DB must run the v5 mask_head/mask_tail migration")
    }

    // MARK: - insert -> recent() round trip

    func testInsertRoundTripsMaskHeadAndMaskTailThroughRecent() async throws {
        let id = try await insertItem("1234567890123456", charCount: 16, maskHead: "1234", maskTail: "3456")
        let row = try await query.recent().first(where: { $0.id == id })
        XCTAssertEqual(row?.maskHead, "1234")
        XCTAssertEqual(row?.maskTail, "3456")
    }

    func testInsertWithNoFragmentsRoundTripsNilNil() async throws {
        let id = try await insertItem("no fragments here", primaryType: .text)
        let row = try await query.recent().first(where: { $0.id == id })
        XCTAssertNil(row?.maskHead)
        XCTAssertNil(row?.maskTail)
    }

    // MARK: - touchLastSeen (dedupe bump)

    func testTouchLastSeenWritesCharCountAndMaskColumns() async throws {
        let bytes = Data("1234567890123456".utf8)
        let hash = Self.randomHash()
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .credential, byteSize: bytes.count, contentHash: hash,
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)

        try await store.touchLastSeen(hash: hash, charCount: 16, maskHead: "1234", maskTail: "3456")

        let row = try await query.recent().first(where: { $0.id == item.id })
        XCTAssertEqual(row?.charCount, 16)
        XCTAssertEqual(row?.maskHead, "1234")
        XCTAssertEqual(row?.maskTail, "3456")
    }

    // A bump under hideAll passes nil/nil (the capture side's storedFragments output for
    // .hideAll), which must NULL out any previously stored fragment -- purge-by-bump.
    func testTouchLastSeenWithNilArgumentsNullsOutExistingFragments() async throws {
        let hash = Self.randomHash()
        let id = try await insertItem("1234567890123456", charCount: 16, maskHead: "1234", maskTail: "3456")
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE items SET content_hash = ? WHERE id = ?", arguments: [hash, id.uuidString])
        }
        let before = try await rawMaskColumns(for: id)
        XCTAssertNotNil(before.head, "precondition: fragments are stored")

        try await store.touchLastSeen(hash: hash, charCount: 16, maskHead: nil, maskTail: nil)

        let after = try await rawMaskColumns(for: id)
        XCTAssertNil(after.head, "a hideAll-styled bump NULLs the columns")
        XCTAssertNil(after.tail)
    }

    // MARK: - clearMaskFragments (R4 style-downgrade purge)

    func testClearMaskFragmentsPurgesEveryRowWithStoredFragments() async throws {
        let a = try await insertItem("1234567890123456", charCount: 16, maskHead: "1234", maskTail: "3456")
        let b = try await insertItem("9876543210987654", charCount: 16, maskHead: "9876", maskTail: "7654")
        let untouched = try await insertItem("no fragments", primaryType: .text)

        try await store.clearMaskFragments()

        let rowA = try await rawMaskColumns(for: a)
        let rowB = try await rawMaskColumns(for: b)
        XCTAssertNil(rowA.head); XCTAssertNil(rowA.tail)
        XCTAssertNil(rowB.head); XCTAssertNil(rowB.tail)
        // A row with no fragments to begin with is untouched (still nil, trivially) and the call
        // must not throw or otherwise disturb it.
        let rowUntouched = try await rawMaskColumns(for: untouched)
        XCTAssertNil(rowUntouched.head); XCTAssertNil(rowUntouched.tail)
    }

    // fix-26: clearMaskFragments reports the number of rows it actually changed, the signal the
    // self-healing launch sweep (SecretMaskPolicy.reconcileStoredFragmentsAtLaunch) keys its
    // fact-only log on. The first sweep changes exactly the rows carrying a fragment; a second
    // sweep over the now-clean table changes nothing -- the idempotent no-op the every-launch
    // reconcile relies on to stay silent (never a count in the log, never noise).
    func testClearMaskFragmentsReturnsChangedRowCountAndIsIdempotent() async throws {
        try await insertItem("aaaabbbbccccdddd", charCount: 16, maskHead: "aaaa", maskTail: "dddd")
        try await insertItem("eeeeffffgggghhhh", charCount: 16, maskHead: "eeee", maskTail: "hhhh")
        try await insertItem("no fragments at all", primaryType: .text)   // never carried a fragment

        let firstRun = try await store.clearMaskFragments()
        XCTAssertEqual(firstRun, 2, "the first sweep changes exactly the two rows carrying fragments")

        let secondRun = try await store.clearMaskFragments()
        XCTAssertEqual(secondRun, 0, "a second sweep changes nothing: the idempotent no-op the launch sweep relies on")
    }

    // fix-26: a partial style can store a fragment on ONE side only -- storedFragments returns
    // head-only for a guard-legal showHead (8 <= n < 16) and tail-only for showTail (7 <= n < 16).
    // clearMaskFragments' WHERE `mask_head IS NOT NULL OR mask_tail IS NOT NULL` must count and
    // clear those single-sided rows too; an AND there would silently skip them, leaving a lone
    // plaintext fragment at rest under a hide-all launch sweep. Pins both OR arms independently.
    func testClearMaskFragmentsCountsAndClearsHeadOnlyAndTailOnlyRows() async throws {
        let headOnly = try await insertItem("aaaabbbbcccc", charCount: 12, maskHead: "aaaa", maskTail: nil)
        let tailOnly = try await insertItem("ddddeeeeffff", charCount: 12, maskHead: nil, maskTail: "fff")

        let changed = try await store.clearMaskFragments()
        XCTAssertEqual(changed, 2, "a head-only and a tail-only row each satisfy the OR and are both counted")

        let head = try await rawMaskColumns(for: headOnly)
        XCTAssertNil(head.head, "the lone head fragment is cleared, not left at rest")
        XCTAssertNil(head.tail)
        let tail = try await rawMaskColumns(for: tailOnly)
        XCTAssertNil(tail.tail, "the lone tail fragment is cleared, not left at rest")
        XCTAssertNil(tail.head)
    }

    func testClearMaskFragmentsLeavesCharCountAndPrimaryTypeUntouched() async throws {
        let id = try await insertItem("1234567890123456", charCount: 16, maskHead: "1234", maskTail: "3456")

        try await store.clearMaskFragments()

        let row = try await query.recent().first(where: { $0.id == id })
        XCTAssertEqual(row?.charCount, 16, "clearMaskFragments must not touch char_count")
        XCTAssertEqual(row?.primaryType, .credential, "clearMaskFragments must not touch primary_type")
    }

    // MARK: - Panic wipe: fragments live on items, so a full delete destroys them with the row

    func testDeleteAllDestroysRowsCarryingFragments() async throws {
        try await insertItem("1234567890123456", charCount: 16, maskHead: "1234", maskTail: "3456")

        try await store.deleteAll(preservePinned: false)

        let rows = try await query.recent()
        XCTAssertTrue(rows.isEmpty, "deleteAll destroys every row, fragments included")
    }

    func testDeleteSingleRowDestroysItsFragments() async throws {
        let id = try await insertItem("1234567890123456", charCount: 16, maskHead: "1234", maskTail: "3456")

        try await store.delete(id: id)

        let rows = try await query.recent()
        XCTAssertFalse(rows.contains { $0.id == id })
    }

    // R8.3 lists purgeExpired and enforceCapacity alongside deleteAll/delete as the wipe paths
    // that destroy fragments with the row. A fragment must never outlive its item.

    // An expired unpinned secret row is purged whole: the item row (mask columns included) AND its
    // ciphertext payload are gone -- the fragments cannot survive the row.
    func testPurgeExpiredDestroysRowCarryingFragments() async throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let id = try await insertItem("1234567890123456", charCount: 16, maskHead: "1234", maskTail: "3456",
                                      expiresAt: now.addingTimeInterval(-60)) // already expired, unpinned

        let purged = try await store.purgeExpired(now: now)

        XCTAssertTrue(purged.contains(id), "the expired secret row is reported purged")
        let itemGone = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM items WHERE id = ?", arguments: [id.uuidString]) ?? 0
        }
        XCTAssertEqual(itemGone, 0, "the item row (mask columns and all) is gone")
        let payloadGone = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM payloads WHERE item_id = ?", arguments: [id.uuidString]) ?? 0
        }
        XCTAssertEqual(payloadGone, 0, "the ciphertext is destroyed with the row: fragments never outlive it")
    }

    // Capacity eviction destroys the oldest unpinned rows, fragments included.
    func testEnforceCapacityEvictsRowCarryingFragments() async throws {
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        let old = try await insertItem("1234567890123456", charCount: 16, maskHead: "1234", maskTail: "3456",
                                       capturedAt: base)
        let new = try await insertItem("9876543210987654", charCount: 16, maskHead: "9876", maskTail: "7654",
                                       capturedAt: base.addingTimeInterval(10))

        let evicted = try await store.enforceCapacity(maxItems: 1)

        XCTAssertEqual(evicted, [old], "the oldest secret row is evicted")
        let oldGone = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM items WHERE id = ?", arguments: [old.uuidString]) ?? 0
        }
        XCTAssertEqual(oldGone, 0, "the evicted row's mask columns die with it")
        let survivor = try await rawMaskColumns(for: new)
        XCTAssertEqual(survivor.head, "9876", "the surviving row keeps its fragments")
    }

    // MARK: - clearMaskFragments interleaving (the purge is a one-shot, not a sticky mode)

    // clearMaskFragments only touches rows present at call time. A capture insert AFTER the purge
    // keeps its fragments; a row inserted BEFORE loses them. The ClipStore actor serializes both,
    // so either ordering ends in a single consistent state (no half-purged row).
    func testClearMaskFragmentsIsAOneShotAndDoesNotAffectLaterInserts() async throws {
        let before = try await insertItem("1234567890123456", charCount: 16, maskHead: "1234", maskTail: "3456")

        try await store.clearMaskFragments()
        // Insert-after-purge: this row must retain its fragments (the purge already ran).
        let after = try await insertItem("9876543210987654", charCount: 16, maskHead: "9876", maskTail: "7654")

        let beforeCols = try await rawMaskColumns(for: before)
        XCTAssertNil(beforeCols.head, "the pre-existing row was cleared")
        XCTAssertNil(beforeCols.tail)
        let afterCols = try await rawMaskColumns(for: after)
        XCTAssertEqual(afterCols.head, "9876", "a row inserted after the purge keeps its fragments")
        XCTAssertEqual(afterCols.tail, "7654")
    }

    // MARK: - Search index (R8.5): a secret row's stored fragments never reach indexableEntries

    // The mask columns are not in indexableEntries' SELECT, and a secret-shaped row is skipped
    // before any decrypt, so its fragments can never become searchable text. A plain row still
    // indexes (positive control), proving the exclusion is the credential shape, not a dead index.
    func testIndexableEntriesNeverSurfacesSecretRowMaskFragments() async throws {
        let secretID = try await insertItem("1234567890123456", primaryType: .credential,
                                            charCount: 16, maskHead: "1234", maskTail: "3456")
        let plainID = try await insertItem("an ordinary searchable note", primaryType: .text)

        let entries = try await query.indexableEntries()

        XCTAssertFalse(entries.contains { $0.id == secretID },
                       "a secret-shaped row contributes nothing to the search index")
        XCTAssertTrue(entries.contains { $0.id == plainID },
                      "a plain row still indexes (the exclusion is the secret shape, not a broken index)")
        for entry in entries {
            XCTAssertFalse(entry.text.contains("1234"), "no stored mask_head leaks into any index entry")
            XCTAssertFalse(entry.text.contains("3456"), "no stored mask_tail leaks into any index entry")
        }
    }

    // MARK: - Migration chain (existing-user upgrade path)

    // A brand-new DB applies the FULL ordered chain, v1 through v5. Pins the registration order and
    // catches a dropped or mis-ordered migration (the `.contains("v5")` pins don't).
    func testFreshDatabaseAppliesTheFullOrderedMigrationChain() {
        XCTAssertEqual(store.appliedMigrationsThisLaunch, ["v1", "v2", "v3", "v4", "v5"],
                       "a fresh DB applies every migration in registration order")
    }

    // A real pre-feature-17 database (schema stopped at v3, no char_count / mask columns) opened by
    // the current ClipStore applies ONLY the new migrations, in order, and then round-trips a
    // secret's fragments -- an existing user's history survives the upgrade.
    func testUpgradeFromPreV4DatabaseAppliesOnlyV4AndV5ThenRoundTrips() async throws {
        let path = NSTemporaryDirectory() + "copynest-mask-migration-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }

        // Seed the file with the pre-feature-17 schema: items (v1) + file_name (v2) + app_log (v3),
        // recorded in grdb_migrations as v1/v2/v3, but WITHOUT char_count/mask_head/mask_tail.
        do {
            let old = try DatabaseQueue(path: path)
            var seed = DatabaseMigrator()
            seed.registerMigration("v1") { db in
                try db.create(table: "items") { t in
                    t.column("id", .text).primaryKey()
                    t.column("captured_at", .double).notNull()
                    t.column("last_seen_at", .double).notNull()
                    t.column("expires_at", .double)
                    t.column("primary_type", .text).notNull()
                    t.column("source_bundle_id", .text)
                    t.column("source_app_name", .text)
                    t.column("source_device", .text).notNull()
                    t.column("pinned", .boolean).notNull().defaults(to: false)
                    t.column("redacted", .boolean).notNull().defaults(to: false)
                    t.column("byte_size", .integer).notNull()
                    t.column("content_hash", .blob).notNull().unique()
                    t.column("labels_json", .text).notNull()
                    t.column("key_id", .text).notNull()
                    t.column("cloud_state", .text).notNull()
                }
                try db.create(table: "payloads") { t in
                    t.column("item_id", .text).notNull().references("items", onDelete: .cascade)
                    t.column("uti", .text).notNull()
                    t.column("byte_size", .integer).notNull()
                    t.column("ciphertext", .blob)
                    t.column("blob_path", .text)
                    t.column("nonce", .blob)
                    t.column("tag", .blob)
                    t.check(sql: "(ciphertext IS NOT NULL AND nonce IS NOT NULL AND tag IS NOT NULL) OR (blob_path IS NOT NULL)")
                    t.primaryKey(["item_id", "uti"])
                }
            }
            seed.registerMigration("v2") { db in
                try db.alter(table: "items") { $0.add(column: "file_name", .text) }
            }
            seed.registerMigration("v3") { db in
                try db.create(table: "app_log") { t in
                    t.column("id", .text).primaryKey()
                    t.column("timestamp", .double).notNull()
                    t.column("level", .text).notNull()
                    t.column("category", .text).notNull()
                    t.column("source", .text).notNull()
                    t.column("message", .text).notNull()
                }
            }
            try seed.migrate(old)
        } // release the seed connection before ClipStore opens the same file

        let upgraded = try ClipStore(databasePath: path, crypto: crypto)
        XCTAssertEqual(upgraded.appliedMigrationsThisLaunch, ["v4", "v5"],
                       "only the un-applied migrations run, in order; v1-v3 are left as they were")

        let bytes = Data("1234567890123456".utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .credential, byteSize: bytes.count, contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID),
            charCount: 16, maskHead: "1234", maskTail: "3456"
        )
        try await upgraded.insert(item)
        let upgradedQuery = HistoryQuery(dbQueue: upgraded.dbQueue, crypto: crypto)
        let row = try await upgradedQuery.recent().first(where: { $0.id == item.id })
        XCTAssertEqual(row?.charCount, 16, "the new char_count column round-trips on the upgraded DB")
        XCTAssertEqual(row?.maskHead, "1234", "the new mask_head column round-trips on the upgraded DB")
        XCTAssertEqual(row?.maskTail, "3456")
    }
}
