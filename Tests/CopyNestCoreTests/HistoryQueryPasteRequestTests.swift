// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// Covers `HistoryQuery.pasteRequest(for:)` (infra-02): decrypting a row's full content
/// for pasting, and flagging secrets `concealed` so the re-placed clipboard gets the
/// ConcealedType marker. Mirrors the preview-test harness (in-memory store, one shared
/// CryptoBox for the real seal -> store -> open round-trip).
final class HistoryQueryPasteRequestTests: ClipStoreTestCase {

    func testPlainTextRowDecryptsToOriginalContent() async throws {
        let id = try await insertTextItem("paste me", sourceBundleID: "com.example.editor")
        let result = try await query.pasteRequest(for: id)
        let request = try XCTUnwrap(result)

        XCTAssertEqual(request.plainText, "paste me")
        XCTAssertEqual(request.formats.count, 1)
        XCTAssertEqual(request.formats.first?.uti, PasteboardUTI.utf8PlainText)
        XCTAssertEqual(request.formats.first?.data, Data("paste me".utf8))
        XCTAssertEqual(request.sourceBundleID, "com.example.editor")
        XCTAssertFalse(request.concealed)
    }

    func testCredentialRowIsConcealedButStillDecrypts() async throws {
        // A credential is pasteable (the user chose it), but must be flagged concealed
        // so the downstream write marks it ConcealedType.
        let id = try await insertTextItem("ghp_secrettoken", primaryType: .credential)
        let result = try await query.pasteRequest(for: id)
        let request = try XCTUnwrap(result)

        XCTAssertTrue(request.concealed)
        XCTAssertEqual(request.plainText, "ghp_secrettoken")
    }

    func testRedactedRowIsConcealed() async throws {
        let id = try await insertTextItem("masked", primaryType: .text, redacted: true)
        let result = try await query.pasteRequest(for: id)
        let request = try XCTUnwrap(result)
        XCTAssertTrue(request.concealed)
    }

    func testCredentialShapedLabelIsConcealed() async throws {
        let id = try await insertTextItem("token", primaryType: .text, labels: [.githubPAT])
        let result = try await query.pasteRequest(for: id)
        let request = try XCTUnwrap(result)
        XCTAssertTrue(request.concealed)
    }

    func testMissingRowReturnsNil() async throws {
        let request = try await query.pasteRequest(for: UUID())
        XCTAssertNil(request)
    }

    // feature-09: pasting reproduces the ORIGINAL clip. An image row with attached OCR
    // text must paste only the image; the OCR derivative never reaches the pasteboard, in
    // any format. (Image bytes carry no inline plain text, so plainText stays nil.)
    func testPasteRequestExcludesOCRPayload() async throws {
        let imageBytes = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.png, storage: .inline(imageBytes), byteSize: imageBytes.count)],
            primaryType: .image,
            byteSize: imageBytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        let ocrText = "text recognized inside the image"
        let stored = try await store.attachOCRText(itemID: item.id, text: ocrText, now: Date())
        XCTAssertTrue(stored)

        let result = try await query.pasteRequest(for: item.id)
        let request = try XCTUnwrap(result)

        XCTAssertEqual(request.formats.map(\.uti), [PasteboardUTI.png], "only the real image UTI is pasted")
        XCTAssertFalse(request.formats.contains { $0.uti == PasteboardUTI.ocrText },
                       "the OCR derivative UTI never reaches the pasteboard")
        let ocrBytes = Data(ocrText.utf8)
        XCTAssertFalse(request.formats.contains { $0.data == ocrBytes },
                       "no pasted format carries the recognized text bytes")
        XCTAssertNil(request.plainText, "an image clip exposes no plain text on paste")
    }
}
