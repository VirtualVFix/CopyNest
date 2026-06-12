// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// Covers `HistoryQuery.fullPreview(for:now:)` (ui-05), the pane/peek read model. This
/// is the security core of the preview pane: it is the SECOND decrypt-for-display
/// surface (beyond paste), so a bug in its gate ordering would leak on selection. Each
/// case pins one ordering property the implementation depends on:
///   - expiry gate runs FIRST, before any metadata read or decrypt (fix-02),
///   - the mask gate runs BEFORE any ciphertext SELECT / decrypt (feature-01), so a
///     secret-shaped row returns `body == .masked` carrying NO content,
///   - the format list is a metadata-only read (no ciphertext column), present even on
///     a masked row,
///   - a non-secret row decrypts to the FULL, un-capped, newline-preserving text.
/// Parallels `HistoryQueryPreviewTests` (the row preview) and the `pasteRequest` expiry
/// pair in `HistoryQueryExpiryTests`. A fixed `now` keeps every case clock-independent.
final class HistoryQueryFullPreviewTests: ClipStoreTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    /// The detail for a freshly inserted single item, asserting the row was found.
    private func loadDetail(for id: UUID) async throws -> ItemDetail {
        let result = try await query.fullPreview(for: id, now: now)
        return try XCTUnwrap(result, "expected a detail for the inserted row")
    }

    // MARK: - 1. A non-secret row returns the FULL, un-capped, multi-line text

    func testPlainRowFullPreviewReturnsFullUncappedText() async throws {
        // >140 chars (past the row preview's cap) with newlines (which the row preview
        // collapses). The pane must do NEITHER: full bytes, newlines preserved.
        let full = String(repeating: "a", count: 200) + "\nsecond line\nthird line"
        let id = try await insertTextItem(full)

        let detail = try await loadDetail(for: id)

        XCTAssertEqual(detail.body, .text(full), "the pane must return the full plaintext verbatim")
        guard case .text(let text) = detail.body else { return XCTFail("expected a text body") }
        XCTAssertGreaterThan(text.count, 140, "no 140-char cap, unlike row.preview")
        XCTAssertTrue(text.contains("\n"), "newlines must be preserved, unlike row.preview's collapse")
    }

    // MARK: - 2. A credential row decrypts NOTHING and masks

    func testCredentialRowFullPreviewMasksNoDecrypt() async throws {
        // The payload decrypts fine if opened directly; the ONLY thing keeping its
        // plaintext out of the detail is the mask gate running before any decrypt.
        let token = "ghp_supersecrettokenvalue1234567890ABCD"
        let id = try await insertTextItem(token, primaryType: .credential)

        let detail = try await loadDetail(for: id)

        XCTAssertEqual(detail.body, .masked, "a credential must return a masked body, never content")
        // Belt and braces: the token string must appear NOWHERE in the returned detail.
        if case .text(let leaked) = detail.body {
            XCTAssertFalse(leaked.contains(token), "a credential body must carry no plaintext")
        }
        XCTAssertFalse(detail.formats.contains { $0.uti.contains(token) }, "the token must not leak via metadata")
    }

    // MARK: - 3. The redacted flag masks independent of type

    func testRedactedRowFullPreviewMasks() async throws {
        let id = try await insertTextItem("visible-looking text", primaryType: .text, redacted: true)
        let detail = try await loadDetail(for: id)
        XCTAssertEqual(detail.body, .masked, "a redacted row must mask regardless of primaryType")
    }

    // MARK: - 4. A credential-shaped label masks a mis-promoted secret

    func testCredentialShapedLabelFullPreviewMasks() async throws {
        // .githubPAT is credential-shape; the label gate must mask even when primaryType
        // is .text (the mis-promoted-secret guard, mirroring the row preview test).
        XCTAssertTrue(ClassifierLabel.githubPAT.isCredentialShape)
        let id = try await insertTextItem("ghp_anotherleakytoken000000000000000000", primaryType: .text, labels: [.githubPAT])
        let detail = try await loadDetail(for: id)
        XCTAssertEqual(detail.body, .masked, "a credential-shaped label must mask even on a non-credential row")
    }

    // MARK: - 5. The format list is a metadata read (no decrypt), present even when masked

    func testFullPreviewListsFormatsFromMetadata() async throws {
        // A multi-UTI item: plain text + rtf. The format list SELECT names only
        // (uti, byte_size), so both UTIs and their sizes appear without any decrypt.
        let plain = Data("plain body".utf8)
        let rtf = Data("RTF-BYTES".utf8)
        let item = ClipItem(
            contentRefs: [
                ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(plain), byteSize: plain.count),
                ContentRef(uti: PasteboardUTI.rtf, storage: .inline(rtf), byteSize: rtf.count),
            ],
            primaryType: .text,
            byteSize: plain.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)

        let detail = try await loadDetail(for: item.id)

        let byUTI = Dictionary(uniqueKeysWithValues: detail.formats.map { ($0.uti, $0.byteSize) })
        XCTAssertEqual(byUTI[PasteboardUTI.utf8PlainText], plain.count, "plain-text UTI + byte size from metadata")
        XCTAssertEqual(byUTI[PasteboardUTI.rtf], rtf.count, "rtf UTI + byte size from metadata")

        // The same metadata read must survive the mask gate: a secret still lists its
        // formats (provenance), it just never decrypts the body.
        let secretID = try await insertTextItem("ghp_secrettokenvalue000000000000000000", primaryType: .credential)
        let maskedDetail = try await loadDetail(for: secretID)
        XCTAssertEqual(maskedDetail.body, .masked)
        XCTAssertEqual(maskedDetail.formats.map(\.uti), [PasteboardUTI.utf8PlainText], "metadata survives the mask")
    }

    // MARK: - 6. A tampered ciphertext degrades to an empty body, never throws

    func testFullPreviewDecryptFailureDegrades() async throws {
        let id = try await insertTextItem("this will be corrupted")
        // Overwrite the ciphertext with garbage (non-null, so the CHECK constraint holds)
        // to break the GCM tag, exactly as the row-preview tamper test does.
        try await store.dbQueue.write { db in
            try db.execute(
                sql: "UPDATE payloads SET ciphertext = ? WHERE item_id = ? AND uti = ?",
                arguments: [Data(repeating: 0xFF, count: 16), id.uuidString, PasteboardUTI.utf8PlainText]
            )
        }

        // Must not throw out of fullPreview(); the failed decrypt degrades to "".
        let detail = try await loadDetail(for: id)
        XCTAssertEqual(detail.body, .text(""), "a decrypt failure must degrade to an empty body, not throw")
    }

    // MARK: - 7. A missing row returns nil

    func testFullPreviewMissingRowReturnsNil() async throws {
        let result = try await query.fullPreview(for: UUID(), now: now)
        XCTAssertNil(result, "a row that does not exist yields nil")
    }

    // MARK: - 8. fix-02 gate: an expired unpinned row returns nil BEFORE any decrypt

    func testFullPreviewReturnsNilForExpiredUnpinnedRow() async throws {
        // Mirrors testPasteRequestReturnsNilForExpiredUnpinnedRow: the expiry gate is in
        // the items WHERE clause, so nil comes back before metadata or decrypt. Fixed
        // `now`, so the assertion is about the gate, not the wall clock.
        let id = try await insertTextItem("expired", expiresAt: now.addingTimeInterval(-60))
        let result = try await query.fullPreview(for: id, now: now)
        XCTAssertNil(result, "an expired unpinned row is not previewable: nil before any decrypt")
    }

    // MARK: - 9. Pin is the explicit keep: an expired PINNED row still previews

    func testFullPreviewStillWorksForExpiredPinnedRow() async throws {
        let id = try await insertTextItem("pinned past TTL", expiresAt: now.addingTimeInterval(-60), pinned: true)
        let detail = try await loadDetail(for: id)
        XCTAssertEqual(detail.body, .text("pinned past TTL"), "a pinned row previews past its TTL by design")
    }

    // MARK: - 10. feature-09: the OCR derivative is not a pasteboard format the user copied

    func testDetailFormatsExcludeOCRPayload() async throws {
        // An image row with attached OCR text: the detail lists only the formats the user
        // actually copied (the PNG), never the internal OCR payload.
        let imageBytes = Data("PNGDATA".utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.png, storage: .inline(imageBytes), byteSize: imageBytes.count)],
            primaryType: .image,
            byteSize: imageBytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        let stored = try await store.attachOCRText(itemID: item.id, text: "recognized words", now: now)
        XCTAssertTrue(stored)

        let detail = try await loadDetail(for: item.id)

        XCTAssertEqual(detail.formats.map(\.uti), [PasteboardUTI.png], "only the copied pasteboard format is listed")
        XCTAssertFalse(detail.formats.contains { $0.uti == PasteboardUTI.ocrText },
                       "the internal OCR payload is never disclosed in the detail's format list")
    }
}
