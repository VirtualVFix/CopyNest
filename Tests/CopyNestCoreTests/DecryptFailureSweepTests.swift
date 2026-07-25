// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-21 H test 22: the §6 sentinel sweep over the WHOLE new signal path. Seed rows whose plaintext is
// a sentinel string, force all three failure classes plus the stale-key_id anomaly, then capture every
// value the new path renders (summary, event, and the notice built from a summary's count) and assert
// the sentinel plaintext, the stored ciphertext bytes, and the base64 of either never appear. Only
// ids / class labels / counts / keyIDs may ride. Mirrors MasterKeySecretSweepTests for this surface.
//
// COMPILE-FAIL RED until green builds the instrumentation + notice kinds. SECURITY PIN.

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

final class DecryptFailureSweepTests: ClipStoreTestCase {
    private let sentinel = "SWEEP-SENTINEL-PLAINTEXT-must-never-leak"

    private func foreignSeal(itemID: UUID, foreignKeyID: UUID, uti: String = PasteboardUTI.utf8PlainText) async throws {
        let box = CryptoBox(key: SymmetricKey(size: .bits256), keyID: foreignKeyID)
        let aad = Data(itemID.uuidString.utf8) + Data(uti.utf8)
        let sealed = try box.seal(Data(sentinel.utf8), aad: aad)
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE payloads SET ciphertext = ?, nonce = ?, tag = ? WHERE item_id = ? AND uti = ?",
                           arguments: [sealed.ciphertext, sealed.nonce, sealed.tag, itemID.uuidString, uti])
            try db.execute(sql: "UPDATE items SET key_id = ? WHERE id = ?",
                           arguments: [foreignKeyID.uuidString, itemID.uuidString])
        }
    }

    private func allCiphertexts() async throws -> [Data] {
        try await store.dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT ciphertext FROM payloads").compactMap { $0["ciphertext"] as Data? }
        }
    }

    func testNoContentLeaksAcrossTheEntireSignalPath() async throws {
        // One row per failure class + one stale-key_id anomaly (decryptable, but the key_id lies).
        let mismatchID  = try await insertTextItem(sentinel)
        try await foreignSeal(itemID: mismatchID, foreignKeyID: UUID())

        let authID = try await insertTextItem(sentinel)
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE payloads SET ciphertext = ? WHERE item_id = ? AND uti = ?",
                           arguments: [Data(repeating: 0xFF, count: 16), authID.uuidString, PasteboardUTI.utf8PlainText])
        }

        let corruptID = try await insertTextItem(sentinel)
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE payloads SET nonce = ? WHERE item_id = ? AND uti = ?",   // truncated nonce
                           arguments: [Data(repeating: 0x00, count: 4), corruptID.uuidString, PasteboardUTI.utf8PlainText])
        }

        let anomalyID = try await insertTextItem(sentinel)
        try await store.dbQueue.write { db in
            try db.execute(sql: "UPDATE items SET key_id = ? WHERE id = ?", arguments: [UUID().uuidString, anomalyID.uuidString])
        }

        // Collect every summary the new signal path emits, across every reading surface.
        let recorder = DecryptFailureSummaryRecorder()
        await query.setFailureSink { recorder.record($0) }
        _ = try await query.recent()
        _ = try await query.indexableEntries()
        for id in [mismatchID, authID, corruptID, anomalyID] { _ = try await query.pasteRequest(for: id) }

        // The sanctioned mask-bypass reveal path is a decrypt surface too; sweep its summaries as well,
        // over a FRESH ledger so the (already-seen) pairs re-surface and get collected here.
        let revealQuery = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        await revealQuery.setFailureSink { recorder.record($0) }
        for id in [mismatchID, authID, corruptID] { _ = try await revealQuery.revealContentBypassingMask(for: id) }

        XCTAssertFalse(recorder.summaries.isEmpty, "the sweep needs a non-empty signal path to check")

        // Every string the new path could leak through: summary projections + the notices built from a
        // summary's count. (Readable-row previews are deliberately NOT swept: content there is expected.)
        var strings: [String] = []
        for summary in recorder.summaries {
            strings.append(String(describing: summary))
            strings.append(String(reflecting: summary))
            if summary.newRowCount > 0 {
                let notice = UserNotice.decryptFailure(count: summary.newRowCount)
                strings.append(notice.title)
                strings.append(notice.message)
                strings.append(contentsOf: notice.actions.map(\.title))
            }
        }
        let fallback = UserNotice.secureEnclaveFallback()
        strings.append(contentsOf: [fallback.title, fallback.message] + fallback.actions.map(\.title))

        // Forbidden needles: the plaintext sentinel and every stored ciphertext blob, in raw + base64.
        var forbidden: [String] = [sentinel, Data(sentinel.utf8).base64EncodedString()]
        for ct in try await allCiphertexts() {
            forbidden.append(ct.base64EncodedString())
            forbidden.append(ct.map { String(format: "%02x", $0) }.joined())
        }

        for text in strings {
            for needle in forbidden where !needle.isEmpty {
                XCTAssertFalse(text.contains(needle),
                               "the decrypt-failure signal path leaked content/ciphertext: found a forbidden needle in \(text)")
            }
        }
    }
}
