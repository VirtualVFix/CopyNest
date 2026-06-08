// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// Covers `HistoryQuery.recent(...)` populating `HistoryRow.preview` (feature-01).
/// The central security invariant under test: a secret-shaped row is NEVER decrypted
/// for preview. The helpers are `private static`, so every case drives the public
/// `recent(...)` surface and asserts on `row.preview`.
final class HistoryQueryPreviewTests: XCTestCase {
    /// One CryptoBox shared between the store (seals) and the query (opens). The shared
    /// key is what lets `open` succeed; a fresh box per side would fail to decrypt.
    private var crypto: CryptoBox!
    private var store: ClipStore!
    private var query: HistoryQuery!

    override func setUpWithError() throws {
        crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        // ":memory:" keeps the round-trip real (seal -> store -> open) while never
        // letting plaintext touch disk during the test.
        store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
    }

    override func tearDown() {
        query = nil
        store = nil
        crypto = nil
    }

    // MARK: - Helpers

    /// Inserts a single-payload text item. `content_hash` is UNIQUE, so each call gets a
    /// distinct random hash; otherwise INSERT OR REPLACE would collapse rows.
    @discardableResult
    private func insertTextItem(
        _ text: String,
        primaryType: PrimaryType = .text,
        redacted: Bool = false,
        labels: Set<ClassifierLabel> = []
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: primaryType,
            redacted: redacted,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            classifierLabels: labels,
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    private static func randomHash() -> Data {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
    }

    /// The lone row from a freshly inserted single item.
    private func soleRow() async throws -> HistoryRow {
        let rows = try await query.recent()
        XCTAssertEqual(rows.count, 1, "expected exactly one inserted row")
        return try XCTUnwrap(rows.first)
    }

    // MARK: - 1. Happy path

    func testPlainTextRowYieldsRealSnippet() async throws {
        try await insertTextItem("hello world")
        let row = try await soleRow()
        XCTAssertEqual(row.preview, "hello world")
    }

    // MARK: - 2. Credential row never decrypts

    func testCredentialRowYieldsEmptyPreview() async throws {
        // The payload itself decrypts fine when opened directly; the ONLY thing keeping
        // its plaintext off-screen is that the mask gate runs before any decrypt.
        try await insertTextItem("ghp_supersecrettokenvalue1234567890ABCD", primaryType: .credential)
        let row = try await soleRow()
        XCTAssertEqual(row.primaryType, .credential)
        XCTAssertTrue(row.preview.isEmpty, "a .credential row must never expose decrypted plaintext")
    }

    // MARK: - 3. redacted flag honored independently of primaryType

    func testRedactedRowYieldsEmptyPreview() async throws {
        try await insertTextItem("visible-looking text", primaryType: .text, redacted: true)
        let row = try await soleRow()
        XCTAssertTrue(row.redacted)
        XCTAssertTrue(row.preview.isEmpty, "a redacted row must stay masked")
    }

    // MARK: - 4. Credential-shaped label masks even when primaryType is not .credential

    func testCredentialShapedLabelMasksEvenIfPrimaryNotCredential() async throws {
        // .githubPAT is credential-shape (ClassifierLabel.isCredentialShape == true). Even
        // with primaryType .text, the label gate must mask a mis-promoted secret.
        XCTAssertTrue(ClassifierLabel.githubPAT.isCredentialShape)
        try await insertTextItem("ghp_anotherleakytoken000000000000000000", primaryType: .text, labels: [.githubPAT])
        let row = try await soleRow()
        XCTAssertEqual(row.primaryType, .text)
        XCTAssertTrue(row.preview.isEmpty, "a credential-shaped label must mask even on a non-credential row")
    }

    // MARK: - 5. Snippet capped at the 140-char budget

    func testSnippetIsCappedAtBudget() async throws {
        let long = String(repeating: "a", count: 1000)
        try await insertTextItem(long)
        let row = try await soleRow()
        XCTAssertEqual(row.preview.count, 140, "preview must be capped at the 140-grapheme budget")
    }

    // MARK: - 6. Multi-line / multi-space collapses to a single line

    func testSnippetCollapsesWhitespaceToSingleLine() async throws {
        try await insertTextItem("line1\n\n  line2\ttab")
        let row = try await soleRow()
        XCTAssertEqual(row.preview, "line1 line2 tab")
        XCTAssertFalse(row.preview.contains("\n"), "preview must be single-line")
        XCTAssertFalse(row.preview.contains("\t"), "preview must not contain tabs")
    }

    // MARK: - 7. Decrypt failure degrades to "" and never throws/crashes

    func testDecryptFailureYieldsEmptyNotCrash() async throws {
        let id = try await insertTextItem("this will be corrupted")
        // Tamper with the stored ciphertext so AES.GCM.open fails. The CHECK constraint
        // requires ciphertext/nonce/tag all non-null, so we overwrite with garbage bytes
        // (not NULL) to keep the row valid while breaking the GCM tag.
        try await store.dbQueue.write { db in
            try db.execute(
                sql: "UPDATE payloads SET ciphertext = ? WHERE item_id = ? AND uti = ?",
                arguments: [Data(repeating: 0xFF, count: 16), id.uuidString, PasteboardUTI.utf8PlainText]
            )
        }

        // Must not throw out of recent(); the corrupt row degrades to an empty preview.
        let rows = try await query.recent()
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.preview.isEmpty, "a decrypt failure must degrade to an empty preview, not crash")
    }

    // MARK: - 8. No plain-text payload (image-only) yields ""

    func testNoPlainTextPayloadYieldsEmpty() async throws {
        // An image-only clip: the sole payload UTI is png, so the plain-text SELECT misses.
        let bytes = Data([0x89, 0x50, 0x4E, 0x47]) // PNG magic bytes, stand-in image data
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.png, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .image,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)

        let row = try await soleRow()
        XCTAssertEqual(row.primaryType, .image)
        XCTAssertTrue(row.preview.isEmpty, "an item with no plain-text payload must have an empty preview")
    }

    // MARK: - 9. Empty / whitespace-only content yields ""

    func testWhitespaceOnlyPayloadYieldsEmpty() async throws {
        try await insertTextItem("   \n\t  ")
        let row = try await soleRow()
        XCTAssertTrue(row.preview.isEmpty, "whitespace-only content must normalize to an empty preview")
    }

    func testEmptyPayloadYieldsEmpty() async throws {
        try await insertTextItem("")
        let row = try await soleRow()
        XCTAssertTrue(row.preview.isEmpty, "empty content must yield an empty preview")
    }

    // MARK: - Non-credential PII is previewed (guards against an over-broad mask gate)

    func testNonCredentialPiiIsPreviewed() async throws {
        // .email is NOT credential-shape; tagged PII stays visible per design §6.3.
        XCTAssertFalse(ClassifierLabel.email.isCredentialShape)
        try await insertTextItem("user@example.com", primaryType: .text, labels: [.email])
        let row = try await soleRow()
        XCTAssertEqual(row.preview, "user@example.com", "non-credential PII must remain previewable")
    }

    // MARK: - Multi-UTI item previews from the plain-text payload only

    func testMultiUtiItemPreviewsOnlyPlainText() async throws {
        // One item carrying plain-text + rtf + html. The preview SELECT filters on
        // uti = utf8PlainText, so the rtf/html bytes must never reach the snippet.
        let plain = Data("plain snippet".utf8)
        let rtf = Data("RTF-BYTES-SHOULD-NOT-APPEAR".utf8)
        let html = Data("<html>HTML-SHOULD-NOT-APPEAR</html>".utf8)
        let item = ClipItem(
            contentRefs: [
                ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(plain), byteSize: plain.count),
                ContentRef(uti: PasteboardUTI.rtf, storage: .inline(rtf), byteSize: rtf.count),
                ContentRef(uti: PasteboardUTI.html, storage: .inline(html), byteSize: html.count),
            ],
            primaryType: .text,
            byteSize: plain.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)

        let row = try await soleRow()
        XCTAssertEqual(row.preview, "plain snippet", "preview must come from the plain-text payload")
        XCTAssertFalse(row.preview.contains("RTF"), "rtf bytes must never reach the preview")
        XCTAssertFalse(row.preview.contains("HTML"), "html bytes must never reach the preview")
    }
}
