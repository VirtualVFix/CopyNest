// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// Covers the image-preview decrypt path added for the row thumbnail + detail pane:
/// `HistoryQuery.fullPreview` returning a `.image` body and `HistoryQuery.imagePayload`.
/// This is a THIRD decrypt-for-display surface, so the same gate ordering that protects the
/// text preview must protect it: the expiry gate and the mask gate run BEFORE any ciphertext
/// SELECT, so an expired or secret-shaped image yields nothing and is never decrypted. A fixed
/// `now` keeps every case clock-independent. Bytes are compared raw (decode is the UI layer's).
final class HistoryQueryImagePreviewTests: ClipStoreTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    @discardableResult
    private func insertImageItem(
        png: Data? = nil,
        tiff: Data? = nil,
        primaryType: PrimaryType = .image,
        redacted: Bool = false,
        labels: Set<ClassifierLabel> = [],
        expiresAt: Date? = nil,
        pinned: Bool = false
    ) async throws -> UUID {
        var refs: [ContentRef] = []
        if let png { refs.append(ContentRef(uti: PasteboardUTI.png, storage: .inline(png), byteSize: png.count)) }
        if let tiff { refs.append(ContentRef(uti: PasteboardUTI.tiff, storage: .inline(tiff), byteSize: tiff.count)) }
        let total = refs.reduce(0) { $0 + $1.byteSize }
        let item = ClipItem(
            contentRefs: refs,
            primaryType: primaryType,
            expiresAt: expiresAt,
            pinned: pinned,
            redacted: redacted,
            byteSize: total,
            contentHash: Self.randomHash(),
            classifierLabels: labels,
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    private func loadDetail(for id: UUID) async throws -> ItemDetail {
        let result = try await query.fullPreview(for: id, now: now)
        return try XCTUnwrap(result, "expected a detail for the inserted row")
    }

    // MARK: - 1. An image clip previews its bytes (detail pane)

    func testImageRowFullPreviewReturnsImageBytes() async throws {
        let png = Data("PNG-BYTES-AAA".utf8)
        let id = try await insertImageItem(png: png)
        let detail = try await loadDetail(for: id)
        XCTAssertEqual(detail.body, .image(png), "an image clip previews its decrypted bytes")
    }

    // MARK: - 2. PNG is preferred over TIFF (the screenshot case: both present)

    func testImagePreviewPrefersPNGOverTIFF() async throws {
        let png = Data("PNG-small".utf8)
        let tiff = Data("TIFF-huge-but-present".utf8)
        let id = try await insertImageItem(png: png, tiff: tiff)
        let bytes = try await query.imagePayload(for: id, now: now)
        XCTAssertEqual(bytes, png, "PNG decodes faster/smaller: prefer it over the TIFF sibling")
        let detail = try await loadDetail(for: id)
        XCTAssertEqual(detail.body, .image(png))
    }

    // MARK: - 3. TIFF-only image still previews (no PNG sibling)

    func testTIFFOnlyImagePreviews() async throws {
        let tiff = Data("TIFF-only".utf8)
        let id = try await insertImageItem(tiff: tiff)
        let bytes = try await query.imagePayload(for: id, now: now)
        XCTAssertEqual(bytes, tiff)
    }

    // MARK: - 4. SECURITY: a credential-typed image masks and yields NO bytes

    func testCredentialImageMasksAndYieldsNoBytes() async throws {
        let png = Data("SECRET-SCREENSHOT".utf8)
        let id = try await insertImageItem(png: png, primaryType: .credential)
        let detail = try await loadDetail(for: id)
        XCTAssertEqual(detail.body, .masked, "a secret-shaped image must mask, never preview")
        let bytes = try await query.imagePayload(for: id, now: now)
        XCTAssertNil(bytes, "imagePayload must return nil for a masked row: the mask gate runs before any decrypt")
    }

    // MARK: - 4b. SECURITY: the redacted flag masks an image too

    func testRedactedImageMasksAndYieldsNoBytes() async throws {
        let png = Data("REDACTED-SHOT".utf8)
        let id = try await insertImageItem(png: png, redacted: true)
        let detail = try await loadDetail(for: id)
        XCTAssertEqual(detail.body, .masked)
        let bytes = try await query.imagePayload(for: id, now: now)
        XCTAssertNil(bytes)
    }

    // MARK: - 5. Expiry gate: an expired unpinned image yields nil before any decrypt

    func testExpiredImageYieldsNil() async throws {
        let png = Data("EXPIRED-SHOT".utf8)
        let id = try await insertImageItem(png: png, expiresAt: now.addingTimeInterval(-60))
        let detail = try await query.fullPreview(for: id, now: now)
        XCTAssertNil(detail, "expired unpinned: no detail")
        let bytes = try await query.imagePayload(for: id, now: now)
        XCTAssertNil(bytes, "expired unpinned: no image bytes")
    }

    // MARK: - 6. A corrupted image payload degrades (no crash); body is not .image

    func testCorruptedImagePayloadDegrades() async throws {
        let png = Data("PNG-WILL-CORRUPT".utf8)
        let id = try await insertImageItem(png: png)
        try await store.dbQueue.write { db in
            try db.execute(
                sql: "UPDATE payloads SET ciphertext = ? WHERE item_id = ? AND uti = ?",
                arguments: [Data(repeating: 0xFF, count: 16), id.uuidString, PasteboardUTI.png]
            )
        }
        let bytes = try await query.imagePayload(for: id, now: now)
        XCTAssertNil(bytes, "a failed decrypt yields nil, not a crash")
        let detail = try await loadDetail(for: id)
        XCTAssertEqual(detail.body, .text(""), "no decodable image -> degrade to an empty body, never a partial .image")
    }

    // MARK: - 7. The OCR derivative is never chosen as the image payload

    func testImagePayloadExcludesOCRDerivative() async throws {
        let png = Data("REAL-PNG".utf8)
        let id = try await insertImageItem(png: png)
        _ = try await store.attachOCRText(itemID: id, text: "ocr words", now: now)
        let bytes = try await query.imagePayload(for: id, now: now)
        XCTAssertEqual(bytes, png, "the internal OCR text payload is never returned as the image preview")
    }
}
