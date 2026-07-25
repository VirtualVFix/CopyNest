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
    /// Display name for image/file clips (a screenshot's filename or a synthesized "Image.png");
    /// nil for text. Plaintext metadata, not clipboard content.
    public let fileName: String?
    /// fix-16 C: the recency sort key (`recent()` orders by this, not `capturedAt`), so a
    /// frequently re-copied row's displayed age agrees with its position in the list. nil default
    /// only spares existing test fixtures; production always populates it from the NOT NULL
    /// `last_seen_at` column.
    public let lastSeenAt: Date?
    /// feature-17: the plain-text character count written at capture, or nil for an image-only
    /// clip or an older row. Metadata read only (the `char_count` column); never a decrypt.
    public let charCount: Int?
    /// feature-17 (2026-07-05 revision): the stored partial-identification fragments (the
    /// `mask_head`/`mask_tail` columns), or nil/nil for a non-secret row, a hideAll-styled
    /// capture, or a row whose length failed the short-secret guard. Metadata read only; never a
    /// decrypt. Render-time slicing (e.g. showTail's 3-of-4 suffix) happens in
    /// `SecretMaskPolicy.renderFragments`, not here.
    public let maskHead: String?
    public let maskTail: String?
    /// fix-21 E2: true when this row's preview-path plain-text decrypt failed this pass (any
    /// `DecryptFailureClass`). Listed, never masked, never silently absent: the panel renders the
    /// neutral "Can't read this item" caption via `RowDisplayText.unreadable`. A secret row never
    /// reaches a preview decrypt (the mask gate precedes it), so it can never be flagged from here.
    public let unreadable: Bool

    // Explicit init so the feature-17 fields can default; otherwise the synthesized memberwise
    // init would force every existing call site (and test) to pass them.
    public init(
        id: UUID,
        primaryType: PrimaryType,
        sourceBundleID: String?,
        sourceAppName: String?,
        capturedAt: Date,
        expiresAt: Date?,
        pinned: Bool,
        redacted: Bool,
        byteSize: Int,
        preview: String,
        labels: Set<ClassifierLabel>,
        unreadable: Bool = false,
        fileName: String? = nil,
        charCount: Int? = nil,
        maskHead: String? = nil,
        maskTail: String? = nil,
        lastSeenAt: Date? = nil
    ) {
        self.id = id
        self.primaryType = primaryType
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.capturedAt = capturedAt
        self.expiresAt = expiresAt
        self.pinned = pinned
        self.redacted = redacted
        self.byteSize = byteSize
        self.preview = preview
        self.labels = labels
        self.unreadable = unreadable
        self.fileName = fileName
        self.charCount = charCount
        self.maskHead = maskHead
        self.maskTail = maskTail
        self.lastSeenAt = lastSeenAt
    }
}

/// The pane/peek's read model. Value-type Sendable so it crosses the HistoryQuery
/// actor -> MainActor boundary; Equatable so tests compare directly. Deliberately
/// carries NO pinned flag: every field is immutable for a row's lifetime, so a
/// reload that keeps the selection never needs to re-fetch the detail.
public struct ItemDetail: Equatable, Sendable {
    public enum Body: Equatable, Sendable {
        /// The mask gate fired before any decrypt; the detail carries no content.
        case masked
        /// The full decrypted plain text (newlines preserved, no length cap).
        /// In memory only; never persisted, never logged.
        case text(String)
        /// The full decrypted image bytes (PNG/TIFF/...), for the detail-pane preview.
        /// Same contract as `.text`: in memory only, never persisted, never logged. Only
        /// produced for a non-masked image row (the mask gate runs first).
        case image(Data)
    }
    public struct Format: Equatable, Sendable {
        public let uti: String
        public let byteSize: Int
    }
    public let id: UUID
    public let body: Body
    public let formats: [Format]      // metadata read; no decrypt
    public let sourceAppName: String?
    public let sourceBundleID: String?
    public let capturedAt: Date
    public let expiresAt: Date?
    public let byteSize: Int
    /// Display name for image/file clips (a screenshot's filename or a synthesized "Image.png");
    /// nil for text. Plaintext metadata, not clipboard content.
    public let fileName: String?

    // Explicit init so `fileName` defaults to nil and existing call sites/tests need no change.
    public init(
        id: UUID,
        body: Body,
        formats: [Format],
        sourceAppName: String?,
        sourceBundleID: String?,
        capturedAt: Date,
        expiresAt: Date?,
        byteSize: Int,
        fileName: String? = nil
    ) {
        self.id = id
        self.body = body
        self.formats = formats
        self.sourceAppName = sourceAppName
        self.sourceBundleID = sourceBundleID
        self.capturedAt = capturedAt
        self.expiresAt = expiresAt
        self.byteSize = byteSize
        self.fileName = fileName
    }
}

/// fix-11 review finding 2: the one seam `HistoryPanelViewModel.toggleReveal`'s decrypt goes
/// through, mirroring `SearchIndexing` above -- production always resolves to the real
/// `HistoryQuery` (an actor, already a structural match), tests inject a fake that PARKS the
/// call so the post-decrypt re-check (state can flip while the read is in flight) can be pinned
/// deterministically, with no sleep. Not a general HistoryQuery abstraction: every other query
/// call stays on the concrete actor.
public protocol RevealBypassing: Sendable {
    func revealContentBypassingMask(for id: UUID, now: Date) async throws -> String?
}

public actor HistoryQuery: RevealBypassing {
    private let dbQueue: DatabaseQueue
    private let crypto: CryptoBox
    /// fix-21 B1: per-session, in-memory debounce over every decrypt-failure event this instance
    /// observes. Not persisted -- a fresh actor instance (a restart) gets a fresh ledger.
    private var failureLedger = DecryptFailureLedger()
    /// fix-21 B3: the data-out sink, set once by the app layer (mirrors `CaptureCoordinator.onSkip`).
    /// `HistoryQuery` imports neither the log store nor the notice center.
    private var failureSink: (@Sendable (DecryptFailureSummary) -> Void)?

    // Preview is built from the plain-text payload only; never from rtf/html/image/file UTIs.
    private static let previewUTI = PasteboardUTI.utf8PlainText
    /// The preview truncation budget every text preview is capped at. fix-25 demoted this back to
    /// private: the render layer's real-size glyph-run cap (its only external consumer) is gone.
    private static let previewCharBudget = 140

    /// Decode the stored `labels_json` blob into the typed set, tolerating malformed JSON.
    /// Internal (not private) so ClipStore.attachOCRText can reconstruct a row's labels to run the
    /// SAME `shouldMaskPreview` gate when it re-checks the row's current mask state.
    static func decodeLabels(_ json: String) -> Set<ClassifierLabel> {
        let raw = (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
        return Set(raw.compactMap(ClassifierLabel.init(rawValue:)))
    }

    public init(dbQueue: DatabaseQueue, crypto: CryptoBox) {
        self.dbQueue = dbQueue
        self.crypto = crypto
    }

    /// fix-21 B3: register the decrypt-failure sink. Set once by the app layer; while the sink is
    /// nil (the default) nothing is delivered AND nothing enters the ledger, so failures observed
    /// before wiring re-collect and surface on the first post-sink pass (review fold B).
    public func setFailureSink(_ sink: @escaping @Sendable (DecryptFailureSummary) -> Void) {
        failureSink = sink
    }

    /// fix-21 B2: filters `events`/`staleKeyIDs` through the per-session ledger and, when anything
    /// new survives, delivers exactly ONE summary for this pass. Called at the end of every public
    /// content-reading method, after its `dbQueue.read` block returns.
    ///
    /// Fable-review FIX B: a pass with no sink wired yet (e.g. the bootstrap search-index rebuild Task
    /// can win the race over `AppDelegate.setFailureSink`) must NOT record into the ledger. Recording
    /// unconditionally would mark this pass's pairs "seen" while there is nowhere to deliver the
    /// summary, silencing them forever this session -- the ledger would filter them out as
    /// already-reported on every later pass, even after a sink is finally attached.
    private func reportFailures(_ events: [DecryptFailureEvent], staleKeyIDs: Set<UUID>) {
        guard let failureSink else { return }
        let newEvents = failureLedger.record(events)
        let newStale = failureLedger.recordStaleKeyIDs(staleKeyIDs)
        guard let summary = DecryptFailureSummary.build(
            newEvents: newEvents, newStaleKeyIDs: newStale, activeKeyID: crypto.keyID
        ) else { return }
        failureSink(summary)
    }

    /// Expiry visibility gate, shared by every content query and by
    /// ClipStore.attachOCRText (the post-capture OCR attach must not write to a row
    /// that died while recognition ran). Internal so ClipStore reuses the ONE
    /// predicate; forking it is how filter and purge drift. Pinned rows are exempt
    /// (pinning means "keep past TTL", ui-03). `>= now` mirrors purgeExpired's `< now`.
    /// Binds one argument: `now.timeIntervalSince1970`.
    static let notExpiredCondition = "(pinned = 1 OR expires_at IS NULL OR expires_at >= ?)"

    /// Excludes CopyNest-internal payload UTIs (e.g. the feature-09 OCR derivative) from a
    /// payloads read. The OCR text is an extra encrypted row, never a pasteboard format the
    /// user copied, so every public read of a row's payloads (paste, detail formats) hides
    /// it through this ONE predicate; forking the literal across reads is how one path leaks
    /// it. Binds one argument: `PasteboardUTI.ocrText`.
    private static let publicPayloadCondition = "uti <> ?"

    /// fix-22: escapes a search needle for a `LIKE ... ESCAPE '\'` clause so `%`/`_` match
    /// literally instead of acting as SQL wildcards. Backslash MUST be escaped first -- escaping
    /// it after `%`/`_` would double-escape the backslashes those two just introduced.
    static func escapeLikeNeedle(_ needle: String) -> String {
        needle
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    public func recent(
        limit: Int = 200,
        filter: PrimaryType? = nil,
        search: String? = nil,
        now: Date = Date()
    ) async throws -> [HistoryRow] {
        let result = try await dbQueue.read { db -> (rows: [HistoryRow], events: [DecryptFailureEvent], staleKeyIDs: Set<UUID>) in
            var passEvents: [DecryptFailureEvent] = []
            var passStaleKeyIDs: Set<UUID> = []
            var sql = """
                SELECT items.id, primary_type, source_bundle_id, source_app_name,
                       captured_at, last_seen_at, expires_at, pinned, redacted, byte_size, labels_json, file_name,
                       char_count, mask_head, mask_tail, key_id
                  FROM items
            """
            var args: [DatabaseValueConvertible] = []
            // Hide expired rows at the query so they can't be seen even before a purge runs.
            var conditions: [String] = [Self.notExpiredCondition]
            args.append(now.timeIntervalSince1970)
            if let filter {
                conditions.append("primary_type = ?")
                args.append(filter.rawValue)
            }
            if let needle = search?.trimmingCharacters(in: .whitespacesAndNewlines), !needle.isEmpty {
                // v0.1 SQL search scope: metadata only (app/bundle). Content search runs in the
                // view-model as a substring match over the decrypted preview; FTS5 is feature-03.
                // fix-22: without ESCAPE, a literal `%`/`_` in the needle acts as a SQL wildcard
                // against these columns instead of matching literally.
                conditions.append("(source_app_name LIKE ? ESCAPE '\\' OR source_bundle_id LIKE ? ESCAPE '\\')")
                let like = "%\(Self.escapeLikeNeedle(needle))%"
                args.append(like)
                args.append(like)
            }
            sql += " WHERE " + conditions.joined(separator: " AND ")
            // fix-16 C: last_seen_at, not captured_at -- a bumped row surfaces first, matching the
            // "last seen just now" age the UI now renders for it (HistoryRowView/QuickStripView).
            sql += " ORDER BY pinned DESC, last_seen_at DESC LIMIT ?"
            args.append(limit)

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            let historyRows = rows.compactMap { row -> HistoryRow? in
                // A row whose primary key won't parse is corrupt; skip it rather than
                // minting a fresh UUID, which would surface as a phantom item every fetch.
                guard let id = UUID(uuidString: row["id"]) else { return nil }
                let primaryType = PrimaryType(rawValue: row["primary_type"]) ?? .other
                let redacted: Bool = row["redacted"]
                let labels = Self.decodeLabels(row["labels_json"] ?? "[]")
                let rowKeyID = UUID(uuidString: row["key_id"]) ?? crypto.keyID

                let (preview, unreadable) = Self.previewText(
                    db: db,
                    itemID: id,
                    primaryType: primaryType,
                    redacted: redacted,
                    labels: labels,
                    rowKeyID: rowKeyID,
                    crypto: crypto,
                    events: &passEvents,
                    staleKeyIDs: &passStaleKeyIDs
                )

                return HistoryRow(
                    id: id,
                    primaryType: primaryType,
                    sourceBundleID: row["source_bundle_id"],
                    sourceAppName: row["source_app_name"],
                    capturedAt: Date(timeIntervalSince1970: row["captured_at"]),
                    expiresAt: (row["expires_at"] as Double?).map { Date(timeIntervalSince1970: $0) },
                    pinned: row["pinned"],
                    redacted: redacted,
                    byteSize: row["byte_size"],
                    preview: preview,
                    labels: labels,
                    unreadable: unreadable,
                    fileName: row["file_name"],
                    charCount: row["char_count"],
                    maskHead: row["mask_head"],
                    maskTail: row["mask_tail"],
                    lastSeenAt: Date(timeIntervalSince1970: row["last_seen_at"])
                )
            }
            return (historyRows, passEvents, passStaleKeyIDs)
        }
        reportFailures(result.events, staleKeyIDs: result.staleKeyIDs)
        return result.rows
    }

    /// Decrypts a row's full content for pasting. Unlike the preview, this returns the
    /// actual bytes of every inline payload so the caller can place them on the
    /// pasteboard. `concealed` uses the same secret predicate as the preview gate, so a
    /// re-placed credential is marked ConcealedType downstream. Returns nil if the row
    /// is gone or has no decryptable inline payload.
    public func pasteRequest(for id: UUID, now: Date = Date()) async throws -> PasteRequest? {
        let result = try await dbQueue.read { db -> (request: PasteRequest?, events: [DecryptFailureEvent], staleKeyIDs: Set<UUID>) in
            var passEvents: [DecryptFailureEvent] = []
            var passStaleKeyIDs: Set<UUID> = []
            // Same expiry gate as recent(): a row that expired while the panel sat open
            // must not be decryptable for paste.
            guard let itemRow = try Row.fetchOne(
                db,
                sql: """
                    SELECT primary_type, source_bundle_id, redacted, labels_json, key_id FROM items
                     WHERE id = ? AND \(Self.notExpiredCondition)
                    """,
                arguments: [id.uuidString, now.timeIntervalSince1970]
            ) else { return (nil, [], []) }

            let primaryType = PrimaryType(rawValue: itemRow["primary_type"]) ?? .other
            let redacted: Bool = itemRow["redacted"]
            let labels = Self.decodeLabels(itemRow["labels_json"] ?? "[]")
            let rowKeyID = UUID(uuidString: itemRow["key_id"]) ?? crypto.keyID
            let concealed = Self.shouldMaskPreview(primaryType: primaryType, redacted: redacted, labels: labels)

            // Pasting reproduces the original clip; the OCR derivative (feature-09) never
            // reaches the pasteboard, so exclude internal UTIs from the payload read.
            let payloadRows = try Row.fetchAll(
                db,
                sql: "SELECT uti, ciphertext, nonce, tag FROM payloads WHERE item_id = ? AND \(Self.publicPayloadCondition)",
                arguments: [id.uuidString, PasteboardUTI.ocrText]
            )
            var formats: [PasteRequest.Format] = []
            var plainText: String?
            let idBytes = Data(id.uuidString.utf8) // constant across this item's payloads
            for prow in payloadRows {
                let uti: String = prow["uti"]
                guard
                    let ciphertext = prow["ciphertext"] as Data?,
                    let nonce = prow["nonce"] as Data?,
                    let tag = prow["tag"] as Data?
                else { continue } // external blob refs carry no inline ciphertext
                let aad = idBytes + Data(uti.utf8)
                let sealed = SealedPayload(ciphertext: ciphertext, nonce: nonce, tag: tag, keyID: rowKeyID)
                switch Self.attemptOpen(sealed, aad: aad, itemID: id, uti: uti, rowKeyID: rowKeyID, crypto: crypto) {
                case .success(let data):
                    if rowKeyID != crypto.keyID { passStaleKeyIDs.insert(id) }
                    formats.append(PasteRequest.Format(uti: uti, data: data))
                    if uti == Self.previewUTI { plainText = String(data: data, encoding: .utf8) }
                case .failure(let event):
                    passEvents.append(event)
                }
            }
            guard !formats.isEmpty else { return (nil, passEvents, passStaleKeyIDs) }
            let request = PasteRequest(
                formats: formats,
                plainText: plainText,
                concealed: concealed,
                sourceBundleID: itemRow["source_bundle_id"]
            )
            return (request, passEvents, passStaleKeyIDs)
        }
        reportFailures(result.events, staleKeyIDs: result.staleKeyIDs)
        return result.request
    }

    /// The pane/peek read model: full decrypted text for a non-secret row, or a masked
    /// body for a secret-shaped one, plus metadata. The ordering IS the security: (1) the
    /// `items` fetch carries `notExpiredCondition` bound to `now`, so an expired unpinned
    /// row returns nil before any metadata read or decrypt (the fix-02 gate, same as
    /// `pasteRequest`); (2) the format list is a metadata-only SELECT (no ciphertext
    /// column); (3) `shouldMaskPreview` runs before any ciphertext SELECT / `crypto.open`,
    /// so a masked row returns `body == .masked` and `fullText` is never called. Full text
    /// is in memory only, never persisted, never logged.
    public func fullPreview(for id: UUID, now: Date = Date()) async throws -> ItemDetail? {
        let result = try await dbQueue.read { db -> (detail: ItemDetail?, events: [DecryptFailureEvent], staleKeyIDs: Set<UUID>) in
            var passEvents: [DecryptFailureEvent] = []
            var passStaleKeyIDs: Set<UUID> = []
            guard let itemRow = try Row.fetchOne(
                db,
                sql: """
                    SELECT primary_type, source_bundle_id, source_app_name, captured_at,
                           expires_at, redacted, byte_size, labels_json, file_name, key_id FROM items
                     WHERE id = ? AND \(Self.notExpiredCondition)
                    """,
                arguments: [id.uuidString, now.timeIntervalSince1970]
            ) else { return (nil, [], []) }

            // The detail's format list shows pasteboard formats the user copied; the OCR
            // derivative (feature-09) is an internal payload, not one of them.
            let formats = try Row.fetchAll(
                db,
                sql: "SELECT uti, byte_size FROM payloads WHERE item_id = ? AND \(Self.publicPayloadCondition)",
                arguments: [id.uuidString, PasteboardUTI.ocrText]
            ).map { ItemDetail.Format(uti: $0["uti"], byteSize: $0["byte_size"]) }

            let primaryType = PrimaryType(rawValue: itemRow["primary_type"]) ?? .other
            let redacted: Bool = itemRow["redacted"]
            let labels = Self.decodeLabels(itemRow["labels_json"] ?? "[]")
            let rowKeyID = UUID(uuidString: itemRow["key_id"]) ?? crypto.keyID

            // Mask gate BEFORE any ciphertext SELECT / decrypt: a secret never reaches
            // fullText/decryptBestImagePayload, so body == .masked carries no content. An
            // image clip previews its bytes; everything else previews its plain text.
            let body: ItemDetail.Body
            if Self.shouldMaskPreview(primaryType: primaryType, redacted: redacted, labels: labels) {
                body = .masked
            } else if primaryType == .image, let imageData = Self.decryptBestImagePayload(
                db: db, itemID: id, rowKeyID: rowKeyID, crypto: crypto, events: &passEvents, staleKeyIDs: &passStaleKeyIDs
            ) {
                body = .image(imageData)
            } else {
                body = .text(Self.fullText(
                    db: db, itemID: id, rowKeyID: rowKeyID, crypto: crypto, events: &passEvents, staleKeyIDs: &passStaleKeyIDs
                ))
            }

            let detail = ItemDetail(
                id: id,
                body: body,
                formats: formats,
                sourceAppName: itemRow["source_app_name"],
                sourceBundleID: itemRow["source_bundle_id"],
                capturedAt: Date(timeIntervalSince1970: itemRow["captured_at"]),
                expiresAt: (itemRow["expires_at"] as Double?).map { Date(timeIntervalSince1970: $0) },
                byteSize: itemRow["byte_size"],
                fileName: itemRow["file_name"]
            )
            return (detail, passEvents, passStaleKeyIDs)
        }
        reportFailures(result.events, staleKeyIDs: result.staleKeyIDs)
        return result.detail
    }

    /// THE ONE SANCTIONED MASK BYPASS (feature-05 inline reveal). Decrypts a row's
    /// plain-text payload WITHOUT running shouldMaskPreview, so it can return a
    /// credential's content. The compiler cannot enforce the call rules (any Core API
    /// is callable by future code); this contract, the single call site, and the
    /// feature-05 tests are the protection:
    ///   1. The caller MUST have passed the AuthGating gate on this same invocation
    ///      path. The only sanctioned caller is HistoryPanelViewModel.toggleReveal,
    ///      after authenticate() returned true.
    ///   2. The result is in-memory only, renders only through the display shims'
    ///      revealedText slot, is never logged, never indexed, never persisted, and
    ///      is cleared on panel hide and lock.
    ///   3. The expiry gate still applies (sixth notExpiredCondition carrier): an
    ///      expired unpinned secret stays unrevealable; reveal must not resurrect it.
    /// Returns nil for a missing/expired row or one with no decryptable plain text.
    public func revealContentBypassingMask(for id: UUID, now: Date = Date()) async throws -> String? {
        let result = try await dbQueue.read { db -> (text: String?, events: [DecryptFailureEvent], staleKeyIDs: Set<UUID>) in
            var passEvents: [DecryptFailureEvent] = []
            var passStaleKeyIDs: Set<UUID> = []
            guard let itemRow = try Row.fetchOne(
                db,
                sql: "SELECT key_id FROM items WHERE id = ? AND \(Self.notExpiredCondition)",
                arguments: [id.uuidString, now.timeIntervalSince1970]
            ) else { return (nil, [], []) }
            let rowKeyID = UUID(uuidString: itemRow["key_id"]) ?? crypto.keyID
            let text = Self.decryptPreviewTextTracked(
                db: db, itemID: id, rowKeyID: rowKeyID, crypto: crypto, events: &passEvents, staleKeyIDs: &passStaleKeyIDs
            )
            return (text, passEvents, passStaleKeyIDs)
        }
        reportFailures(result.events, staleKeyIDs: result.staleKeyIDs)
        return result.text
    }

    /// Decrypts a row's best image payload for the preview (detail pane + row thumbnail),
    /// in memory only. Gated exactly like the text preview: the expiry gate
    /// (`notExpiredCondition`) AND `shouldMaskPreview` run BEFORE any ciphertext SELECT, so an
    /// expired or secret-shaped row yields nil and is never decrypted. This is NOT a mask
    /// bypass (unlike `revealContentBypassingMask`); a masked row returns nil. nil for a
    /// missing/expired/masked row or one with no decodable image payload. The bytes are in
    /// memory only, never persisted, never logged.
    public func imagePayload(for id: UUID, now: Date = Date()) async throws -> Data? {
        let result = try await dbQueue.read { db -> (data: Data?, events: [DecryptFailureEvent], staleKeyIDs: Set<UUID>) in
            var passEvents: [DecryptFailureEvent] = []
            var passStaleKeyIDs: Set<UUID> = []
            guard let itemRow = try Row.fetchOne(
                db,
                sql: """
                    SELECT primary_type, redacted, labels_json, key_id FROM items
                     WHERE id = ? AND \(Self.notExpiredCondition)
                    """,
                arguments: [id.uuidString, now.timeIntervalSince1970]
            ) else { return (nil, [], []) }

            let primaryType = PrimaryType(rawValue: itemRow["primary_type"]) ?? .other
            let redacted: Bool = itemRow["redacted"]
            let labels = Self.decodeLabels(itemRow["labels_json"] ?? "[]")
            let rowKeyID = UUID(uuidString: itemRow["key_id"]) ?? crypto.keyID
            // Mask gate before any ciphertext SELECT: a secret-shaped image is never decrypted.
            if Self.shouldMaskPreview(primaryType: primaryType, redacted: redacted, labels: labels) {
                return (nil, [], [])
            }
            let data = Self.decryptBestImagePayload(
                db: db, itemID: id, rowKeyID: rowKeyID, crypto: crypto, events: &passEvents, staleKeyIDs: &passStaleKeyIDs
            )
            return (data, passEvents, passStaleKeyIDs)
        }
        reportFailures(result.events, staleKeyIDs: result.staleKeyIDs)
        return result.data
    }

    /// Everything the in-memory search index may hold: one normalized text entry
    /// per visible, non-secret row. The ordering IS the security, same as
    /// fullPreview: (1) the SELECT carries notExpiredCondition bound to `now`, so an
    /// expired unpinned row is never read or decrypted, even for indexing; (2)
    /// shouldMaskPreview runs on metadata BEFORE any ciphertext read, so a
    /// secret-shaped row contributes nothing, not even its id; (3) only the
    /// plain-text payload is opened (decryptPreviewText, same AAD as the preview).
    /// Rows with no decryptable text (images, empty, tampered) are skipped.
    public func indexableEntries(now: Date = Date()) async throws -> [SearchIndexEntry] {
        let result = try await dbQueue.read { db -> (entries: [SearchIndexEntry], events: [DecryptFailureEvent], staleKeyIDs: Set<UUID>) in
            var passEvents: [DecryptFailureEvent] = []
            var passStaleKeyIDs: Set<UUID> = []
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, primary_type, redacted, labels_json, key_id FROM items
                     WHERE \(Self.notExpiredCondition)
                    """,
                arguments: [now.timeIntervalSince1970]
            )
            let entries = rows.compactMap { row -> SearchIndexEntry? in
                guard let id = UUID(uuidString: row["id"]) else { return nil }
                let primaryType = PrimaryType(rawValue: row["primary_type"]) ?? .other
                let redacted: Bool = row["redacted"]
                let labels = Self.decodeLabels(row["labels_json"] ?? "[]")
                guard !Self.shouldMaskPreview(primaryType: primaryType, redacted: redacted, labels: labels)
                else { return nil }
                let rowKeyID = UUID(uuidString: row["key_id"]) ?? crypto.keyID
                // Plain text speaks for the row when present; an image row falls back to its
                // recognized-text payload (feature-09). Never both: the capture-side eligibility
                // only OCRs clips with no plain text, and this preference mirrors it.
                guard let text = Self.decryptPreviewTextTracked(
                    db: db, itemID: id, rowKeyID: rowKeyID, crypto: crypto, events: &passEvents, staleKeyIDs: &passStaleKeyIDs
                ) ?? Self.decryptPayloadTextTracked(
                    db: db, itemID: id, uti: PasteboardUTI.ocrText, rowKeyID: rowKeyID, crypto: crypto,
                    events: &passEvents, staleKeyIDs: &passStaleKeyIDs
                )
                else { return nil }
                return SearchIndex.normalizedEntryText(text).map { SearchIndexEntry(id: id, text: $0) }
            }
            return (entries, passEvents, passStaleKeyIDs)
        }
        reportFailures(result.events, staleKeyIDs: result.staleKeyIDs)
        return result.entries
    }

    /// The pinned flag for one row, for the pin-toggle path. Metadata only (one
    /// boolean column, no payload, no decrypt). nil if the row is gone.
    public func isPinned(_ id: UUID) async throws -> Bool? {
        try await dbQueue.read { db in
            try Bool.fetchOne(db, sql: "SELECT pinned FROM items WHERE id = ?", arguments: [id.uuidString])
        }
    }

    /// The count of VISIBLE rows for the menu-bar header. Carries notExpiredCondition (the
    /// SAME visibility gate recent() uses), so the header counts exactly what the panel would
    /// show: expired unpinned rows are excluded, pinned rows past TTL still count. Metadata
    /// only -- COUNT over the items table, no payload read, no decrypt.
    public func count(now: Date = Date()) async throws -> Int {
        try await dbQueue.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM items WHERE \(Self.notExpiredCondition)",
                arguments: [now.timeIntervalSince1970]
            ) ?? 0
        }
    }

    /// Mask-by-default gate. Runs before any decrypt so a secret-shaped row is never
    /// opened for preview; the masked row keeps `preview == ""` and renders as masked bullets.
    /// Internal (not private) so the capture path can reuse the SAME predicate when it
    /// decides whether a freshly captured row may enter the search index; static members
    /// of an actor are nonisolated, so callers invoke it synchronously.
    static func shouldMaskPreview(
        primaryType: PrimaryType,
        redacted: Bool,
        labels: Set<ClassifierLabel>
    ) -> Bool {
        if primaryType == .credential { return true }       // authoritative live secret signal
        if redacted { return true }                         // storeMasked / future-policy / synced row
        if labels.contains(where: { $0.isCredentialShape }) { return true } // catch a mis-promoted secret
        return false
    }

    /// Decrypts a short, single-line text snippet for the row, in memory only. Returns
    /// `("", false)` (no SELECT, no decrypt) for secret rows; degrades a decrypt failure to
    /// `("", true)` (unreadable, never a crash/throw out of `recent`); a genuinely empty
    /// plaintext stays `("", false)` (not unreadable -- E2's "an empty copy is not broken").
    private static func previewText(
        db: Database,
        itemID: UUID,
        primaryType: PrimaryType,
        redacted: Bool,
        labels: Set<ClassifierLabel>,
        rowKeyID: UUID,
        crypto: CryptoBox,
        events: inout [DecryptFailureEvent],
        staleKeyIDs: inout Set<UUID>
    ) -> (preview: String, unreadable: Bool) {
        if shouldMaskPreview(primaryType: primaryType, redacted: redacted, labels: labels) {
            return ("", false)
        }

        let eventsBefore = events.count
        guard let text = decryptPreviewTextTracked(
            db: db, itemID: itemID, rowKeyID: rowKeyID, crypto: crypto, events: &events, staleKeyIDs: &staleKeyIDs
        ) else {
            return ("", events.count > eventsBefore)
        }

        let collapsed = collapseToSingleLine(text)
        guard !collapsed.isEmpty else { return ("", false) }
        let capped = collapsed.count > previewCharBudget
            ? String(collapsed.prefix(previewCharBudget))
            : collapsed
        return (capped, false)
    }

    /// Single-line whitespace collapse shared by the row preview and the search
    /// index entry text, so a preview substring is always a substring of the
    /// indexed text (the fallback path can never out-match the index path).
    static func collapseToSingleLine(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The full-content counterpart of `previewText` for the pane/peek: the same
    /// plain-text payload, but with NO mask gate (the caller ran `shouldMaskPreview`
    /// first), NO whitespace collapse, and NO length cap. In memory only. Any
    /// fetch/decrypt/decode failure degrades to "" so it never throws out of `fullPreview`.
    private static func fullText(
        db: Database, itemID: UUID, rowKeyID: UUID, crypto: CryptoBox,
        events: inout [DecryptFailureEvent], staleKeyIDs: inout Set<UUID>
    ) -> String {
        decryptPreviewTextTracked(
            db: db, itemID: itemID, rowKeyID: rowKeyID, crypto: crypto, events: &events, staleKeyIDs: &staleKeyIDs
        ) ?? ""
    }

    /// One `CryptoBox.open` attempt, classified on failure. The single choke point every decrypt
    /// call site funnels through, so a mismatch/tamper/corruption can never be classified two
    /// different ways at two call sites.
    private static func attemptOpen(
        _ sealed: SealedPayload, aad: Data, itemID: UUID, uti: String, rowKeyID: UUID, crypto: CryptoBox
    ) -> Result<Data, DecryptFailureEvent> {
        do {
            return .success(try crypto.open(sealed, aad: aad))
        } catch {
            let failureClass = DecryptFailureClass.classify(error: error, rowKeyID: rowKeyID, activeKeyID: crypto.keyID)
            return .failure(DecryptFailureEvent(itemID: itemID, failureClass: failureClass, uti: uti, rowKeyID: rowKeyID))
        }
    }

    private enum PayloadReadOutcome {
        case success(Data)
        /// No payload row at this (itemID, uti): legitimately absent (e.g. an image-only row has
        /// no plain-text payload), never a decrypt failure.
        case notFound
        case failed(DecryptFailureEvent)
    }

    /// Fetch and decrypt one payload row's raw bytes, in memory only. `rowKeyID` (the row's
    /// stored `key_id`, truthful per fix-21 A4) is what `SealedPayload.keyID` carries; `open()`
    /// itself still ignores the field. Caller MUST run `shouldMaskPreview` first: this does NO
    /// mask gate of its own. The byte-level primitive under both the text preview
    /// (`decryptPayloadTextTracked`) and the image preview (`decryptBestImagePayload`).
    private static func decryptPayloadData(
        db: Database, itemID: UUID, uti: String, rowKeyID: UUID, crypto: CryptoBox
    ) -> PayloadReadOutcome {
        // O(rows) point lookup on the (item_id, uti) primary-key index, run per row at the
        // panel's 500 limit: cheap (indexed hit + one GCM open). Fold into a LEFT JOIN
        // payloads ... AND uti = ? if profiling ever shows this hot.
        let payloadRow = try? Row.fetchOne(
            db,
            sql: "SELECT ciphertext, nonce, tag FROM payloads WHERE item_id = ? AND uti = ? LIMIT 1",
            arguments: [itemID.uuidString, uti]
        )
        guard
            let payloadRow,
            let ciphertext = payloadRow["ciphertext"] as Data?,
            let nonce = payloadRow["nonce"] as Data?,
            let tag = payloadRow["tag"] as Data?
        else { return .notFound } // external blob refs carry no inline ciphertext, same as "no row"

        // AAD must byte-match what was sealed (id + UTI), or AES.GCM.open throws.
        let aad = Data(itemID.uuidString.utf8) + Data(uti.utf8)
        let sealed = SealedPayload(ciphertext: ciphertext, nonce: nonce, tag: tag, keyID: rowKeyID)
        switch attemptOpen(sealed, aad: aad, itemID: itemID, uti: uti, rowKeyID: rowKeyID, crypto: crypto) {
        case .success(let data): return .success(data)
        case .failure(let event): return .failed(event)
        }
    }

    /// Fetch and decrypt one payload row's bytes to a String, in memory only, collecting any
    /// decrypt-failure event (and the staleKeyIDMetadata anomaly on a lying-but-decryptable row)
    /// into the caller's per-pass collectors. nil on a missing payload OR a decrypt/decode
    /// failure; callers degrade either way. Caller MUST run `shouldMaskPreview` first.
    private static func decryptPayloadTextTracked(
        db: Database, itemID: UUID, uti: String, rowKeyID: UUID, crypto: CryptoBox,
        events: inout [DecryptFailureEvent], staleKeyIDs: inout Set<UUID>
    ) -> String? {
        switch decryptPayloadData(db: db, itemID: itemID, uti: uti, rowKeyID: rowKeyID, crypto: crypto) {
        case .success(let data):
            if rowKeyID != crypto.keyID { staleKeyIDs.insert(itemID) }
            return String(data: data, encoding: .utf8)
        case .notFound:
            return nil
        case .failed(let event):
            events.append(event)
            return nil
        }
    }

    /// The plain-text (`previewUTI`) specialization of `decryptPayloadTextTracked`, shared by
    /// `previewText` (collapses + caps) and `fullText` (verbatim). Same mask-gate contract.
    private static func decryptPreviewTextTracked(
        db: Database, itemID: UUID, rowKeyID: UUID, crypto: CryptoBox,
        events: inout [DecryptFailureEvent], staleKeyIDs: inout Set<UUID>
    ) -> String? {
        decryptPayloadTextTracked(
            db: db, itemID: itemID, uti: previewUTI, rowKeyID: rowKeyID, crypto: crypto,
            events: &events, staleKeyIDs: &staleKeyIDs
        )
    }

    /// Compat wrapper over `decryptPreviewTextTracked`, discarding the failure signal: the ONE
    /// canonical decrypt (never a second implementation that could drift), used by
    /// `ClipStore.reclassifyAsCredential`/`attachOCRText` (accepted residual, fix-21 F -- a
    /// write-side backfill failure degrades to a nil, benign and out of the read-path story, so
    /// it stays un-instrumented). `rowKeyID` defaults to `crypto.keyID`: these write-side callers
    /// only ever touch a row this SAME install just wrote, so the row's key_id is always the
    /// active key in practice.
    static func decryptPreviewText(db: Database, itemID: UUID, crypto: CryptoBox) -> String? {
        var discardedEvents: [DecryptFailureEvent] = []
        var discardedStaleKeyIDs: Set<UUID> = []
        return decryptPreviewTextTracked(
            db: db, itemID: itemID, rowKeyID: crypto.keyID, crypto: crypto,
            events: &discardedEvents, staleKeyIDs: &discardedStaleKeyIDs
        )
    }

    /// Image pasteboard UTIs in decode-preference order: PNG first (small, lossless, fast),
    /// then TIFF (always present for a screenshot but large), then common others. An image
    /// type not listed sorts last.
    private static let imageUTIPreference: [String] = [
        PasteboardUTI.png, PasteboardUTI.tiff, "public.jpeg", "public.heic", "com.compuserve.gif",
    ]

    /// Decrypt the best available image payload for a row (preview only), in memory only.
    /// Reads the row's payload UTIs (metadata, excluding the internal OCR derivative), picks
    /// the most decode-friendly image type, and decrypts it. Caller MUST run the expiry +
    /// mask gates first. nil when the row has no decodable image payload. Every attempted UTI's
    /// failure is collected (a broken PNG tried before a working TIFF still counts once, deduped
    /// by the ledger's per-(item, class) key).
    private static func decryptBestImagePayload(
        db: Database, itemID: UUID, rowKeyID: UUID, crypto: CryptoBox,
        events: inout [DecryptFailureEvent], staleKeyIDs: inout Set<UUID>
    ) -> Data? {
        let utis = ((try? Row.fetchAll(
            db,
            sql: "SELECT uti FROM payloads WHERE item_id = ? AND \(publicPayloadCondition)",
            arguments: [itemID.uuidString, PasteboardUTI.ocrText]
        )) ?? []).compactMap { $0["uti"] as String? }

        let ordered = utis.filter(PasteboardUTI.isImage).sorted { imageRank($0) < imageRank($1) }
        for uti in ordered {
            switch decryptPayloadData(db: db, itemID: itemID, uti: uti, rowKeyID: rowKeyID, crypto: crypto) {
            case .success(let data):
                if rowKeyID != crypto.keyID { staleKeyIDs.insert(itemID) }
                return data
            case .notFound:
                continue
            case .failed(let event):
                events.append(event)
                continue
            }
        }
        return nil
    }

    /// Sort key for `imageUTIPreference`: listed types by index, everything else after.
    private static func imageRank(_ uti: String) -> Int {
        imageUTIPreference.firstIndex(of: uti) ?? imageUTIPreference.count
    }
}
