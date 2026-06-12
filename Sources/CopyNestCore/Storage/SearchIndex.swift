// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import os

/// One row of the in-memory search index: the item id and its normalized,
/// already-gated plain text. Built only for rows the mask and expiry gates
/// passed; in memory only, never persisted, never logged.
public struct SearchIndexEntry: Equatable, Sendable {
    public let id: UUID
    public let text: String
    public init(id: UUID, text: String) { self.id = id; self.text = text }
}

/// The seam between the index and its two clients: the capture path (writes) and
/// the panel view model (reads). Methods never throw: an index problem degrades
/// search, it must never fail a capture or a keystroke.
public protocol SearchIndexing: Sendable {
    func add(id: UUID, text: String) async
    func remove(ids: [UUID]) async
    /// nil = the index cannot answer (not built yet, wiped, degraded, or the
    /// needle does not qualify for trigram matching); the caller falls back to
    /// the preview-substring predicate. An empty set = ready, genuinely no match.
    func matchingIDs(for needle: String) async -> Set<UUID>?
}

public actor SearchIndex: SearchIndexing {
    private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "search")
    /// Per-row cap on indexed characters. Text payloads can be 4 MiB
    /// (maxInlineTextBytes); indexing megabytes per row buys nothing a user would
    /// type a search for and multiplies the in-memory trigram size. 16K characters
    /// covers any clip someone realistically searches by content.
    static let indexedTextBudget = 16_384

    /// nil = unavailable (never built, wiped by lock, or degraded after an error).
    /// Non-nil = the live in-memory database holding the one FTS5 table.
    private var dbQueue: DatabaseQueue?

    public init() {}

    private static func makeQueue() throws -> DatabaseQueue {
        var config = Configuration()
        config.prepareDatabase { db in
            // The index must never touch disk. The queue itself is in-memory (no
            // path), and temp_store=MEMORY keeps FTS merge/sort scratch off /tmp.
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
        }
        let queue = try DatabaseQueue(configuration: config) // in-memory database
        try queue.write { db in
            try db.create(virtualTable: "clip_fts", using: FTS5()) { t in
                // trigram: true substring matching, case-insensitive by default.
                // unicode61(+prefix) was rejected: token-prefix only, no infix match,
                // which fails the "substring" half of the design intent.
                t.tokenizer = FTS5TokenizerDescriptor(components: ["trigram"])
                t.column("text")
                t.column("id").notIndexed()
            }
        }
        return queue
    }

    /// Builds the index once. No-op while a live queue exists, so the panel-open
    /// caller is cheap; after wipe() (lock) or degrade() the next call rebuilds.
    /// The fresh queue is assigned BEFORE the entries fetch suspends, so a capture
    /// that interleaves lands its add() in the live queue; the delete-then-insert
    /// upsert makes the overlap with the batch idempotent.
    public func rebuildIfNeeded(entries: @Sendable () async throws -> [SearchIndexEntry]) async {
        guard dbQueue == nil else { return }
        do {
            let queue = try Self.makeQueue()
            dbQueue = queue
            let batch = try await entries()
            try await queue.write { db in
                for entry in batch { try Self.upsert(db, id: entry.id, text: entry.text) }
            }
        } catch {
            degrade(error)
        }
    }

    public func add(id: UUID, text: String) async {
        guard let dbQueue else { return } // not built: the next rebuild picks the row up
        do {
            try await dbQueue.write { db in try Self.upsert(db, id: id, text: text) }
        } catch {
            degrade(error)
        }
    }

    public func remove(ids: [UUID]) async {
        guard let dbQueue, !ids.isEmpty else { return }
        do {
            let strings = ids.map(\.uuidString)
            try await dbQueue.write { db in
                try db.execute(
                    sql: "DELETE FROM clip_fts WHERE id IN (\(strings.map { _ in "?" }.joined(separator: ",")))",
                    arguments: StatementArguments(strings)
                )
            }
        } catch {
            degrade(error)
        }
    }

    public func matchingIDs(for needle: String) async -> Set<UUID>? {
        guard let dbQueue else { return nil }
        guard let pattern = Self.matchPattern(for: needle) else { return nil }
        do {
            let ids = try await dbQueue.read { db in
                try String.fetchAll(
                    db,
                    sql: "SELECT id FROM clip_fts WHERE clip_fts MATCH ?",
                    arguments: [pattern]
                )
            }
            return Set(ids.compactMap(UUID.init(uuidString:)))
        } catch {
            degrade(error)
            return nil
        }
    }

    /// Lock / panic: drop the whole in-memory database. Releasing the queue closes
    /// the connection and frees its pages; nothing was ever on disk. Rebuild happens
    /// via rebuildIfNeeded on the next panel open (feature-05 will move that behind
    /// its auth gate).
    public func wipe() {
        dbQueue = nil
    }

    /// Any index error drops to unavailable rather than running half an index:
    /// under "narrows, never adds", a silently missing entry is an invisible
    /// content-search miss, while unavailable falls back to today's behavior.
    /// Error TYPE only, never content, never the needle (CLAUDE.md §6: the needle
    /// is user input and could itself be a secret being typed).
    private func degrade(_ error: Error) {
        Self.log.error("search index degraded: \(String(describing: type(of: error)), privacy: .public)")
        dbQueue = nil
    }

    /// Delete-then-insert so re-adding an id is idempotent. The DELETE is a linear
    /// scan over the UNINDEXED column; fine for a few thousand in-memory rows. A
    /// rowid map is the upgrade if profiling ever cares.
    private static func upsert(_ db: Database, id: UUID, text: String) throws {
        try db.execute(sql: "DELETE FROM clip_fts WHERE id = ?", arguments: [id.uuidString])
        try db.execute(sql: "INSERT INTO clip_fts (text, id) VALUES (?, ?)", arguments: [text, id.uuidString])
    }

    /// Builds the FTS5 MATCH pattern, or nil when the needle cannot use the trigram
    /// index. The rule: EVERY whitespace-separated term must be >= 3 characters
    /// (trigram matches nothing shorter, and one dead term would AND the whole
    /// query to zero). Each term becomes a quoted string (internal quotes doubled,
    /// so user input can never inject FTS5 syntax), joined with AND: every term
    /// must appear as a substring, anywhere, any order.
    static func matchPattern(for needle: String) -> String? {
        let terms = needle.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty, terms.allSatisfy({ $0.count >= 3 }) else { return nil }
        return terms
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            .joined(separator: " AND ")
    }

    /// What the index stores for a row: the same single-line whitespace collapse the
    /// preview uses (so any preview substring is also an index substring), capped at
    /// the budget. nil for content that collapses to nothing (whitespace-only).
    public static func normalizedEntryText(_ text: String) -> String? {
        let collapsed = HistoryQuery.collapseToSingleLine(text)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(indexedTextBudget))
    }
}
