// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-21 H tests 5-11, 18-19: HistoryQuery instrumentation, over a real ClipStore + HistoryQuery on an
// in-memory DB (the ClipStoreTestCase harness). Fixtures seal literal plaintext through a real CryptoBox
// and corrupt specific stored bytes; nothing depends on timing, hardware, or the host keychain.
//
// COMPILE-FAIL RED until green (G step 2) builds the instrumentation. Shapes pinned (green finalizes):
//
//   HistoryRow.unreadable: Bool                                   // default false; set when a preview decrypt failed
//   actor HistoryQuery { func setFailureSink(_ sink: @escaping @Sendable (DecryptFailureSummary) -> Void) }
//   struct DecryptFailureSummary: Sendable, Equatable {
//       let newRowCount: Int                                      // rows failing this pass, deduped by the ledger
//       let perClass: [DecryptFailureClass: Int]
//       let itemIDs: [UUID]                                       // up to 5, metadata only
//       let mismatchKeyIDs: [UUID]                                // distinct stored key_ids seen (mismatch class)
//       let staleKeyIDCount: Int                                  // the log-only staleKeyIDMetadata anomaly
//       let activeKeyID: UUID }
//
// The metadata-only invariant (CLAUDE.md §6) is pinned end-to-end by DecryptFailureSweepTests (test 22);
// here the focus is fail-soft rendering + the per-(row,class)-per-session debounce.

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// Thread-safe box for the `@Sendable` HistoryQuery decrypt-failure sink (same pattern as SkipRecorder).
final class DecryptFailureSummaryRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [DecryptFailureSummary] = []
    func record(_ summary: DecryptFailureSummary) { lock.lock(); defer { lock.unlock() }; storage.append(summary) }
    var summaries: [DecryptFailureSummary] { lock.lock(); defer { lock.unlock() }; return storage }
    var last: DecryptFailureSummary? { summaries.last }
}

final class HistoryQueryDecryptFailureTests: ClipStoreTestCase {
    private var recorder: DecryptFailureSummaryRecorder!

    override func setUpWithError() throws {
        try super.setUpWithError()
        recorder = DecryptFailureSummaryRecorder()
    }

    override func tearDown() {
        recorder = nil
        super.tearDown()
    }

    private func attachSink() async {
        let recorder = self.recorder!
        await query.setFailureSink { recorder.record($0) }
    }

    /// Re-seal a row's plain-text payload under a FOREIGN key and point its `key_id` at that foreign
    /// keyID: the "sealed under a different key" fixture (E). Same AAD as the store used (id + uti), so
    /// the ONLY reason the active-key open fails is the wrong key, which is what a mismatch means.
    private func plantForeignSeal(itemID: UUID, plaintext: String, foreignKeyID: UUID,
                                  uti: String = PasteboardUTI.utf8PlainText) async throws {
        let foreignBox = CryptoBox(key: SymmetricKey(size: .bits256), keyID: foreignKeyID)
        let aad = Data(itemID.uuidString.utf8) + Data(uti.utf8)
        let sealed = try foreignBox.seal(Data(plaintext.utf8), aad: aad)
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE payloads SET ciphertext = ?, nonce = ?, tag = ? WHERE item_id = ? AND uti = ?",
                           arguments: [sealed.ciphertext, sealed.nonce, sealed.tag, itemID.uuidString, uti])
            try db.execute(sql: "UPDATE items SET key_id = ? WHERE id = ?",
                           arguments: [foreignKeyID.uuidString, itemID.uuidString])
        }
    }

    /// Right-length garbage ciphertext, key_id left matching the active key: an auth failure (tamper),
    /// not a mismatch. Nonce/tag stay valid-length, so GCM reaches authentication and rejects.
    private func tamperCiphertext(itemID: UUID, uti: String = PasteboardUTI.utf8PlainText) async throws {
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE payloads SET ciphertext = ? WHERE item_id = ? AND uti = ?",
                           arguments: [Data(repeating: 0xFF, count: 16), itemID.uuidString, uti])
        }
    }

    private func setKeyID(_ keyID: UUID, itemID: UUID) async throws {
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE items SET key_id = ? WHERE id = ?", arguments: [keyID.uuidString, itemID.uuidString])
        }
    }

    // MARK: - 5. mismatch row renders fail-soft and signals exactly once. SECURITY PIN.

    func testMismatchRowRendersFailSoftAndSignalsExactlyOnce() async throws {
        let id = try await insertTextItem("content sealed under a foreign key")
        try await plantForeignSeal(itemID: id, plaintext: "content sealed under a foreign key", foreignKeyID: UUID())
        await attachSink()

        // Two consecutive passes: fail-soft on both, one signal total.
        let rows1 = try await query.recent()
        let rows2 = try await query.recent()

        let row = try XCTUnwrap(rows1.first)
        XCTAssertEqual(row.id, id)
        XCTAssertTrue(row.unreadable, "a row that failed its preview decrypt is listed as unreadable, not silently absent")
        XCTAssertTrue(row.preview.isEmpty, "an unreadable row degrades to an empty preview, never crashes")
        XCTAssertEqual(rows2.count, 1, "the broken row is still LISTED on the second pass (fail-soft, not dropped)")

        XCTAssertEqual(recorder.summaries.count, 1, "exactly one summary across two passes (per-(row,class) debounce)")
        XCTAssertEqual(recorder.last?.newRowCount, 1)
        XCTAssertEqual(recorder.last?.perClass[.keyMismatch], 1, "a foreign-key row classifies as keyMismatch")
    }

    // MARK: - 6. tampered ciphertext signals authFailure class end to end.

    func testTamperedCiphertextSignalsAuthFailureClass() async throws {
        let id = try await insertTextItem("content that will be tampered")
        try await tamperCiphertext(itemID: id)      // key_id still the active key
        await attachSink()

        let rows = try await query.recent()
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.unreadable)
        XCTAssertTrue(row.preview.isEmpty)
        XCTAssertEqual(recorder.summaries.count, 1)
        XCTAssertEqual(recorder.last?.perClass[.authFailure], 1,
                       "tamper under a matching key_id is an auth failure, not a mismatch")
        XCTAssertNil(recorder.last?.perClass[.keyMismatch])
    }

    // MARK: - 7. a clean store stays completely silent.

    func testCleanStoreStaysCompletelySilent() async throws {
        _ = try await insertTextItem("hello world")
        _ = try await insertTextItem("second clean row")
        await attachSink()

        let rows = try await query.recent()
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { !$0.unreadable }, "no clean row is ever flagged unreadable")
        XCTAssertTrue(recorder.summaries.isEmpty, "a clean store fires no summary at all")
    }

    // MARK: - 8. debounce across reloads AND across other read surfaces on the same query instance.

    func testDebounceAcrossReloadsOnSameQueryInstance() async throws {
        let id = try await insertTextItem("broken across many reads")
        try await plantForeignSeal(itemID: id, plaintext: "broken across many reads", foreignKeyID: UUID())
        await attachSink()

        _ = try await query.recent()          // pass 1: signals
        _ = try await query.recent()          // pass 2: silent
        _ = try await query.fullPreview(for: id)   // touches the same broken row: silent
        _ = try await query.pasteRequest(for: id)  // touches the same broken row: silent

        XCTAssertEqual(recorder.summaries.count, 1, "the broken row signals once; later passes over it are silent")
    }

    // MARK: - Fable review FIX B (MEDIUM): a pass that runs BEFORE the sink is wired (the bootstrap
    // index-rebuild Task can win the race over AppDelegate.setFailureSink) must not silently mark the
    // events "seen" in the ledger and drop the summary forever this session. `reportFailures` must skip
    // ledger recording when `failureSink == nil`, so the events re-collect and surface on the first
    // post-sink pass.

    func testFailuresBeforeSinkWiringReCollectOnFirstPostSinkPass() async throws {
        let id = try await insertTextItem("content broken before the sink exists")
        try await plantForeignSeal(itemID: id, plaintext: "content broken before the sink exists", foreignKeyID: UUID())

        // Pass with NO sink attached yet: must not be recorded into the ledger as "seen".
        let earlyRows = try await query.recent()
        XCTAssertTrue(earlyRows.first?.unreadable ?? false, "fail-soft still holds with no sink wired")

        await attachSink()
        _ = try await query.recent()   // first pass AFTER the sink is wired

        XCTAssertEqual(recorder.summaries.count, 1,
                       "the first post-sink pass must deliver the summary, not silence it because a pre-sink pass already consumed the ledger entry")
        XCTAssertEqual(recorder.last?.newRowCount, 1)
    }

    // MARK: - 9. a fresh query instance re-notifies (documents the per-session, in-memory ledger, B1).

    func testFreshQueryInstanceReNotifiesAfterRestart() async throws {
        let id = try await insertTextItem("still broken next launch")
        try await plantForeignSeal(itemID: id, plaintext: "still broken next launch", foreignKeyID: UUID())
        await attachSink()
        _ = try await query.recent()
        XCTAssertEqual(recorder.summaries.count, 1)

        // A new HistoryQuery over the SAME db + crypto models a restart: fresh ledger, re-notify once.
        let recorder2 = DecryptFailureSummaryRecorder()
        let query2 = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        await query2.setFailureSink { recorder2.record($0) }
        _ = try await query2.recent()
        XCTAssertEqual(recorder2.summaries.count, 1, "a fresh session re-notifies for a still-broken row (deliberate)")
    }

    // MARK: - 10. a LYING key_id never gates the decrypt. SECURITY PIN: visibility never becomes data loss.

    func testKeyIDComparisonNeverGatesTheDecrypt() async throws {
        let id = try await insertTextItem("this content still decrypts fine")
        try await setKeyID(UUID(), itemID: id)   // key_id now lies; the PAYLOAD is untouched (active key opens it)
        await attachSink()

        let rows = try await query.recent()
        let row = try XCTUnwrap(rows.first)
        XCTAssertFalse(row.unreadable, "a working payload must never be flagged unreadable because its key_id column lies")
        XCTAssertEqual(row.preview, "this content still decrypts fine", "the decrypt still returns content")

        let summary = try XCTUnwrap(recorder.last, "the stale-key_id anomaly is surfaced (log-only)")
        XCTAssertEqual(summary.staleKeyIDCount, 1, "a lying-but-decryptable row is the staleKeyIDMetadata anomaly")
        XCTAssertEqual(summary.newRowCount, 0, "a successful decrypt is not a failure and posts no failure notice")
    }

    // MARK: - 11. a masked (credential) row never decrypts, so it can never be flagged unreadable. SECURITY PIN.

    func testMaskedRowNeverDecryptsAndNeverFlagsUnreadable() async throws {
        // Credential row whose payload is sealed under a foreign key: it WOULD fail if decrypted, but the
        // mask gate precedes any ciphertext read, so the preview path never touches it.
        let id = try await insertTextItem("ghp_thisisacredentialshapedtoken000000", primaryType: .credential)
        try await plantForeignSeal(itemID: id, plaintext: "ghp_thisisacredentialshapedtoken000000", foreignKeyID: UUID())
        await attachSink()

        let rows = try await query.recent()
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.primaryType, .credential)
        XCTAssertTrue(row.preview.isEmpty, "a credential row stays masked")
        XCTAssertFalse(row.unreadable, "the mask gate ran before any decrypt, so no decrypt-failure flag can attach")
        XCTAssertTrue(recorder.summaries.isEmpty, "no ciphertext read means no decrypt-failure event: the gate ordering holds")
    }

    // MARK: - 18. indexableEntries skips a broken row (no ghost) and counts it.

    func testIndexableEntriesSkipsBrokenRowAndCountsIt() async throws {
        let cleanID = try await insertTextItem("clean indexable text")
        let brokenID = try await insertTextItem("broken indexable text")
        try await plantForeignSeal(itemID: brokenID, plaintext: "broken indexable text", foreignKeyID: UUID())
        await attachSink()

        let entries = try await query.indexableEntries()
        let ids = entries.map(\.id)
        XCTAssertTrue(ids.contains(cleanID), "the clean row is indexed")
        XCTAssertFalse(ids.contains(brokenID), "the broken row contributes no index entry (no ghost)")

        XCTAssertEqual(recorder.summaries.count, 1, "the broken row is counted, not silently skipped")
        XCTAssertEqual(recorder.last?.newRowCount, 1)
    }

    // MARK: - 19. pasteRequest on a broken row returns nil (paste no-ops) and counts it.

    func testPasteRequestOnBrokenRowReturnsNilAndCounts() async throws {
        let id = try await insertTextItem("broken paste content")
        try await plantForeignSeal(itemID: id, plaintext: "broken paste content", foreignKeyID: UUID())
        await attachSink()

        let request = try await query.pasteRequest(for: id)
        XCTAssertNil(request, "a broken row yields no PasteRequest, so the paste silently no-ops")
        XCTAssertEqual(recorder.summaries.count, 1, "the paste-path decrypt failure is counted")
        XCTAssertEqual(recorder.last?.newRowCount, 1)
        XCTAssertEqual(recorder.last?.itemIDs, [id], "the summary carries the row id (metadata only)")
    }

    /// Insert an inline-PNG image row (the harness only ships `insertTextItem`). Mirrors
    /// `HistoryQueryImagePreviewTests.insertImageItem`, minimal single-PNG shape.
    @discardableResult
    private func insertImageItem(png: Data) async throws -> UUID {
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.png, storage: .inline(png), byteSize: png.count)],
            primaryType: .image,
            expiresAt: nil,
            pinned: false,
            redacted: false,
            byteSize: png.count,
            contentHash: Self.randomHash(),
            classifierLabels: [],
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    // MARK: - reveal-path instrumentation (the ONE sanctioned mask bypass). SECURITY PIN: the bypass
    // path is fail-soft AND instrumented -- a broken reveal returns nil and signals exactly once.

    func testRevealBypassOnBrokenRowFailsSoftAndSignalsOnce() async throws {
        let id = try await insertTextItem("content that reveal will fail to read")
        try await plantForeignSeal(itemID: id, plaintext: "content that reveal will fail to read", foreignKeyID: UUID())
        await attachSink()

        let revealed = try await query.revealContentBypassingMask(for: id)
        XCTAssertNil(revealed, "the sanctioned mask-bypass reveal fails soft to nil on a broken row, never crashes")
        XCTAssertEqual(recorder.summaries.count, 1, "the reveal path is instrumented: exactly one signal")
        XCTAssertEqual(recorder.last?.perClass[.keyMismatch], 1, "a foreign-key reveal failure is a key mismatch")
    }

    func testRevealBypassOnCleanCredentialRowReturnsContentSilently() async throws {
        // A credential row is masked on every PREVIEW path, but reveal is THE sanctioned bypass
        // (feature-05): a clean credential decrypts to its content and emits no decrypt-failure signal.
        let secret = "ghp_cleanbutrevealable0000000000000000"
        let id = try await insertTextItem(secret, primaryType: .credential)
        await attachSink()

        let revealed = try await query.revealContentBypassingMask(for: id)
        XCTAssertEqual(revealed, secret, "the sanctioned bypass returns a clean credential's content")
        XCTAssertTrue(recorder.summaries.isEmpty, "a clean reveal is completely silent")
    }

    // MARK: - fullPreview per-method emission: the broken row signals once and degrades to an empty
    // body; the clean row is untouched.

    func testFullPreviewOnBrokenRowFailsSoftAndSignalsOnceLeavingCleanRowIntact() async throws {
        let cleanID = try await insertTextItem("clean detail body")
        let brokenID = try await insertTextItem("broken detail body")
        try await plantForeignSeal(itemID: brokenID, plaintext: "broken detail body", foreignKeyID: UUID())
        await attachSink()

        let cleanDetail = try await query.fullPreview(for: cleanID)
        XCTAssertEqual(cleanDetail?.body, .text("clean detail body"), "the clean row's detail is unaffected")
        XCTAssertTrue(recorder.summaries.isEmpty, "reading a clean row through fullPreview emits nothing")

        let brokenDetail = try await query.fullPreview(for: brokenID)
        XCTAssertEqual(brokenDetail?.body, .text(""), "a broken row degrades to an empty body, never a crash or a missing detail")
        XCTAssertEqual(recorder.summaries.count, 1, "the broken row signals exactly once through fullPreview")
        XCTAssertEqual(recorder.last?.newRowCount, 1)
    }

    // MARK: - imagePayload per-method emission: a broken image payload fails soft to nil and counts once.

    func testImagePayloadOnBrokenImageRowReturnsNilAndCounts() async throws {
        let id = try await insertImageItem(png: Data("PNG-bytes-that-will-be-corrupted".utf8))
        try await plantForeignSeal(itemID: id, plaintext: "PNG-bytes-that-will-be-corrupted",
                                   foreignKeyID: UUID(), uti: PasteboardUTI.png)
        await attachSink()

        let bytes = try await query.imagePayload(for: id)
        XCTAssertNil(bytes, "a broken image payload fails soft to nil, never a crash")
        XCTAssertEqual(recorder.summaries.count, 1, "the image decrypt failure is counted once")
        XCTAssertEqual(recorder.last?.newRowCount, 1)
    }

    // MARK: - the staleKeyIDMetadata anomaly is debounced PER ITEM across passes and surfaces (extends
    // test 10's single pass): a lying-but-decryptable row surfaces once, then stays silent.

    func testStaleKeyIDAnomalyDebouncesPerItemAcrossPasses() async throws {
        let id = try await insertTextItem("content that decrypts under a lying key_id")
        try await setKeyID(UUID(), itemID: id)   // key_id now lies; payload still opens under the active key
        await attachSink()

        _ = try await query.recent()              // pass 1: the anomaly surfaces (log-only)
        _ = try await query.recent()              // pass 2: debounced
        _ = try await query.fullPreview(for: id)  // the same lying row via another surface: still debounced

        XCTAssertEqual(recorder.summaries.count, 1, "the staleKeyIDMetadata anomaly surfaces once per item per session")
        XCTAssertEqual(recorder.last?.staleKeyIDCount, 1)
        XCTAssertEqual(recorder.last?.newRowCount, 0, "the anomaly is never a failure and never a failure notice")
    }
}
