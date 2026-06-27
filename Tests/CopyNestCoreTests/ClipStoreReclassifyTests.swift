// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import GRDB
@testable import CopyNestCore

/// feature-14 "Move to Secure": `ClipStore.reclassifyAsCredential(id:credentialExpiresAt:)`
/// escalates one stored clip to the Secrets category in place. The security argument these
/// cases lock in:
///   - the row is a secret afterward in every read gate (masks, pastes ConcealedType), so it
///     can never preview or paste its plaintext again,
///   - reclassify is NOT re-encryption: the ciphertext, nonce, tag, content_hash HMAC, and
///     key_id are byte-identical, so the payload still decrypts and the dedupe fingerprint is
///     untouched (no duplicate path, no confirmation oracle),
///   - the operation is one-way: an already-secret row (or a missing id) is a no-op,
///   - a secured unpinned clip gets the credential TTL from the reclassify moment; a pinned
///     row keeps its override.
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

    // MARK: - Security (write first)

    // 1. The reclassified row is secret-shaped and masks everywhere: recent() returns it as
    // `.credential` with an empty preview, and fullPreview's body is `.masked`.
    func testReclassifiedRowIsSecretShapedAndMasksEverywhere() async throws {
        let id = try await insertTextItem("plain text content")
        let before = try await query.recent(now: now)
        XCTAssertEqual(before.first?.primaryType, .text, "precondition: a plain text row")
        XCTAssertEqual(before.first?.preview, "plain text content", "precondition: the preview is the text")

        _ = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: now.addingTimeInterval(3600), now: now)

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

        _ = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: now.addingTimeInterval(3600), now: now)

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

        _ = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: now.addingTimeInterval(3600), now: now)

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

        _ = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: now.addingTimeInterval(3600), now: now)

        let after = try await query.pasteRequest(for: id, now: now)
        XCTAssertEqual(after?.concealed, true, "a secured row pastes with ConcealedType")
    }

    // 5. An unpinned row's TTL is recomputed FROM the reclassify moment: visible (masked) before
    // the boundary, hidden past it (same recent(now:) gate); a `forever` TTL clears expires_at.
    func testReclassifyRecomputesUnpinnedTTLFromNow() async throws {
        let id = try await insertTextItem("expires when secured", expiresAt: now.addingTimeInterval(10 * 86_400))

        _ = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: now.addingTimeInterval(60), now: now)

        let visible = try await query.recent(now: now.addingTimeInterval(30)).map(\.id)
        XCTAssertTrue(visible.contains(id), "visible (masked) before the new credential boundary")
        let hidden = try await query.recent(now: now.addingTimeInterval(61)).map(\.id)
        XCTAssertFalse(hidden.contains(id), "hidden one second past the credential TTL (counted from now)")

        // A "forever" credential category TTL clears expires_at on a second row.
        let id2 = try await insertTextItem("forever secret", expiresAt: now.addingTimeInterval(60))
        _ = try await store.reclassifyAsCredential(id: id2, credentialExpiresAt: nil, now: now)
        let raw = try await rawExpiresAt(for: id2)
        XCTAssertEqual(raw, .some(nil), "a forever credential TTL clears expires_at")
        let farFuture = try await query.recent(now: now.addingTimeInterval(365 * 86_400)).map(\.id)
        XCTAssertTrue(farFuture.contains(id2), "a forever-secured row stays visible")
    }

    // 6. A pinned row keeps its override: primary_type flips to credential, but expires_at is
    // untouched (pinning is the explicit "keep past TTL"), and the row stays visible past the TTL.
    func testReclassifyKeepsPinnedRowOverride() async throws {
        let originalExpiry = now.addingTimeInterval(5000)
        let id = try await insertTextItem("pinned secret", expiresAt: originalExpiry, pinned: true)

        _ = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: now.addingTimeInterval(60), now: now)

        let primaryTypeAfter = try await rawPrimaryType(for: id)
        XCTAssertEqual(primaryTypeAfter, "credential", "the pin's category still flips")
        let raw = try await rawExpiresAt(for: id)
        XCTAssertEqual(raw, .some(originalExpiry.timeIntervalSince1970),
                       "a pinned row keeps its expires_at override (not the credential TTL)")
        let visible = try await query.recent(now: now.addingTimeInterval(3600)).map(\.id)
        XCTAssertTrue(visible.contains(id), "a pinned row stays visible past the credential TTL")
    }

    // 8. One-way: an already-credential row is a no-op (returns false, resets no TTL).
    func testReclassifyIsOneWayNoOpOnCredentialRow() async throws {
        let originalExpiry = now.addingTimeInterval(5000)
        let id = try await insertTextItem("already a secret", primaryType: .credential, expiresAt: originalExpiry)

        let changed = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: now.addingTimeInterval(60), now: now)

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

        let changed = try await store.reclassifyAsCredential(id: UUID(), credentialExpiresAt: now.addingTimeInterval(60), now: now)

        XCTAssertFalse(changed, "an unknown id reports no change")
        let survivorType = try await rawPrimaryType(for: survivor)
        XCTAssertEqual(survivorType, "text", "the unrelated row is untouched")
    }

    // 9b. SECURITY HYGIENE: an expired-but-unpurged UNPINNED row is a no-op. Without the expiry
    // guard, the recomputed credential TTL would un-expire (resurrect) a row already past its TTL.
    // Mirrors attachOCRText's notExpiredCondition discipline. Not reachable via the UI today, but the
    // store is the authority.
    func testReclassifyRefusesExpiredUnpinnedRow() async throws {
        let id = try await insertTextItem("expired ghost", expiresAt: now.addingTimeInterval(-60))

        let changed = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: nil, now: now)

        XCTAssertFalse(changed, "an expired unpinned row is a no-op (the expiry guard)")
        let typeAfter = try await rawPrimaryType(for: id)
        XCTAssertEqual(typeAfter, "text", "the expired row is not escalated to a secret")
    }

    // 9c. The pin override still wins: an expired PINNED row escalates (pinning means "keep past
    // TTL", so it is never treated as dead). Pins the guard against over-restricting.
    func testReclassifyEscalatesExpiredPinnedRow() async throws {
        let id = try await insertTextItem("pinned past ttl", expiresAt: now.addingTimeInterval(-60), pinned: true)

        let changed = try await store.reclassifyAsCredential(id: id, credentialExpiresAt: nil, now: now)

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

        _ = try await store.reclassifyAsCredential(id: a, credentialExpiresAt: nil, now: now)

        let orderAfter = try await query.recent(now: now).map(\.id)
        XCTAssertEqual(orderAfter, [b, a],
                       "reclassify keeps captured_at, so A keeps its position below B")
    }
}
