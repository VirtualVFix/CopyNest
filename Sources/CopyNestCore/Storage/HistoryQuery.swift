// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

public struct HistoryRow: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let primaryType: PrimaryType
    public let sourceBundleID: String?
    public let sourceAppName: String?
    public let capturedAt: Date
    public let expiresAt: Date?
    public let pinned: Bool
    public let redacted: Bool
    public let byteSize: Int
    public let preview: String
    public let labels: Set<ClassifierLabel>
}

public actor HistoryQuery {
    private let dbQueue: DatabaseQueue
    private let crypto: CryptoBox

    public init(dbQueue: DatabaseQueue, crypto: CryptoBox) {
        self.dbQueue = dbQueue
        self.crypto = crypto
    }

    public func recent(limit: Int = 200, filter: PrimaryType? = nil, search: String? = nil) async throws -> [HistoryRow] {
        try await dbQueue.read { db in
            var sql = """
                SELECT items.id, primary_type, source_bundle_id, source_app_name,
                       captured_at, expires_at, pinned, redacted, byte_size, labels_json
                  FROM items
            """
            var args: [DatabaseValueConvertible] = []
            var conditions: [String] = []
            if let filter {
                conditions.append("primary_type = ?")
                args.append(filter.rawValue)
            }
            if let needle = search?.trimmingCharacters(in: .whitespacesAndNewlines), !needle.isEmpty {
                // v0.1 search scope: metadata only. Full-text search against decrypted previews
                // is tracked in HistoryRow.preview TODO below.
                conditions.append("(source_app_name LIKE ? OR source_bundle_id LIKE ?)")
                let like = "%\(needle)%"
                args.append(like)
                args.append(like)
            }
            if !conditions.isEmpty {
                sql += " WHERE " + conditions.joined(separator: " AND ")
            }
            sql += " ORDER BY pinned DESC, captured_at DESC LIMIT ?"
            args.append(limit)

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return rows.compactMap { row -> HistoryRow? in
                // A row whose primary key won't parse is corrupt; skip it rather than
                // minting a fresh UUID, which would surface as a phantom item every fetch.
                guard let id = UUID(uuidString: row["id"]) else { return nil }
                let labelsJSON: String = row["labels_json"] ?? "[]"
                let labels = (try? JSONDecoder().decode([String].self, from: Data(labelsJSON.utf8))) ?? []
                return HistoryRow(
                    id: id,
                    primaryType: PrimaryType(rawValue: row["primary_type"]) ?? .other,
                    sourceBundleID: row["source_bundle_id"],
                    sourceAppName: row["source_app_name"],
                    capturedAt: Date(timeIntervalSince1970: row["captured_at"]),
                    expiresAt: (row["expires_at"] as Double?).map { Date(timeIntervalSince1970: $0) },
                    pinned: row["pinned"],
                    redacted: row["redacted"],
                    byteSize: row["byte_size"],
                    // TODO(v0.2): populate by decrypting a short text preview from `payloads`.
                    // Until then row.preview stays empty and panel renders metadata only.
                    preview: "",
                    labels: Set(labels.compactMap(ClassifierLabel.init(rawValue:)))
                )
            }
        }
    }
}
