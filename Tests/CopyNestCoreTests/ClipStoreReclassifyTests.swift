// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import GRDB
@testable import CopyNestCore

/// feature-14 "Move to Secure": `ClipStore.reclassifyAsCredential(id:)` escalates one stored
/// clip to the Secrets category in place. The security argument these cases lock in:
///   - the row is a secret afterward in every read gate (masks, pastes ConcealedType), so it
///     can never preview or paste its plaintext again,
///   - reclassify is NOT re-encryption: the ciphertext, nonce, tag, content_hash HMAC, and
///     key_id are byte-identical, so the payload still decrypts and the dedupe fingerprint is
///     untouched (no duplicate path, no confirmation oracle),
///   - the operation is one-way: an already-secret row (or a missing id) is a no-op,
///   - fix-09: a secured row keeps its ORIGINAL expires_at, pinned or not -- escalation no
///     longer recomputes a credential-category TTL from the reclassify moment.
/// All tests inject a fixed `now`; nothing depends on the wall clock.
final class ClipStoreReclassifyTests: ClipStoreTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    // Reads the raw payload crypto columns + key_id, so a test can assert they survive a
    // reclassify byte-for-byte (no re-encryption).
    private struct CryptoSnapshot: Equatable {
        let ciphertext: Data
        let nonce: Data
        let tag: Data
        let keyID: String
    }

    private func cryptoSnapshot(for id: UUID) async throws -> CryptoSnapshot {
        try await store.dbQueue.read { db in
            let payload = try Row.fetchOne(
                db,
                sql: "SELECT ciphertext, nonce, tag FROM payloads WHERE item_id = ? AND uti = ?",
                arguments: [id.uuidString, PasteboardUTI.utf8PlainText]
            )!
            let keyID: String = try String.fetchOne(
                db, sql: "SELECT key_id FROM items WHERE id = ?", arguments: [id.uuidString]
            )!
            return CryptoSnapshot(
                ciphertext: payload["ciphertext"], nonce: payload["nonce"], tag: payload["tag"], keyID: keyID
            )
        }
    }

    private func rawPrimaryType(for id: UUID) async throws -> String? {
        try await store.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT primary_type FROM items WHERE id = ?", arguments: [id.uuidString])
        }
    }

    private func rawExpiresAt(for id: UUID) async throws -> Double?? {
        try await store.dbQueue.read { db in
            try Optional(Double.fetchOne(db, sql: "SELECT expires_at FROM items WHERE id = ?", arguments: [id.uuidString]))
        }
    }

    // feature-17: the raw char_count column, so a backfill test can distinguish "never set"
    // (NULL) from "recomputed" from "left alone at its capture-time value".
    private func rawCharCount(for id: UUID) async throws -> Int?? {
        try await store.dbQueue.read { db in
            try Optional(Int.fetchOne(db, sql: "SELECT char_count FROM items WHERE id = ?", arguments: [id.uuidString]))
        }
    }

    // feature-17: the raw mask_head/mask_tail columns, so a backfill test can distinguish "never
    // set" (NULL) from "backfilled" from "left alone at its capture-time value".
    private func rawMaskColumns(for id: UUID) async throws -> (head: String?, tail: String?) {
        try await store.dbQueue.read { db in
            let row = try Row.fetchOne(db, sql: "SELECT mask_head, mask_tail FROM items WHERE id = ?", arguments: [id.uuidString])!
            return (row["mask_head"], row["mask_tail"])
        }
    }

    // An image-only clip (no plain-text representation), for the "backfill finds nothing to
    // decrypt" path -- the reclassify backfill must leave char_count NULL, not throw.
    private func insertImageItem() async throws -> UUID {
        let bytes = Data([0, 1, 2, 3])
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

    // MARK: - Security (write first)

    // 1. The reclassified row is secret-shaped and masks everywhere: recent() returns it as
    // `.credential` with an empty preview, and fullPreview's body is `.masked`.
    func testReclassifiedRowIsSecretShapedAndMasksEverywhere() async throws {
        let id = try await insertTextItem("plain text content")
        let before = try await query.recent(now: now)
        XCTAssertEqual(before.first?.primaryType, .text, "precondition: a plain text row")
        XCTAssertEqual(before.first?.preview, "plain text content", "precondition: the preview is the text")

        _ = try await store.reclassifyAsCredential(id: id, now: now)

        let row = try await query.recent(now: now).first(where: { $0.id == id })
        XCTAssertEqual(row?.primaryType, .credential, "the row is now the Secrets category")
        XCTAssertEqual(row?.preview, "", "a secret never previews its plaintext (masked at the query)")
        let detail = try await query.fullPreview(for: id, now: now)
        XCTAssertEqual(detail?.body, .masked, "the detail pane masks the secret too")
    }

    // 2. Reclassify does NOT re-encrypt: the crypto columns are byte-identical, and the payload
    // still decrypts to the original plaintext (so the id+uti AAD is unaffected).
    func testReclassifyDoesNotReEncryptAndPayloadStillDecrypts() async throws {
        let plaintext = "an api token: sk-live-0123456789"
        let id = try await insertTextItem(plaintext)
        let snapshotBefore = try await cryptoSnapshot(for: id)

        _ = try await store.reclassifyAsCredential(id: id, now: now)

        let primaryTypeAfter = try await rawPrimaryType(for: id)
        XCTAssertEqual(primaryTypeAfter, "credential", "the op actually ran")
        let snapshotAfter = try await cryptoSnapshot(for: id)
        XCTAssertEqual(snapshotAfter, snapshotBefore,
                       "ciphertext/nonce/tag/key_id are byte-identical: reclassify is not re-encryption")
        let request = try await query.pasteRequest(for: id, now: now)
        XCTAssertEqual(request?.plainText, plaintext, "the payload still decrypts with the same AAD")
    }

    // 3. The dedupe fingerprint (content_hash HMAC) is untouched, so no duplicate path opens.
    func testReclassifyLeavesContentHashUnchanged() async throws {
        let id = try await insertTextItem("dedupe me")
        let hashBefore = try await store.dbQueue.read { db in
            try Data.fetchOne(db, sql: "SELECT content_hash FROM items WHERE id = ?", arguments: [id.uuidString])
        }

        _ = try await store.reclassifyAsCredential(id: id, now: now)

        let primaryTypeAfter = try await rawPrimaryType(for: id)
        XCTAssertEqual(primaryTypeAfter, "credential", "the op actually ran")
        let hashAfter = try await store.dbQueue.read { db in
            try Data.fetchOne(db, sql: "SELECT content_hash FROM items WHERE id = ?", arguments: [id.uuidString])
        }
        XCTAssertEqual(hashAfter, hashBefore, "the keyed-HMAC dedupe fingerprint is byte-identical")
    }

    // 4. A reclassified row pastes concealed, so PasteCoordinator stamps ConcealedType.
    func testReclassifiedRowPastesConcealed() async throws {
        let id = try await insertTextItem("re-place me as a secret")
        let before = try await query.pasteRequest(for: id, now: now)
        XCTAssertEqual(before?.concealed, false, "precondition: a plain row pastes un-concealed")

        _ = try await store.reclassifyAsCredential(id: id, now: now)

        let after = try await query.pasteRequest(for: id, now: now)
        XCTAssertEqual(after?.concealed, true, "a secured row pastes with ConcealedType")
    }

    // 5. fix-09: an unpinned row keeps its ORIGINAL expires_at when escalated -- Move to Secure
    // no longer recomputes a credential-category TTL from the reclassify moment (a conscious
    // trade-off against "a secured clip can't outlive credential retention"; see fix-09's plan).
    // A row with no original expiry (forever) stays forever after escalation too.
    func testReclassifyKeepsOriginalExpiryForUnpinnedRow() async throws {
        let originalExpiry = now.addingTimeInterval(10 * 86_400)
        let id = try await insertTextItem("expires when secured", expiresAt: originalExpiry)

        _ = try await store.reclassifyAsCredential(id: id, now: now)

        let raw = try await rawExpiresAt(for: id)
        XCTAssertEqual(raw, .some(originalExpiry.timeIntervalSince1970),
                       "the row keeps its original expiry, not a recomputed (shorter) credential TTL")
        let visible = try await query.recent(now: originalExpiry.addingTimeInterval(-1)).map(\.id)
        XCTAssertTrue(visible.contains(id), "still visible right up to the ORIGINAL boundary")
        let hidden = try await query.recent(now: originalExpiry.addingTimeInterval(1)).map(\.id)
        XCTAssertFalse(hidden.contains(id), "hidden past the ORIGINAL boundary, not a shrunk one")

        // No original expiry (forever) stays forever after escalation too.
        let foreverID = try await insertTextItem("forever secret", expiresAt: nil)
        _ = try await store.reclassifyAsCredential(id: foreverID, now: now)
        let rawForever = try await rawExpiresAt(for: foreverID)
        XCTAssertEqual(rawForever, .some(nil), "a row with no expiry stays forever after escalation")
        let farFuture = try await query.recent(now: now.addingTimeInterval(365 * 86_400)).map(\.id)
        XCTAssertTrue(farFuture.contains(foreverID), "a forever row stays visible")
    }

    // 6. A pinned row keeps its override: primary_type flips to credential, but expires_at is
    // untouched (pinning is the explicit "keep past TTL"), and the row stays visible past the TTL.
    func testReclassifyKeepsPinnedRowOverride() async throws {
        let originalExpiry = now.addingTimeInterval(5000)
        let id = try await insertTextItem("pinned secret", expiresAt: originalExpiry, pinned: true)

        _ = try await store.reclassifyAsCredential(id: id, now: now)

        let primaryTypeAfter = try await rawPrimaryType(for: id)
        XCTAssertEqual(primaryTypeAfter, "credential", "the pin's category still flips")
        let raw = try await rawExpiresAt(for: id)
        XCTAssertEqual(raw, .some(originalExpiry.timeIntervalSince1970),
                       "a pinned row keeps its expires_at override (not a credential TTL)")
        let visible = try await query.recent(now: now.addingTimeInterval(3600)).map(\.id)
        XCTAssertTrue(visible.contains(id), "a pinned row stays visible past the credential TTL")
    }

    // 8. One-way: an already-credential row is a no-op (returns false, resets no TTL).
    func testReclassifyIsOneWayNoOpOnCredentialRow() async throws {
        let originalExpiry = now.addingTimeInterval(5000)
        let id = try await insertTextItem("already a secret", primaryType: .credential, expiresAt: originalExpiry)

        let changed = try await store.reclassifyAsCredential(id: id, now: now)

        XCTAssertFalse(changed, "an already-credential row reports no change")
        let primaryTypeAfter = try await rawPrimaryType(for: id)
        XCTAssertEqual(primaryTypeAfter, "credential", "still a credential")
        let raw = try await rawExpiresAt(for: id)
        XCTAssertEqual(raw, .some(originalExpiry.timeIntervalSince1970),
                       "the existing TTL is NOT reset by a no-op reclassify")
    }

    // 9. A missing id is a no-op that writes nothing.
    func testReclassifyMissingRowReturnsFalse() async throws {
        let survivor = try await insertTextItem("untouched")

        let changed = try await store.reclassifyAsCredential(id: UUID(), now: now)

        XCTAssertFalse(changed, "an unknown id reports no change")
        let survivorType = try await rawPrimaryType(for: survivor)
        XCTAssertEqual(survivorType, "text", "the unrelated row is untouched")
    }

    // 9b. SECURITY HYGIENE: an expired-but-unpurged UNPINNED row is a no-op. Mirrors
    // attachOCRText's notExpiredCondition discipline. Not reachable via the UI today, but the
    // store is the authority.
    func testReclassifyRefusesExpiredUnpinnedRow() async throws {
        let id = try await insertTextItem("expired ghost", expiresAt: now.addingTimeInterval(-60))

        let changed = try await store.reclassifyAsCredential(id: id, now: now)

        XCTAssertFalse(changed, "an expired unpinned row is a no-op (the expiry guard)")
        let typeAfter = try await rawPrimaryType(for: id)
        XCTAssertEqual(typeAfter, "text", "the expired row is not escalated to a secret")
    }

    // 9c. The pin override still wins: an expired PINNED row escalates (pinning means "keep past
    // TTL", so it is never treated as dead). Pins the guard against over-restricting.
    func testReclassifyEscalatesExpiredPinnedRow() async throws {
        let id = try await insertTextItem("pinned past ttl", expiresAt: now.addingTimeInterval(-60), pinned: true)

        let changed = try await store.reclassifyAsCredential(id: id, now: now)

        XCTAssertTrue(changed, "a pinned row escalates even past its TTL (the pin override)")
        let typeAfter = try await rawPrimaryType(for: id)
        XCTAssertEqual(typeAfter, "credential", "the pinned row is escalated to a secret")
    }

    // 10. Reclassify keeps captured_at, so the row keeps its position (never jumps to top).
    func testReclassifyKeepsCapturedAtAndPosition() async throws {
        let a = try await insertTextItem("older A", capturedAt: now.addingTimeInterval(-100))
        let b = try await insertTextItem("newer B", capturedAt: now.addingTimeInterval(-50))
        let orderBefore = try await query.recent(now: now).map(\.id)
        XCTAssertEqual(orderBefore, [b, a], "precondition: B before A")

        _ = try await store.reclassifyAsCredential(id: a, now: now)

        let orderAfter = try await query.recent(now: now).map(\.id)
        XCTAssertEqual(orderAfter, [b, a],
                       "reclassify keeps captured_at, so A keeps its position below B")
    }

    // MARK: - feature-17: char_count backfill

    // 11. A row with no char_count (NULL, e.g. captured before the column existed) gets it
    // backfilled from a ONE-TIME transient decrypt inside the same write transaction, taking the
    // real decrypted character count -- NOT the 140-char whitespace-collapsed preview, which
    // would lie for long or multiline text.
    func testReclassifyBackfillsCharCountWhenNull() async throws {
        let plaintext = String(repeating: "a token character ", count: 20) // > 140 chars
        let id = try await insertTextItem(plaintext) // no charCount -> NULL
        let before = try await rawCharCount(for: id)
        XCTAssertEqual(before, .some(nil), "precondition: char_count starts NULL")

        _ = try await store.reclassifyAsCredential(id: id, now: now)

        let after = try await rawCharCount(for: id)
        XCTAssertEqual(after, .some(.some(plaintext.count)),
                       "the backfilled count is the REAL character count, not the 140-char preview cap")
    }

    // 12. A row that already carries a char_count (written at capture) is left untouched: the
    // backfill only fires when the column is NULL, never re-derives an existing value.
    func testReclassifyDoesNotOverwriteExistingCharCount() async throws {
        let id = try await insertTextItem("short secret", charCount: 999) // deliberately wrong,
        // to prove the backfill path does NOT run (it would compute the real count, 12).

        _ = try await store.reclassifyAsCredential(id: id, now: now)

        let after = try await rawCharCount(for: id)
        XCTAssertEqual(after, .some(.some(999)), "an existing char_count is never recomputed by reclassify")
    }

    // 13. The one-way no-op path (already credential) does not touch char_count either.
    func testReclassifyNoOpDoesNotBackfillCharCount() async throws {
        let id = try await insertTextItem("already secret", primaryType: .credential)
        let before = try await rawCharCount(for: id)
        XCTAssertEqual(before, .some(nil), "precondition: NULL char_count")

        let changed = try await store.reclassifyAsCredential(id: id, now: now)

        XCTAssertFalse(changed, "already a credential: one-way no-op")
        let after = try await rawCharCount(for: id)
        XCTAssertEqual(after, .some(nil), "a no-op reclassify must not backfill char_count")
    }

    // 14. An IMAGE-ONLY clip (no plain-text representation) moved to secure: the backfill decrypt
    // finds nothing to count, so char_count stays NULL and reclassify must NOT throw. The render
    // layer then falls back to the default 16 bullets even with real-size on
    // (SecretMaskSpecTests.testRealSizeOnNilCountFallsBackToDefaultSixteen covers that fallback).
    func testReclassifyImageOnlyRowLeavesCharCountNull() async throws {
        let id = try await insertImageItem()
        let before = try await rawCharCount(for: id)
        XCTAssertEqual(before, .some(nil), "precondition: an image clip has no char_count")

        let changed = try await store.reclassifyAsCredential(id: id, now: now)

        XCTAssertTrue(changed, "an image row is still eligible to move to secure")
        let after = try await rawCharCount(for: id)
        XCTAssertEqual(after, .some(nil),
                       "no plain-text payload to decrypt: char_count stays NULL, no throw")
    }

    // 15. The backfill takes String.count on the decrypted plaintext, so an emoji secret backfills
    // its GRAPHEME-cluster count -- the SAME semantics capture uses
    // (CaptureCoordinatorTests.testCharCountCountsGraphemeClustersNotBytes). Counted-at-capture and
    // backfilled-at-reclassify can therefore never disagree on a secret's real size.
    func testReclassifyBackfillCountsGraphemeClusters() async throws {
        let secret = "a👨‍👩‍👧b"        // a + one ZWJ family grapheme + b = 3 characters
        XCTAssertEqual(secret.count, 3, "sanity: the family emoji is a single grapheme cluster")
        let id = try await insertTextItem(secret) // no charCount -> NULL

        _ = try await store.reclassifyAsCredential(id: id, now: now)

        let after = try await rawCharCount(for: id)
        XCTAssertEqual(after, .some(.some(3)),
                       "the backfilled count is String.count (graphemes), matching capture")
    }

    // MARK: - feature-17 (2026-07-05 revision): mask_head/mask_tail backfill

    // 16. Reclassify with a PARTIAL style backfills BOTH char_count and the mask columns inside
    // the SAME write transaction, from the SAME decrypted plaintext (one decrypt, not two).
    func testReclassifyWithPartialStyleBackfillsFragmentsAndCharCountTogether() async throws {
        let plaintext = "1234567890123456" // n=16: the superset (head4+tail4) is guard-legal
        let id = try await insertTextItem(plaintext) // no charCount, no mask columns

        _ = try await store.reclassifyAsCredential(id: id, style: .showTail, now: now)

        let charCount = try await rawCharCount(for: id)
        let mask = try await rawMaskColumns(for: id)
        XCTAssertEqual(charCount, .some(.some(16)))
        XCTAssertEqual(mask.head, "1234")
        XCTAssertEqual(mask.tail, "3456")
    }

    // 17. Reclassify with `.hideAll` (the default parameter) leaves mask_head/mask_tail NULL --
    // it still backfills char_count (unaffected by style), but writes no fragment.
    func testReclassifyWithHideAllLeavesMaskColumnsNull() async throws {
        let id = try await insertTextItem("1234567890123456") // no charCount, no mask columns

        _ = try await store.reclassifyAsCredential(id: id, now: now) // style defaults to .hideAll

        let charCount = try await rawCharCount(for: id)
        let mask = try await rawMaskColumns(for: id)
        XCTAssertEqual(charCount, .some(.some(16)), "char_count still backfills regardless of style")
        XCTAssertNil(mask.head)
        XCTAssertNil(mask.tail)
    }

    // 18. Non-NULL mask columns are NEVER refreshed by reclassify -- fill only when NULL, same
    // posture as char_count's own backfill guard. A row already carrying a (possibly stale, e.g.
    // hideAll-written NULL now being intentionally left as NULL by a previous capture) column
    // keeps it untouched even when the CURRENT style is partial.
    func testReclassifyDoesNotOverwriteExistingMaskColumns() async throws {
        // Insert directly with pre-set mask columns different from what a fresh decrypt of THIS
        // text would produce, so an overwrite (a bug) would be visibly wrong.
        let bytes = Data("short secret".utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .text,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID),
            charCount: 999, // deliberately wrong, to prove char_count backfill also skips
            maskHead: "ZZZZ",
            maskTail: nil
        )
        try await store.insert(item)

        _ = try await store.reclassifyAsCredential(id: item.id, style: .showEnds, now: now)

        let charCount = try await rawCharCount(for: item.id)
        let mask = try await rawMaskColumns(for: item.id)
        XCTAssertEqual(charCount, .some(.some(999)), "an existing char_count is never recomputed")
        XCTAssertEqual(mask.head, "ZZZZ", "an existing mask_head is never overwritten")
        XCTAssertNil(mask.tail, "an existing NULL mask_tail is not backfilled once char_count is already set")
    }

    // 18b. char_count already set but BOTH mask columns NULL, under a partial style: reclassify
    // still decrypts ONCE to backfill JUST the mask columns (the "OR" branch of the needsDecrypt
    // condition), while char_count's existing (possibly stale) value is left alone via COALESCE.
    func testReclassifyBackfillsOnlyMaskColumnsWhenCharCountAlreadySet() async throws {
        let plaintext = "1234567890123456" // n=16
        let bytes = Data(plaintext.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .text,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID),
            charCount: 42 // deliberately mismatched with the real 16, to prove it is NOT touched
        )
        try await store.insert(item)

        _ = try await store.reclassifyAsCredential(id: item.id, style: .showHead, now: now)

        let charCount = try await rawCharCount(for: item.id)
        let mask = try await rawMaskColumns(for: item.id)
        XCTAssertEqual(charCount, .some(.some(42)), "an existing char_count is left alone even though this call decrypted")
        XCTAssertEqual(mask.head, "1234", "the mask columns backfill from the SAME decrypt")
    }

    // 19. The one-way no-op path (already credential) does not touch the mask columns either.
    func testReclassifyNoOpDoesNotBackfillMaskColumns() async throws {
        let id = try await insertTextItem("already secret", primaryType: .credential)
        let before = try await rawMaskColumns(for: id)
        XCTAssertNil(before.head)
        XCTAssertNil(before.tail)

        let changed = try await store.reclassifyAsCredential(id: id, style: .showEnds, now: now)

        XCTAssertFalse(changed, "already a credential: one-way no-op")
        let after = try await rawMaskColumns(for: id)
        XCTAssertNil(after.head, "a no-op reclassify must not backfill mask_head")
        XCTAssertNil(after.tail, "a no-op reclassify must not backfill mask_tail")
    }

    // 20. An image-only clip moved to secure under a partial style: the backfill decrypt finds no
    // plain text, so the mask columns stay NULL and reclassify must NOT throw.
    func testReclassifyImageOnlyRowLeavesMaskColumnsNull() async throws {
        let id = try await insertImageItem()

        let changed = try await store.reclassifyAsCredential(id: id, style: .showTail, now: now)

        XCTAssertTrue(changed, "an image row is still eligible to move to secure")
        let mask = try await rawMaskColumns(for: id)
        XCTAssertNil(mask.head)
        XCTAssertNil(mask.tail)
    }
}
