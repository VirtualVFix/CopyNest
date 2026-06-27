// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// Covers `ClipStore.attachOCRText` (feature-09): the post-capture attach of recognized
/// image text as a second, encrypted `payloads` row under the private `ai.copynest.ocr-text`
/// UTI. The security core is the at-rest proof (the ciphertext column never holds the
/// plaintext) and the fifth-`notExpiredCondition`-carrier proof (a dead/expired-unpinned
/// row gets no new ciphertext). Rides `ClipStoreTestCase`: a real in-memory ClipStore with
/// one shared CryptoBox, so seal -> store -> open is genuine. A fixed `now` keeps every
/// case clock-independent.
final class ClipStoreOCRTests: ClipStoreTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    /// Inserts an image-only row (PNG payload, no plain-text UTI), the only shape that is
    /// an OCR candidate. Returns its id so the test can attach OCR text to it.
    @discardableResult
    private func insertImageItem(expiresAt: Date? = nil, pinned: Bool = false) async throws -> UUID {
        let bytes = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.png, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .image,
            expiresAt: expiresAt,
            pinned: pinned,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    /// Reads the raw OCR payload row straight from the database (no decrypt), so the test
    /// can prove the ciphertext column does NOT hold the plaintext bytes.
    private func rawOCRPayloadRow(for id: UUID) async throws -> (ciphertext: Data, nonce: Data, tag: Data, byteSize: Int)? {
        try await store.dbQueue.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT ciphertext, nonce, tag, byte_size FROM payloads WHERE item_id = ? AND uti = ?",
                arguments: [id.uuidString, PasteboardUTI.ocrText]
            ) else { return nil }
            guard
                let ciphertext = row["ciphertext"] as Data?,
                let nonce = row["nonce"] as Data?,
                let tag = row["tag"] as Data?
            else { return nil }
            return (ciphertext, nonce, tag, row["byte_size"])
        }
    }

    private func ocrPayloadCount(for id: UUID) async throws -> Int {
        try await store.dbQueue.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM payloads WHERE item_id = ? AND uti = ?",
                arguments: [id.uuidString, PasteboardUTI.ocrText]
            ) ?? 0
        }
    }

    // 1. The encrypted-at-rest proof. Attach to a live image row, then read the raw payload:
    // the UTI is the private OCR UTI, the ciphertext does NOT contain the plaintext bytes,
    // nonce/tag are present, and decrypting with the id+uti AAD round-trips the exact text.
    func testAttachStoresEncryptedPayloadUnderOCRUTI() async throws {
        let secretLooking = "the only readable text on this Mac"
        let id = try await insertImageItem()

        let stored = try await store.attachOCRText(itemID: id, text: secretLooking, now: now)
        XCTAssertTrue(stored, "attach to a live row returns true")

        let raw = try await rawOCRPayloadRow(for: id)
        let payload = try XCTUnwrap(raw, "the OCR payload row exists under the private UTI")
        XCTAssertFalse(payload.ciphertext.isEmpty, "ciphertext is present")
        XCTAssertFalse(payload.nonce.isEmpty, "nonce is present")
        XCTAssertFalse(payload.tag.isEmpty, "tag is present")
        // The point: the stored ciphertext is NOT the plaintext. A naive substring search
        // for the recognized text must miss the at-rest bytes entirely.
        let plaintextBytes = Data(secretLooking.utf8)
        XCTAssertNil(payload.ciphertext.range(of: plaintextBytes),
                     "the recognized text never appears in plaintext at rest")
        XCTAssertEqual(payload.byteSize, plaintextBytes.count, "byte_size records the plaintext length")

        // And it round-trips: open with the SAME id+uti AAD the store sealed under.
        let aad = Data(id.uuidString.utf8) + Data(PasteboardUTI.ocrText.utf8)
        let sealed = SealedPayload(ciphertext: payload.ciphertext, nonce: payload.nonce, tag: payload.tag, keyID: crypto.keyID)
        let opened = try crypto.open(sealed, aad: aad)
        XCTAssertEqual(String(data: opened, encoding: .utf8), secretLooking, "the standard AAD round-trips the exact text")
    }

    // 2. A missing row: attach to a random UUID returns false and stores nothing.
    func testAttachReturnsFalseForMissingRow() async throws {
        let ghost = UUID()
        let stored = try await store.attachOCRText(itemID: ghost, text: "nope", now: now)
        XCTAssertFalse(stored, "attach to a non-existent row returns false")

        let total = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM payloads WHERE uti = ?", arguments: [PasteboardUTI.ocrText]) ?? -1
        }
        XCTAssertEqual(total, 0, "nothing is stored for a missing row")
    }

    // 3. The fifth-carrier proof: an expired UNPINNED row refuses the attach (false) and
    // stores nothing. OCR completes after capture, so a row can die mid-recognition; a dead
    // row gets no new ciphertext.
    func testAttachReturnsFalseForExpiredUnpinnedRow() async throws {
        let id = try await insertImageItem(expiresAt: now.addingTimeInterval(-60))
        let stored = try await store.attachOCRText(itemID: id, text: "should not store", now: now)
        XCTAssertFalse(stored, "an expired unpinned row refuses the attach (notExpiredCondition)")

        let count = try await ocrPayloadCount(for: id)
        XCTAssertEqual(count, 0, "nothing is stored for an expired unpinned row")
    }

    // 4. Pin is the explicit "keep past TTL", honored by attachOCRText like every other
    // notExpiredCondition carrier: an expired PINNED row still accepts the attach.
    func testAttachSucceedsForExpiredPinnedRow() async throws {
        let id = try await insertImageItem(expiresAt: now.addingTimeInterval(-60), pinned: true)
        let stored = try await store.attachOCRText(itemID: id, text: "pinned past ttl text", now: now)
        XCTAssertTrue(stored, "a pinned row accepts the attach past its TTL")

        let raw = try await rawOCRPayloadRow(for: id)
        let payload = try XCTUnwrap(raw)
        let aad = Data(id.uuidString.utf8) + Data(PasteboardUTI.ocrText.utf8)
        let sealed = SealedPayload(ciphertext: payload.ciphertext, nonce: payload.nonce, tag: payload.tag, keyID: crypto.keyID)
        XCTAssertEqual(String(data: try crypto.open(sealed, aad: aad), encoding: .utf8), "pinned past ttl text")
    }

    // 5. The INSERT OR REPLACE contract: a second attach replaces rather than duplicating
    // or crashing on the (item_id, uti) primary key. One row, the new text decrypts.
    func testAttachTwiceReplacesNotDuplicates() async throws {
        let id = try await insertImageItem()
        let first = try await store.attachOCRText(itemID: id, text: "first recognition", now: now)
        XCTAssertTrue(first)
        let second = try await store.attachOCRText(itemID: id, text: "second recognition", now: now)
        XCTAssertTrue(second)

        let count = try await ocrPayloadCount(for: id)
        XCTAssertEqual(count, 1, "OR REPLACE keeps exactly one OCR payload row per item")

        let raw = try await rawOCRPayloadRow(for: id)
        let payload = try XCTUnwrap(raw)
        let aad = Data(id.uuidString.utf8) + Data(PasteboardUTI.ocrText.utf8)
        let sealed = SealedPayload(ciphertext: payload.ciphertext, nonce: payload.nonce, tag: payload.tag, keyID: crypto.keyID)
        XCTAssertEqual(String(data: try crypto.open(sealed, aad: aad), encoding: .utf8), "second recognition",
                       "the replacement text is what's stored")
    }

    // 6. The FK cascade destroys the OCR payload ciphertext with the item: deleting the
    // row removes its derivative recognized text too, same as every other payload.
    func testDeleteCascadesOCRPayloadCiphertext() async throws {
        let id = try await insertImageItem()
        let stored = try await store.attachOCRText(itemID: id, text: "to be cascaded away", now: now)
        XCTAssertTrue(stored)
        let before = try await ocrPayloadCount(for: id)
        XCTAssertEqual(before, 1, "the OCR payload exists before delete")

        try await store.delete(id: id)

        let after = try await ocrPayloadCount(for: id)
        XCTAssertEqual(after, 0, "the FK cascade removes the OCR payload with the item")
        let anyPayloads = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM payloads WHERE item_id = ?", arguments: [id.uuidString]) ?? -1
        }
        XCTAssertEqual(anyPayloads, 0, "no payload (image or OCR) survives the item delete")
    }

    // 7. SECURITY (feature-14 regression): a row the user moves to Secure WHILE OCR is still in
    // flight must NOT get its recognized text attached. attachOCRText re-checks the row's CURRENT
    // mask state inside the same transaction, so a row that turned credential mid-recognition
    // refuses the attach (false) and stores no OCR ciphertext. Without this, the OCR completion
    // re-indexes a now-secret screenshot's text (a confirmation oracle); the OCR-side classifier
    // alone misses it because it only drops credential-SHAPED text, not an ordinary screenshot the
    // user secured by hand.
    func testAttachRefusedWhenRowSecuredMidOCR() async throws {
        let id = try await insertImageItem()
        _ = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: nil, now: now)

        let stored = try await store.attachOCRText(itemID: id, text: "ordinary screenshot text", now: now)
        XCTAssertFalse(stored, "a row secured mid-OCR refuses the attach (the current-mask re-check)")

        let count = try await ocrPayloadCount(for: id)
        XCTAssertEqual(count, 0, "no OCR ciphertext is stored for a now-secret row")
    }
}
