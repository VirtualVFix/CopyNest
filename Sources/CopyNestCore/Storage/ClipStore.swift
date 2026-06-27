// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

public final class ClipStore: ClipStoring {
    /// Exposed so read-only consumers (HistoryQuery / panel) share the same configured queue.
    /// Once SQLCipher is wired via `prepareDatabase`, a separate `DatabaseQueue(path:)` would lack the cipher key.
    public let dbQueue: DatabaseQueue
    private let crypto: CryptoBox

    /// The migration identifiers that newly applied during this launch's migration, in order.
    /// AppDelegate logs one "Database migrated (vN)" per entry (feature-16); empty on a no-op launch.
    /// A `let` because ClipStore is `Sendable`: it is set once in init and never mutated after.
    public let appliedMigrationsThisLaunch: [String]

    public init(databasePath: String, crypto: CryptoBox) throws {
        var config = Configuration()
        config.prepareDatabase { db in
            // SQLCipher PRAGMA `key` is set here when linked against SQLCipher.
            // try db.execute(sql: "PRAGMA key = '<base64 master key>'")
        }
        let queue = try DatabaseQueue(path: databasePath, configuration: config)
        self.dbQueue = queue
        self.crypto = crypto
        self.appliedMigrationsThisLaunch = try Self.runMigrations(on: queue)
    }

    private static func runMigrations(on dbQueue: DatabaseQueue) throws -> [String] {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "items") { t in
                t.column("id", .text).primaryKey()
                t.column("captured_at", .double).notNull()
                t.column("last_seen_at", .double).notNull()
                t.column("expires_at", .double)
                t.column("primary_type", .text).notNull()
                t.column("source_bundle_id", .text)
                t.column("source_app_name", .text)
                t.column("source_device", .text).notNull()
                t.column("pinned", .boolean).notNull().defaults(to: false)
                t.column("redacted", .boolean).notNull().defaults(to: false)
                t.column("byte_size", .integer).notNull()
                t.column("content_hash", .blob).notNull().unique()
                t.column("labels_json", .text).notNull()
                t.column("key_id", .text).notNull()
                t.column("cloud_state", .text).notNull()
            }
            try db.create(table: "payloads") { t in
                t.column("item_id", .text).notNull().references("items", onDelete: .cascade)
                t.column("uti", .text).notNull()
                t.column("byte_size", .integer).notNull()
                t.column("ciphertext", .blob)
                t.column("blob_path", .text)
                // nonce/tag are NULL for external `.blob` refs; required for inline ciphertext.
                t.column("nonce", .blob)
                t.column("tag", .blob)
                t.check(sql: "(ciphertext IS NOT NULL AND nonce IS NOT NULL AND tag IS NOT NULL) OR (blob_path IS NOT NULL)")
                t.primaryKey(["item_id", "uti"])
            }
            try db.create(index: "items_captured_at_idx", on: "items", columns: ["captured_at"])
            try db.create(index: "items_pinned_idx", on: "items", columns: ["pinned"])
        }
        // v2: a nullable display name for image/file clips (a screenshot's filename, or a
        // synthesized "Image.png"). Plaintext metadata, same posture as source_app_name.
        migrator.registerMigration("v2") { db in
            try db.alter(table: "items") { t in
                t.add(column: "file_name", .text)
            }
        }
        // v3: the metadata-only activity log (feature-16). Same DB as items/payloads, so SQLCipher
        // (feature-10) encrypts it for free when it lands; until then plaintext at rest is fine
        // because every column is metadata (kind/action/level/category + a content-free message),
        // the same posture as source_app_name and the os.log lines.
        migrator.registerMigration("v3") { db in
            try db.create(table: "app_log") { t in
                t.column("id", .text).primaryKey()
                t.column("timestamp", .double).notNull()
                t.column("level", .text).notNull()
                t.column("category", .text).notNull()
                t.column("source", .text).notNull()
                t.column("kind", .text)        // nullable: notice rows only
                t.column("action", .text)      // nullable: notice .action transitions only
                // Threads a notice's transitions in the Logs view; metadata, never content.
                t.column("notice_id", .text)   // nullable: notice rows only
                t.column("message", .text).notNull()
            }
            // Newest-first reads and the age purge both order/filter by timestamp.
            try db.create(index: "app_log_timestamp_idx", on: "app_log", columns: ["timestamp"])
        }
        // Capture which identifiers actually ran this launch so AppDelegate can emit a one-line
        // "Database migrated (vN)". DatabaseMigrator does not surface "what I just ran", so diff the
        // applied set across migrate(). `appliedIdentifiers` order is not registration order, so we
        // filter our own ordered list to log newly-applied migrations in registration order.
        let registered = ["v1", "v2", "v3"]
        let before = try dbQueue.read { try Set(migrator.appliedIdentifiers($0)) }
        try migrator.migrate(dbQueue)
        let after = try dbQueue.read { try Set(migrator.appliedIdentifiers($0)) }
        return registered.filter { after.contains($0) && !before.contains($0) }
    }

    public func insert(_ item: ClipItem) async throws {
        try await dbQueue.write { db in
            let labelsJSON = String(
                data: try JSONEncoder().encode(item.classifierLabels.map(\.rawValue).sorted()),
                encoding: .utf8
            ) ?? "[]"

            try db.execute(sql: """
                INSERT OR REPLACE INTO items
                (id, captured_at, last_seen_at, expires_at, primary_type, source_bundle_id, source_app_name,
                 source_device, pinned, redacted, byte_size, content_hash, labels_json, key_id, cloud_state, file_name)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    item.id.uuidString,
                    item.capturedAt.timeIntervalSince1970,
                    item.capturedAt.timeIntervalSince1970,
                    item.expiresAt?.timeIntervalSince1970,
                    item.primaryType.rawValue,
                    item.sourceBundleID,
                    item.sourceAppName,
                    item.sourceDevice.rawValue,
                    item.pinned,
                    item.redacted,
                    item.byteSize,
                    item.contentHash,
                    labelsJSON,
                    item.encryption.keyID.uuidString,
                    item.cloudSyncState.rawValue,
                    item.fileName
                ])

            for ref in item.contentRefs {
                switch ref.storage {
                case .inline(let plaintext):
                    let aad = Data(item.id.uuidString.utf8) + Data(ref.uti.utf8)
                    let sealed = try self.crypto.seal(plaintext, aad: aad)
                    try db.execute(sql: """
                        INSERT INTO payloads (item_id, uti, byte_size, ciphertext, blob_path, nonce, tag)
                        VALUES (?, ?, ?, ?, NULL, ?, ?)
                        """, arguments: [
                            item.id.uuidString,
                            ref.uti,
                            ref.byteSize,
                            sealed.ciphertext,
                            sealed.nonce,
                            sealed.tag
                        ])
                case .blob(let url):
                    // v0.1: external blob path is stored unencrypted. CaptureCoordinator
                    // currently only emits .inline refs, so this path is unused; left wired
                    // for future large-file storage that will get its own encryption scheme.
                    try db.execute(sql: """
                        INSERT INTO payloads (item_id, uti, byte_size, ciphertext, blob_path, nonce, tag)
                        VALUES (?, ?, ?, NULL, ?, NULL, NULL)
                        """, arguments: [
                            item.id.uuidString,
                            ref.uti,
                            ref.byteSize,
                            url.path
                        ])
                }
            }
        }
    }

    public func attachOCRText(itemID: UUID, text: String, now: Date = Date()) async throws -> Bool {
        try await dbQueue.write { db in
            // Fifth notExpiredCondition carrier: OCR completes after capture, so the row
            // may have been purged, evicted, deleted, or expired meanwhile. A dead row
            // gets no new ciphertext. We read the row's CURRENT mask state in the SAME
            // transaction: if the user moved this image to Secure (feature-14) while OCR was
            // in flight, the row is now a secret, and attaching its recognized text (then
            // indexing it, since the caller gates the index add on this return) would re-expose
            // a now-secret screenshot's plaintext as a searchable confirmation oracle. The
            // OCR-side classifier alone misses this: it only drops credential-SHAPED text, not
            // an ordinary screenshot the user secured by hand. One read, no TOCTOU window.
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT primary_type, redacted, labels_json FROM items WHERE id = ? AND \(HistoryQuery.notExpiredCondition)",
                arguments: [itemID.uuidString, now.timeIntervalSince1970]
            ) else { return false }
            let primaryType = PrimaryType(rawValue: row["primary_type"]) ?? .other
            let redacted: Bool = row["redacted"]
            let labels = HistoryQuery.decodeLabels(row["labels_json"] ?? "[]")
            guard !HistoryQuery.shouldMaskPreview(primaryType: primaryType, redacted: redacted, labels: labels)
            else { return false } // secured mid-OCR: no OCR ciphertext, and (via the return) no index add

            let plaintext = Data(text.utf8)
            // Same AAD discipline as insert(): id + uti, byte-for-byte, or open() throws.
            let aad = Data(itemID.uuidString.utf8) + Data(PasteboardUTI.ocrText.utf8)
            let sealed = try self.crypto.seal(plaintext, aad: aad)
            // OR REPLACE on the (item_id, uti) PK: a re-attach (shouldn't happen in v1,
            // but the task is fire-and-forget) replaces rather than crashing on a
            // constraint violation. items.byte_size is deliberately NOT updated: it
            // records what the user copied; this row carries its own byte_size.
            try db.execute(sql: """
                INSERT OR REPLACE INTO payloads (item_id, uti, byte_size, ciphertext, blob_path, nonce, tag)
                VALUES (?, ?, ?, ?, NULL, ?, ?)
                """, arguments: [
                    itemID.uuidString,
                    PasteboardUTI.ocrText,
                    plaintext.count,
                    sealed.ciphertext,
                    sealed.nonce,
                    sealed.tag
                ])
            return true
        }
    }

    public func recentHash() async -> Data? {
        try? await dbQueue.read { db in
            try Data.fetchOne(db, sql: "SELECT content_hash FROM items ORDER BY captured_at DESC LIMIT 1")
        }
    }

    public func touchLastSeen(hash: Data) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE items SET last_seen_at = ? WHERE content_hash = ?",
                arguments: [Date().timeIntervalSince1970, hash]
            )
        }
    }

    /// Returns the ids it evicted so the caller can drop them from the in-memory
    /// search index (feature-03). SELECT-then-DELETE inside the one write transaction:
    /// same snapshot, no race; RETURNING was skipped to dodge SQLite-version sensitivity.
    @discardableResult
    public func enforceCapacity(maxItems: Int) async throws -> [UUID] {
        try await dbQueue.write { db in
            let unpinnedCount = try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM items WHERE pinned = 0"
            ) ?? 0
            guard unpinnedCount > maxItems else { return [] }
            let ids = try String.fetchAll(
                db,
                sql: "SELECT id FROM items WHERE pinned = 0 ORDER BY captured_at ASC LIMIT ?",
                arguments: [unpinnedCount - maxItems]
            )
            return try Self.deleteItems(ids: ids, in: db)
        }
    }

    /// Returns the ids it purged so the caller can drop them from the in-memory
    /// search index (feature-03). SELECT-then-DELETE inside the one write transaction.
    @discardableResult
    public func purgeExpired(now: Date = Date()) async throws -> [UUID] {
        try await dbQueue.write { db in
            let ids = try String.fetchAll(
                db,
                sql: "SELECT id FROM items WHERE pinned = 0 AND expires_at IS NOT NULL AND expires_at < ?",
                arguments: [now.timeIntervalSince1970]
            )
            return try Self.deleteItems(ids: ids, in: db)
        }
    }

    /// Deletes the given item ids in one IN-clause statement and returns them parsed
    /// back to UUIDs (the form callers forward to the search index). Shared by the
    /// purge and capacity paths; runs inside the caller's existing write transaction.
    private static func deleteItems(ids: [String], in db: Database) throws -> [UUID] {
        guard !ids.isEmpty else { return [] }
        try db.execute(
            sql: "DELETE FROM items WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ",")))",
            arguments: StatementArguments(ids)
        )
        return ids.compactMap(UUID.init(uuidString:))
    }

    /// No call sites today (Clear History is not yet wired). Whichever plan wires it
    /// must also wipe or prune the in-memory search index for the rows it deletes.
    public func deleteAll(preservePinned: Bool) async throws {
        try await dbQueue.write { db in
            if preservePinned {
                try db.execute(sql: "DELETE FROM items WHERE pinned = 0")
            } else {
                try db.execute(sql: "DELETE FROM items")
            }
        }
    }

    public func delete(id: UUID) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM items WHERE id = ?", arguments: [id.uuidString])
        }
    }

    public func setPinned(_ pinned: Bool, id: UUID) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "UPDATE items SET pinned = ? WHERE id = ?", arguments: [pinned, id.uuidString])
        }
    }

    /// Set or clear one row's TTL (ui-07 Set TTL). nil = keep forever, the same
    /// explicit-user-keep power as pinning. Metadata-only UPDATE; the fix-02 query gate,
    /// the purge cadences, and the panel's expiry reschedule all read the new value with
    /// no further work. Deliberately NOT on ClipStoring: that protocol is the capture
    /// seam, and capture never sets per-row TTLs.
    public func setExpiry(_ expiresAt: Date?, id: UUID) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE items SET expires_at = ? WHERE id = ?",
                arguments: [expiresAt?.timeIntervalSince1970, id.uuidString]
            )
        }
    }

    /// Move-to-secure (feature-14): escalate one stored clip to the Secrets category in place.
    /// One-way (an already-`.credential` row is a no-op) and atomic: the `primary_type` flip and the
    /// credential-TTL recompute land in a single write transaction so a reader never sees a
    /// half-secured row (masked-but-long-TTL, or old-category-but-short-TTL). It touches ONLY
    /// metadata columns: the ciphertext, nonce, tag, `content_hash` HMAC, and `key_id` stay
    /// byte-identical, so the payload still decrypts (the AAD is id+uti, category-free) and the
    /// dedupe fingerprint is unchanged. `credentialExpiresAt` is the credential-category TTL the
    /// caller counted FROM NOW (nil = the Secrets category is "forever"); it is applied only to
    /// UNPINNED rows, since pinning is the explicit "keep past TTL" override. Returns true when a
    /// row was escalated, false when it is gone or already `.credential`, so the caller logs +
    /// reloads only on a real change. Deliberately NOT on `ClipStoring`: that protocol is the
    /// capture seam, and capture never reclassifies (same call as `setExpiry`/`setPinned`).
    /// `now` gates the notExpiredCondition: an expired-but-unpurged unpinned row is a no-op, so the
    /// credential-TTL recompute can never un-expire (resurrect) a row already past its TTL (same
    /// discipline as `attachOCRText`); a pinned row is exempt, since pinning is the "keep past TTL".
    public func reclassifyAsCredential(id: UUID, credentialExpiresAt: Date?, now: Date = Date()) async throws -> Bool {
        try await dbQueue.write { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT primary_type, pinned FROM items WHERE id = ? AND \(HistoryQuery.notExpiredCondition)",
                arguments: [id.uuidString, now.timeIntervalSince1970]
            ) else { return false }                                   // gone or expired (purged/deleted/past TTL)
            let primaryType = PrimaryType(rawValue: row["primary_type"]) ?? .other
            guard primaryType != .credential else { return false }    // one-way: already secret
            try db.execute(
                sql: "UPDATE items SET primary_type = ? WHERE id = ?",
                arguments: [PrimaryType.credential.rawValue, id.uuidString]
            )
            let pinned: Bool = row["pinned"]
            if !pinned {
                // Pinned rows keep their override (purge ignores pinned anyway); an unpinned row gets
                // the credential TTL from now, so a secured clip can't outlive credential retention.
                try db.execute(
                    sql: "UPDATE items SET expires_at = ? WHERE id = ?",
                    arguments: [credentialExpiresAt?.timeIntervalSince1970, id.uuidString]
                )
            }
            return true
        }
    }
}
