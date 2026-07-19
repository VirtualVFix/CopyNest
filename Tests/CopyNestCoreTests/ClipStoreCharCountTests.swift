// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// feature-17 Decision 1: the v4 `char_count` column (nullable INTEGER on `items`, same shape as
/// v2's `file_name`). Written at capture, read back by `recent()` as plain metadata -- no
/// decrypt, mirroring `ClipStoreFileNameTests`. NULL (an older row, or an image-only clip with
/// no plain-text representation) is a valid, expected value; the "nil renders the default 16"
/// rule lives in the render layer (CopyNestUI), not here.
final class ClipStoreCharCountTests: ClipStoreTestCase {
    private func insertImage(bytes: Data = Data([0, 1, 2, 3])) async throws -> UUID {
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.png, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .image,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    func testCharCountRoundTripsThroughRecent() async throws {
        let id = try await insertTextItem("hello world", charCount: 11)
        let rows = try await query.recent()
        XCTAssertEqual(rows.first(where: { $0.id == id })?.charCount, 11)
    }

    func testMissingCharCountReadsBackNil() async throws {
        // No charCount passed: an image-only clip, or any row captured before this column
        // existed. The migration adds a NULLABLE column, so an unset row must read back nil,
        // not a synthesized 0.
        let id = try await insertImage()
        let rows = try await query.recent()
        XCTAssertNil(rows.first(where: { $0.id == id })?.charCount)
    }

    func testCharCountDoesNotAffectPreviewOrMaskGate() async throws {
        // The column is metadata read only in recent()'s SELECT; it must never change what
        // previews or masks (feature-01's no-decrypt invariant for a masked row).
        let id = try await insertTextItem("a secret token", primaryType: .credential, charCount: 14)
        let rows = try await query.recent()
        let row = rows.first(where: { $0.id == id })
        XCTAssertEqual(row?.charCount, 14, "the count still round-trips for a masked row")
        XCTAssertEqual(row?.preview, "", "a credential's preview stays empty regardless of char_count")
    }

    func testMigrationV4IsRegistered() {
        XCTAssertTrue(store.appliedMigrationsThisLaunch.contains("v4"),
                      "a fresh in-memory DB must run the v4 char_count migration")
    }
}
