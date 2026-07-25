// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// Shared harness for tests that drive a real `ClipStore` + `HistoryQuery` over an
/// in-memory database, with ONE `CryptoBox` shared between the store (seals) and the
/// query (opens) so the seal -> store -> open round-trip is genuine. Subclasses add
/// their own assertions; the store never touches disk.
class ClipStoreTestCase: XCTestCase {
    var crypto: CryptoBox!
    var store: ClipStore!
    var query: HistoryQuery!

    override func setUpWithError() throws {
        crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
    }

    override func tearDown() {
        query = nil
        store = nil
        crypto = nil
    }

    /// Inserts a single plain-text item. `content_hash` is UNIQUE, so each call gets a
    /// distinct random hash; otherwise INSERT OR REPLACE would collapse rows.
    @discardableResult
    func insertTextItem(
        _ text: String,
        primaryType: PrimaryType = .text,
        redacted: Bool = false,
        labels: Set<ClassifierLabel> = [],
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        capturedAt: Date = Date(),
        expiresAt: Date? = nil,
        pinned: Bool = false,
        charCount: Int? = nil
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: primaryType,
            sourceBundleID: sourceBundleID,
            sourceAppName: sourceAppName,
            capturedAt: capturedAt,
            expiresAt: expiresAt,
            pinned: pinned,
            redacted: redacted,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            classifierLabels: labels,
            encryption: EncryptionMetadata(keyID: crypto.keyID),
            charCount: charCount
        )
        try await store.insert(item)
        return item.id
    }

    static func randomHash() -> Data {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
    }

    /// Reads `mask_head`/`mask_tail` straight off the row, bypassing `HistoryQuery`'s decrypt
    /// path -- the fragments are stored plaintext metadata, not part of the encrypted payload.
    /// Shared by every suite that pins fragment at-rest state (mask lifecycle, launch reconcile).
    func rawMaskColumns(for id: UUID) async throws -> (head: String?, tail: String?) {
        try await store.dbQueue.read { db in
            let row = try Row.fetchOne(db, sql: "SELECT mask_head, mask_tail FROM items WHERE id = ?", arguments: [id.uuidString])!
            return (row["mask_head"], row["mask_tail"])
        }
    }
}
