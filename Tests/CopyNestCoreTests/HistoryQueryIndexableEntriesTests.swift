// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import GRDB
@testable import CopyNestCore

/// The populate-gate security core: `HistoryQuery.indexableEntries(now:)` is the only
/// path that turns stored rows into index entries, and it MUST apply the same
/// mask-before-decrypt and expiry gates the preview/paste/detail reads use. A
/// credential / redacted / credential-shaped-label row must contribute NOTHING to the
/// index, not even its id; an expired unpinned row must never be decrypted for
/// indexing; a pinned-expired row still indexes. The end-to-end test proves it by
/// building a REAL `SearchIndex` from these entries and querying for the secret: zero
/// hits. All tests inject a fixed `now`, so nothing depends on the wall clock.
final class HistoryQueryIndexableEntriesTests: ClipStoreTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    /// The single text entry for a given id, or nil if the row produced none.
    private func entry(for id: UUID, in entries: [SearchIndexEntry]) -> SearchIndexEntry? {
        entries.first { $0.id == id }
    }

    // 1. A plain row yields exactly one entry whose text is the shared single-line
    // collapse (so any preview substring is also an index substring).
    func testPlainRowYieldsCollapsedEntry() async throws {
        let id = try await insertTextItem("line1\n\n  line2\ttab")
        let entries = try await query.indexableEntries(now: now)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entry(for: id, in: entries)?.text, "line1 line2 tab",
                       "the index text is the same whitespace collapse the preview uses")
    }

    // 2. A credential row (real ghp_ token, classified .credential) contributes nothing:
    // no entry for its id, AND no entry's text contains the token substring.
    func testCredentialRowYieldsNoEntry() async throws {
        let token = "ghp_" + String(repeating: "A", count: 40)
        let credentialID = try await insertTextItem(token, primaryType: .credential, labels: [.githubPAT])
        let plainID = try await insertTextItem("an ordinary note")

        let entries = try await query.indexableEntries(now: now)

        XCTAssertNil(entry(for: credentialID, in: entries), "a credential row contributes no entry, not even its id")
        XCTAssertEqual(entries.map(\.id), [plainID], "only the plain row is indexable")
        XCTAssertFalse(entries.contains { $0.text.contains(token) }, "the full secret never reaches any index entry")
        // An independent interior fragment of the token (not its well-known prefix): even a
        // slice of the secret must not have leaked into any entry.
        XCTAssertFalse(entries.contains { $0.text.contains("AAAAAAAAAA") }, "not even an interior fragment of the secret is present")
    }

    // 3. The `redacted` flag masks independent of primaryType: a redacted .text row is
    // excluded just like a credential row.
    func testRedactedRowYieldsNoEntry() async throws {
        let redactedID = try await insertTextItem("was a secret", primaryType: .text, redacted: true)
        let plainID = try await insertTextItem("plain note")

        let entries = try await query.indexableEntries(now: now)

        XCTAssertNil(entry(for: redactedID, in: entries), "a redacted row is masked regardless of type")
        XCTAssertEqual(entries.map(\.id), [plainID])
    }

    // 4. A mis-promoted secret (a credential-shaped label sitting on a plain .text row)
    // is still excluded: the label half of shouldMaskPreview catches it.
    func testCredentialShapedLabelYieldsNoEntry() async throws {
        let shapedID = try await insertTextItem("token-ish content", primaryType: .text, labels: [.githubPAT])
        let plainID = try await insertTextItem("plain note")

        let entries = try await query.indexableEntries(now: now)

        XCTAssertNil(entry(for: shapedID, in: entries), "a credential-shaped label excludes the row even on a .text type")
        XCTAssertEqual(entries.map(\.id), [plainID])
    }

    // 5. An expired UNPINNED row is excluded before any decrypt (the fix-02 gate carried
    // into indexing), mirroring testFullPreviewReturnsNilForExpiredUnpinnedRow.
    func testExpiredUnpinnedRowYieldsNoEntry() async throws {
        try await insertTextItem("expired", expiresAt: now.addingTimeInterval(-60))
        let liveID = try await insertTextItem("live")

        let entries = try await query.indexableEntries(now: now)

        XCTAssertEqual(entries.map(\.id), [liveID], "an expired unpinned row is never indexed (not decrypted)")
    }

    // 6. An expired PINNED row still indexes: pinning is the explicit "keep past TTL"
    // override, everywhere it can apply.
    func testExpiredPinnedRowStillIndexed() async throws {
        let pinnedID = try await insertTextItem("pinned past ttl", expiresAt: now.addingTimeInterval(-60), pinned: true)

        let entries = try await query.indexableEntries(now: now)

        XCTAssertEqual(entries.map(\.id), [pinnedID], "a pinned row survives TTL and stays indexable")
        XCTAssertEqual(entry(for: pinnedID, in: entries)?.text, "pinned past ttl")
    }

    // 7. Rows with no decryptable plain text (an image-only row) and rows that collapse
    // to nothing (whitespace-only) produce no entry: no "(empty)" junk in the index.
    func testImageOnlyAndEmptyRowsYieldNoEntry() async throws {
        let imageID = try await insertImageItem()
        let whitespaceID = try await insertTextItem("   \n\t  ")
        let plainID = try await insertTextItem("real content")

        let entries = try await query.indexableEntries(now: now)

        XCTAssertNil(entry(for: imageID, in: entries), "an image-only row has no plain-text payload to index")
        XCTAssertNil(entry(for: whitespaceID, in: entries), "whitespace-only collapses to nothing -> no entry")
        XCTAssertEqual(entries.map(\.id), [plainID])
    }

    // 8. A clip longer than the budget indexes exactly `indexedTextBudget` characters,
    // bounding the worst-case in-memory trigram size.
    func testEntryTextCappedAtBudget() async throws {
        let huge = String(repeating: "a", count: SearchIndex.indexedTextBudget + 5_000)
        let id = try await insertTextItem(huge)

        let entries = try await query.indexableEntries(now: now)

        XCTAssertEqual(entry(for: id, in: entries)?.text.count, SearchIndex.indexedTextBudget,
                       "the entry text is capped at the per-row budget")
    }

    // 9. End to end, the "assert by querying for the secret" requirement: insert a
    // credential whose text carries a unique fragment and a plain row that does NOT,
    // build a REAL SearchIndex from indexableEntries, then query the index for that
    // fragment. The index is built and answering (the plain row proves it), and the
    // secret fragment simply is not there -> an EMPTY set. This is the direct,
    // unmissable proof that the index never contains the secret.
    func testSecretNeverMatchesThroughIndex() async throws {
        let secretFragment = "swordfish-hunter-2026"
        try await insertTextItem("login password \(secretFragment)", primaryType: .credential, labels: [.highEntropySecret])
        let plainID = try await insertTextItem("a perfectly public clipboard note")

        let index = SearchIndex()
        // Hoist the Sendable query actor + fixed clock so the @Sendable rebuild closure
        // doesn't capture the non-Sendable XCTestCase.
        let query = self.query!
        let now = self.now
        await index.rebuildIfNeeded { try await query.indexableEntries(now: now) }

        // The index IS built and answering: the plain row is findable, so an empty
        // secret-query result means "the secret is absent", not "the index is broken".
        let plainHit = await index.matchingIDs(for: "public clipboard")
        XCTAssertEqual(plainHit, [plainID], "the index is built and answering for the plain row")

        let secretQuery = await index.matchingIDs(for: secretFragment)
        XCTAssertEqual(secretQuery, [], "the secret fragment matches nothing: the credential row was never indexed")
    }

    // MARK: - feature-09: OCR fallback

    // 10. An image row with NO plain text falls back to its recognized-text payload: the
    // rebuild path picks OCR up through indexableEntries with no new populate code, and
    // the entry text is the shared single-line collapse.
    func testImageRowWithOCRPayloadYieldsEntry() async throws {
        let imageID = try await insertImageItem()
        let stored = try await store.attachOCRText(itemID: imageID, text: "receipt total 42\nline two", now: now)
        XCTAssertTrue(stored)

        let entries = try await query.indexableEntries(now: now)

        XCTAssertEqual(entries.map(\.id), [imageID], "the image row is indexable via its OCR payload")
        XCTAssertEqual(entry(for: imageID, in: entries)?.text, "receipt total 42 line two",
                       "the entry text is the single-line collapse of the recognized text")
    }

    // 11. Plain text is preferred over OCR (decision 3): a row carrying BOTH a plain-text
    // payload and a directly-attached OCR payload indexes by its plain text, never the OCR.
    func testPlainTextPreferredOverOCRPayload() async throws {
        let id = try await insertTextItem("the real clipboard text")
        // Attach an OCR payload directly at the store level (bypassing the capture gate that
        // would never OCR a text-bearing clip), to prove the read-side preference.
        let stored = try await store.attachOCRText(itemID: id, text: "stale ocr text", now: now)
        XCTAssertTrue(stored)

        let entries = try await query.indexableEntries(now: now)

        XCTAssertEqual(entries.map(\.id), [id])
        XCTAssertEqual(entry(for: id, in: entries)?.text, "the real clipboard text",
                       "plain text speaks for the row; the OCR payload is never read when plain text exists")
        XCTAssertFalse(entries.contains { $0.text.contains("stale ocr") }, "the OCR fallback never wins over plain text")
    }

    // 12. Defense in depth: a row that had OCR text attached while it was a normal image and was
    // THEN moved to Secure (feature-14) still yields NOTHING from indexableEntries. The attach now
    // refuses a masked row (ClipStore.attachOCRText), so attach-then-secure is the only route to a
    // masked row that still carries an OCR payload on disk; the read-side mask gate must exclude it
    // on any rebuild (e.g. after unlock), so the screenshot's recognized text never re-enters the
    // index.
    func testMaskedRowWithOCRPayloadYieldsNoEntry() async throws {
        // Attach OCR while the row is still a normal image (the attach succeeds)...
        let imageID = try await insertImageItem()
        let stored = try await store.attachOCRText(itemID: imageID, text: "secret in the screenshot", now: now)
        XCTAssertTrue(stored, "the OCR attach succeeds while the row is still a normal image")
        // ...then the user moves it to Secure: the row is masked, but its OCR payload is still on disk.
        let escalated = try await store.reclassifyAsCredential(id: imageID, credentialExpiresAt: nil, now: now)
        XCTAssertTrue(escalated, "the image row escalates to a secret")
        let plainID = try await insertTextItem("ordinary note")

        let entries = try await query.indexableEntries(now: now)

        XCTAssertNil(entry(for: imageID, in: entries), "a masked row contributes nothing, not even via its OCR payload")
        XCTAssertEqual(entries.map(\.id), [plainID])
        XCTAssertFalse(entries.contains { $0.text.contains("secret in the screenshot") },
                       "the OCR text of a masked row never reaches the index")
    }

    // 13. End to end, the done-criterion headless: an image row + attached OCR text builds
    // a REAL SearchIndex through indexableEntries, and a word "visible in the screenshot"
    // matches exactly that row (an absent word matches nothing).
    func testScreenshotWordMatchesThroughRealIndex() async throws {
        let imageID = try await insertImageItem()
        _ = try await store.attachOCRText(itemID: imageID, text: "wombat invoice march", now: now)
        // A plain control row that does NOT carry the screenshot word, proving the index is
        // built and answering rather than empty.
        let plainID = try await insertTextItem("a perfectly ordinary clipboard note")

        let index = SearchIndex()
        let query = self.query!
        let now = self.now
        await index.rebuildIfNeeded { try await query.indexableEntries(now: now) }

        let hit = await index.matchingIDs(for: "wombat")
        XCTAssertEqual(hit, [imageID], "a word visible in the screenshot finds exactly that image clip")

        // The index is genuinely built and answering (the control row is findable).
        let controlHit = await index.matchingIDs(for: "ordinary")
        XCTAssertEqual(controlHit, [plainID], "the index answers for the plain control row too")

        let miss = await index.matchingIDs(for: "zzzabsentzzz")
        XCTAssertEqual(miss, [], "a word absent from every clip matches nothing")
    }

    // MARK: - Helpers

    /// An image-only row (PNG payload, no plain-text UTI), so indexableEntries finds no
    /// decryptable preview text and skips it.
    @discardableResult
    private func insertImageItem() async throws -> UUID {
        let bytes = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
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
}
