// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// Covers `HistoryQuery.revealContentBypassingMask(for:now:)` (feature-05): THE ONE
/// sanctioned mask bypass behind the inline credential reveal. Unlike `fullPreview`
/// (which masks a secret-shaped row before any decrypt), this read returns a row's
/// plain-text content WITHOUT running `shouldMaskPreview`, so a credential's bytes come
/// back. The protections live in the contract, the single call site
/// (`HistoryPanelViewModel.toggleReveal`, post-gate), and these tests. Each case pins one
/// property the security argument depends on:
///   - the bypass actually works (a `.credential` row's text is returned, same row
///     `fullPreview` answers `.masked`), and the `redacted` flag does not block it,
///   - the SIXTH `notExpiredCondition` carrier holds: an expired unpinned secret stays
///     unrevealable (reveal must not resurrect it), a pinned one still reveals (fix-02),
///   - a missing row and an image-only row both answer nil, no throw,
///   - the read is deliberately shape-unconditional (a non-secret row returns its text).
/// A fixed `now` keeps every expiry case clock-independent.
final class HistoryQueryRevealTests: ClipStoreTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    /// Inserts an image-only item (PNG bytes, no plain-text payload), so the reveal read
    /// has nothing decryptable to return. Mirrors the image-item shape in the paste/full
    /// preview tests.
    @discardableResult
    private func insertImageItem() async throws -> UUID {
        let bytes = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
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

    // MARK: - 1. The bypass works: a credential row's exact text comes back

    func testRevealReturnsCredentialPlaintext() async throws {
        // The SAME row fullPreview answers with .masked must reveal its full bytes here.
        let token = "ghp_supersecrettokenvalue1234567890ABCD"
        let id = try await insertTextItem(token, primaryType: .credential)

        // Precondition: fullPreview masks it (this is genuinely a secret-shaped row).
        let masked = try await query.fullPreview(for: id, now: now)
        XCTAssertEqual(masked?.body, .masked, "precondition: the row masks under the normal read")

        let revealed = try await query.revealContentBypassingMask(for: id, now: now)
        XCTAssertEqual(revealed, token, "the sanctioned bypass returns the credential's exact stored text")
    }

    // MARK: - 2. The redacted flag does not block the bypass

    func testRevealReturnsRedactedRowText() async throws {
        // A redacted row also masks under fullPreview; the bypass is for any masked-shape
        // row, so it must return the text regardless of the redacted flag.
        let text = "was-redacted-but-revealable"
        let id = try await insertTextItem(text, primaryType: .text, redacted: true)

        let masked = try await query.fullPreview(for: id, now: now)
        XCTAssertEqual(masked?.body, .masked, "precondition: a redacted row masks under the normal read")

        let revealed = try await query.revealContentBypassingMask(for: id, now: now)
        XCTAssertEqual(revealed, text, "the bypass reveals a redacted-shape row too (it bypasses the mask, not expiry)")
    }

    // MARK: - 3. The sixth notExpiredCondition carrier: an expired unpinned secret stays nil

    func testRevealExpiredUnpinnedReturnsNil() async throws {
        // The expiry gate is in the items existence check, so an expired unpinned row
        // answers nil before any decrypt. Reveal must not resurrect an expired secret.
        let id = try await insertTextItem("ghp_expiredsecret000000000000000000000",
                                          primaryType: .credential,
                                          expiresAt: now.addingTimeInterval(-60))
        let revealed = try await query.revealContentBypassingMask(for: id, now: now)
        XCTAssertNil(revealed, "an expired unpinned secret is unrevealable: nil before any decrypt")
    }

    // MARK: - 4. Pin is the explicit keep: an expired PINNED secret still reveals (fix-02)

    func testRevealExpiredPinnedReturnsText() async throws {
        let token = "ghp_pinnedpastttlsecret00000000000000000"
        let id = try await insertTextItem(token,
                                          primaryType: .credential,
                                          expiresAt: now.addingTimeInterval(-60),
                                          pinned: true)
        let revealed = try await query.revealContentBypassingMask(for: id, now: now)
        XCTAssertEqual(revealed, token, "a pinned secret reveals past its TTL by design (the fix-02 rule)")
    }

    // MARK: - 5. A missing row answers nil, no throw

    func testRevealMissingRowReturnsNil() async throws {
        let revealed = try await query.revealContentBypassingMask(for: UUID(), now: now)
        XCTAssertNil(revealed, "a deleted/never-existed id reveals nil without throwing")
    }

    // MARK: - 6. An image-only row reveals nothing (v1 reveals plain text only)

    func testRevealImageOnlyRowReturnsNil() async throws {
        let id = try await insertImageItem()
        let revealed = try await query.revealContentBypassingMask(for: id, now: now)
        XCTAssertNil(revealed, "an image-only row has no plain-text payload to reveal: nil, no error")
    }

    // MARK: - 7. The read is shape-unconditional: a non-secret row returns its text

    func testRevealPlainRowReturnsText() async throws {
        // Documented: the bypass does NOT gate on row shape (the VM only calls it for
        // masked-shape rows; gating here would mean a second predicate to drift). A plain
        // row returns the same full text fullPreview gives.
        let text = "an ordinary non-secret note"
        let id = try await insertTextItem(text)

        let detail = try await query.fullPreview(for: id, now: now)
        XCTAssertEqual(detail?.body, .text(text), "precondition: a plain row's normal read returns its text")

        let revealed = try await query.revealContentBypassingMask(for: id, now: now)
        XCTAssertEqual(revealed, text, "the bypass is shape-unconditional: a non-secret row returns the same text")
    }
}
