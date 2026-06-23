// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
@testable import CopyNestCore

/// The v2 `file_name` column (fix #9): a clip's display name persists through insert and
/// reads back on both the row (`recent`) and the detail (`fullPreview`). The shared
/// `ClipStoreTestCase` runs the real v1+v2 migrations over an in-memory DB, so this also
/// proves the migration adds the nullable column without breaking older NULL-name rows.
final class ClipStoreFileNameTests: ClipStoreTestCase {
    private func insertImage(fileName: String?) async throws -> UUID {
        let bytes = makeFakePNG()
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.png, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .image,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID),
            fileName: fileName
        )
        try await store.insert(item)
        return item.id
    }

    func testFileNameRoundTripsThroughRowAndDetail() async throws {
        let id = try await insertImage(fileName: "Screenshot 2026-06-22.png")

        let rows = try await query.recent()
        XCTAssertEqual(rows.first(where: { $0.id == id })?.fileName, "Screenshot 2026-06-22.png")

        let detail = try await query.fullPreview(for: id)
        XCTAssertEqual(detail?.fileName, "Screenshot 2026-06-22.png")
    }

    func testMissingFileNameReadsBackNil() async throws {
        // A clip stored with no name (a text clip, or an image captured before the name path)
        // reads back nil, proving the column is nullable and unset rows aren't synthesized.
        let id = try await insertTextItem("plain text")
        let rows = try await query.recent()
        XCTAssertNil(rows.first(where: { $0.id == id })?.fileName)
    }
}
#endif
