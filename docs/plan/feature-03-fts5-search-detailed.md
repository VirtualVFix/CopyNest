# Feature 03 · FTS5 search: detailed implementation plan

**Track:** Feature  **Order:** 9  **Status:** Done (2026-06-13)  **Depends on:** feature-01 (decrypted preview, shipped), fix-02 (`notExpiredCondition`), fix-03 (injected-clock determinism), ui-05 (`decryptPreviewText` + the predicate family)
**Companion to:** `docs/plan/feature-03-fts5-search.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (484ea76). It names the exact files,
the FTS5 schema and tokenizer, the gate-respecting populate loop, every incremental hook,
the VM search flow, and the wipe story. One sentence frames the design: **a new
`SearchIndex` actor holds one trigram FTS5 table in an in-memory GRDB queue, fed only
through the existing mask and expiry gates, and its answers can only NARROW the rows the
gated store query already returned, never add to them.** Visibility stays fix-02's
`notExpiredCondition`; masking stays `shouldMaskPreview`; the index is a faster way to
ask "which of the rows I may already show contain this text".

## Overview

Search today is two layers, neither of which sees content beyond the snippet:

- `HistoryQuery.recent(...)` has a metadata-only SQL `LIKE` over
  `source_app_name`/`source_bundle_id` (`HistoryQuery.swift:97-104`), which the panel
  does not even use: `reload()` calls `query.recent(limit: 500, now: now())` with no
  search argument (`HistoryPanelViewModel.swift:320`).
- The VM's `refilter(searchText:filter:)` does an in-memory substring match over
  `row.preview` (the ≤140-char feature-01 snippet) OR `row.sourceAppName`
  (`HistoryPanelViewModel.swift:380-399`).

So a clip whose match sits past character 140 is unfindable, multi-word queries must
appear as one literal substring, and there is no highlighting. feature-03 fixes the
content half with FTS5 while keeping every security rule the suite already locks:

- **feature-01 / PROGRESS:** "FTS5 must follow the same rule: index in memory, never
  persist decrypted text"; the decrypt + normalize logic in
  `previewText`/`decryptPreviewText` is the model for building the index.
- **fix-02 / PROGRESS:** `notExpiredCondition` is the one expiry predicate; any new
  content-returning query binds `now`. The populate query is the fourth carrier (after
  `recent`, `pasteRequest`, `fullPreview`): an expired unpinned row is never decrypted,
  not even for indexing.
- **ui-05 / PROGRESS:** `decryptPreviewText` is the shared decrypt prologue and the
  caller MUST run `shouldMaskPreview` first; the predicate family
  (`shouldMaskPreview` in Core, `maskedDisplay`/`detailDisplay` in UI) must not fork.
- **fix-03 / PROGRESS:** tests are deterministic via injected seams and awaitable task
  handles, zero sleeps. The search flow gets the same treatment (`searchTask`, an
  injectable `SearchIndexing`).

### What FTS5 actually delivers (the honest matching story)

The light plan asks for "substring + token + fuzzy, with match highlighting". Reality
check against what SQLite FTS5 provides:

| Asked | Delivered | How |
|---|---|---|
| Substring ("ate-lim" finds "rate-limiter") | **Yes** | the `trigram` tokenizer; case-insensitive by default |
| Token ("rate storm" finds a clip containing both words anywhere) | **Yes** | the needle splits on whitespace into quoted strings joined with `AND`; each string substring-matches via trigram |
| Fuzzy (typo tolerance, "lmiter" finds "limiter") | **No** | FTS5 has no edit-distance matching; `spellfix1` is a separate extension not compiled into the system SQLite. Declared a non-goal, not quietly dropped |
| Match highlighting | **v1: in-preview, client-side** | FTS5 `snippet()`/`highlight()` offsets map onto the *index* text (whitespace-collapsed full content), not onto the rendered `row.preview`; see the highlighting decision below |

Trigram constraints the design absorbs: every query term must be at least 3 characters
(shorter terms match nothing through `MATCH`), and diacritics are not folded (the
`remove_diacritics` trigram option is too new to rely on at the macOS 15 floor). A
needle with any term shorter than 3 characters does not qualify for the index and the
VM falls back to today's preview-substring behavior, so short queries lose nothing.

### The eight decisions, locked

1. **Index home:** a new `SearchIndex` actor in `CopyNestCore/Storage`, owning an
   **optional in-memory GRDB `DatabaseQueue`** (`try DatabaseQueue(configuration:)`,
   no path, plus `PRAGMA temp_store = MEMORY` so FTS merge/sort scratch can never spill
   to a temp file). One FTS5 virtual table, `trigram` tokenizer. FTS5 in the main
   on-disk DB is rejected: it would persist cleartext, the one thing the spec forbids.
2. **Masked rows contribute NOTHING to the index.** Not their text, not their source
   app, not even their id. The index has exactly two columns: the normalized decrypted
   text and the item UUID (`UNINDEXED`). Source-app search keeps working for every row,
   masked rows included, through the VM's existing metadata predicate over `allRows`,
   which is precisely what the rendered list already reveals (a credential row visibly
   carries its source app). So search discloses nothing the list does not. Labels/tags
   are not searchable today and stay out (a feature-08 call); OCR text is feature-09.
3. **Expiry interaction: filtered at query time by intersection, evicted on the purge
   cadences as hygiene.** The binding invariant: **the FTS hit set FILTERS `allRows`;
   a row the gated `recent(now:)` did not return cannot render, whatever the index
   says.** The index never compares clocks. On the populate side, the entries query
   carries `notExpiredCondition` so expired rows are never decrypted for indexing; on
   the eviction side, `purgeExpired`/`enforceCapacity` return the deleted ids and the
   callers forward them to `SearchIndex.remove(ids:)`, so deleted ciphertext does not
   leave plaintext behind in the index past the next cadence.
4. **Highlighting v1: client-side, in the list row's preview only.** A pure
   `highlightedPreview(_:needle:)` helper bolds each case-insensitive occurrence of
   each query term inside the already mask-gated preview string. FTS `snippet()` is
   deferred: rendering server-built snippets would create a second content-display
   surface needing its own mask routing, for marginal v1 value. Honest limit: a row
   matched by content beyond its 140-char preview window shows no highlight (the match
   is real; the snippet just does not contain it). The detail pane and strip cells get
   no highlighting.
5. **Union, locked:** the VM search runs BOTH halves and ORs them. Content half: the
   FTS id set when the index answered; today's `preview` substring when it did not
   (not built yet, wiped, degraded, or unqualified needle). Metadata half: the
   `sourceAppName` substring, exactly today's scope. Masked, empty, image-only and
   decrypt-failure rows therefore stay findable by source app exactly as they are now.
6. **Lock/wipe:** `SearchIndex.wipe()` drops the queue (nil), which closes and frees
   the in-memory database. `AppDelegate.lockNow()` calls it now (the §6.4 comment in
   `lockNow` names this exact follow-up). The index also dies with the process. Honest
   memory story: wiping releases the SQLite page cache and structures; Swift and SQLite
   do not zero freed heap pages, so byte-level zeroization is not promised, the same
   accepted residual as ui-05's `detail`. "Gone from memory" means: unqueryable, no
   object graph retains the content, nothing on disk ever existed.
7. **Performance:** build = one gated metadata SELECT + at most one decrypt per
   visible non-secret row, run on a background utility task; search degrades to the
   fallback predicate until the build lands, so launch UX is unaffected. At the
   default `maxItems: 25` the build is trivial; at the 5000-item stress target it is
   5000 point SELECTs + AES-GCM opens (microseconds each on CryptoKit), comfortably a
   few seconds worst case, off the main actor. Typing cost: the existing 120 ms
   debounce (kept) + an actor hop + one trigram `MATCH` over an in-memory table
   (milliseconds at 5000 docs) + a set-intersection over ≤500 `allRows`. Subsecond
   with a wide margin. A per-row `indexedTextBudget` of 16_384 characters bounds the
   worst case (text payloads can be 4 MiB; nobody scrolls a 4 MiB clip to find it).
8. **Concurrency:** `SearchIndex` is an actor conforming to a small `SearchIndexing`
   protocol (`Sendable`, async, non-throwing methods), injected into
   `CaptureCoordinator` (writes) and `HistoryPanelViewModel` (reads, defaulted nil so
   every existing test compiles unchanged). The VM keeps the 120 ms debounce and runs
   the index query in a cancellable `searchTask` (internal, awaitable, the fix-03
   determinism style). Everything crossing the boundary is value-typed Sendable
   (`String`, `UUID`, `Set<UUID>`, `SearchIndexEntry`).

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Storage/SearchIndex.swift` **(new)** | `SearchIndexEntry` (Sendable id+text), `SearchIndexing` protocol (`add`, `remove(ids:)`, `matchingIDs(for:)`), the `SearchIndex` actor (optional in-memory `DatabaseQueue`, FTS5 trigram table, `rebuildIfNeeded(entries:)`, `wipe()`, degrade-on-error), the pure `matchPattern(for:)` builder, `normalizedEntryText(_:)`, and the `indexedTextBudget` constant. Logger category `search`, error TYPE only. |
| `Sources/CopyNestCore/Storage/HistoryQuery.swift` | Promote `shouldMaskPreview` from `private static` to `static` (internal; capture-time gating needs the same predicate). Hoist the whitespace collapse out of `previewText` into an internal `static collapseToSingleLine(_:)`. Add `indexableEntries(now:) async throws -> [SearchIndexEntry]`, the fourth content query carrying `notExpiredCondition`. |
| `Sources/CopyNestCore/Storage/ClipStore.swift` | `purgeExpired(now:)` and `enforceCapacity(maxItems:)` return `[UUID]` of the deleted rows (`@discardableResult`; SELECT-then-DELETE inside the one write transaction). |
| `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` | `ClipStoring` requirement signatures updated to match. New defaulted init param `indexer: SearchIndexing? = nil`. After a successful insert: gate with `HistoryQuery.shouldMaskPreview`, normalize, `await indexer?.add(...)`; forward the purge/capacity id lists to `indexer?.remove(ids:)`. Index failures can never fail capture (the protocol methods do not throw; errors are absorbed and logged inside the actor). |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | New defaulted init param `searchIndex: SearchIndexing? = nil`. `refilter(searchText:filter:)` becomes the dispatcher described below (promoted from `private` to internal as the test seam), with a new stored `searchMatchedRows`, an internal awaitable `searchTask`, the pure `rowMatches(_:needle:contentIDs:)`, and `apply(matched:filter:)`. `count(for:)` counts over `searchMatchedRows` (live per-category counts of the matched set). New free function `highlightedPreview(_:needle:)` next to `maskedDisplay`/`detailDisplay`. |
| `Sources/CopyNestUI/Panel/HistoryRowView.swift` | New `var searchNeedle: String = ""`; the `.text` branch of `content` renders `Text(highlightedPreview(preview, needle: searchNeedle))`. The `.masked` branch is untouched. |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | `rowList` passes the trimmed `viewModel.searchText` into `HistoryRowView(searchNeedle:)`. No other view change. |
| `Sources/CopyNestApp/AppDelegate.swift` | Build the `SearchIndex` in `bootstrap()` (before the coordinator, which takes it), kick the background rebuild at the end of `bootstrap()` and on every `openPanel()` (`rebuildIfNeeded` is a cheap no-op once built; this is also the post-lock rebuild until feature-05 adds the auth gate). Pass `searchIndex:` into the VM init. `delete(rowID:)` and `purgeExpiredClips()` forward removals. `lockNow()` wipes the index and updates its §6.4 comment. |
| `Tests/CopyNestCoreTests/SearchIndexTests.swift` **(new)** | The actor + pattern-builder contract (11 cases, table below). |
| `Tests/CopyNestCoreTests/HistoryQueryIndexableEntriesTests.swift` **(new)** | The populate-gate security tests over `ClipStoreTestCase` (9 cases incl. the end-to-end "query the index for the secret" proof). |
| `Tests/CopyNestCoreTests/HistoryQueryExpiryTests.swift` | +2: purge/capacity return exactly the deleted ids. |
| `Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift` | Update `FakeStore`/`ThrowingStore` to the new `ClipStoring` signatures (return `[]`). +3 indexer-hook cases. |
| `Tests/CopyNestUITests/HistoryPanelSearchTests.swift` **(new)** | The VM search flow with a `FakeSearchIndex`: union, narrowing invariant, fallback, counts, stale discard, highlighting (10 cases). |
| `Tests/CopyNestUITests/HistoryPanelExpiryReloadTests.swift` | +1 on the existing clock/spy harness: an expiry fire drops a row from active search results even when the index still returns its id. |

## Implementation steps

### Step 1: `SearchIndex.swift` (the new Core type)

`Sources/CopyNestCore/Storage/SearchIndex.swift`, GPL header as usual, `import
Foundation`, `import GRDB`, `import os`.

```swift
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
```

The actor:

```swift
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
}
```

The table, created on build. The schema is the whole disclosure surface of the index,
so it is deliberately minimal: indexed text + unindexed id, nothing else.

```swift
private static func makeQueue() throws -> DatabaseQueue {
    var config = Configuration()
    config.prepareDatabase { db in
        // The index must never touch disk. The queue itself is in-memory (no
        // path), and temp_store=MEMORY keeps FTS merge/sort scratch off /tmp.
        try db.execute(sql: "PRAGMA temp_store = MEMORY")
    }
    let queue = try DatabaseQueue(configuration: config) // in-memory database
    try queue.write { db in
        // CREATE VIRTUAL TABLE clip_fts USING fts5(text, id UNINDEXED, tokenize='trigram')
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
```

Build, write, read, wipe:

```swift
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
        try await dbQueue.write { db in
            for id in ids {
                try db.execute(sql: "DELETE FROM clip_fts WHERE id = ?", arguments: [id.uuidString])
            }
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
```

The two pure statics (both unit-tested directly):

```swift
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
```

GRDB facts the implementer should not re-litigate (verified against GRDB 7 docs):
`try DatabaseQueue(configuration:)` with no path is an in-memory database;
`db.create(virtualTable:using: FTS5())` with `t.column("id").notIndexed()` emits
`id UNINDEXED`; `FTS5TokenizerDescriptor(components: ["trigram"])` emits
`tokenize='trigram'`; FTS5 is compiled into the system SQLite Apple ships (GRDB's
SQLite-versions wiki shows `ENABLE_FTS5` since the iOS 11 era), and the trigram
tokenizer needs SQLite >= 3.34, well below what macOS 15 ships. If creation still
fails on some configuration, `degrade()` turns it into "search behaves like today",
not a crash.

### Step 2: the populate query in `HistoryQuery` (gates first, like its siblings)

Three edits in `Sources/CopyNestCore/Storage/HistoryQuery.swift`.

(a) Promote the gate so the capture path can reuse the SAME predicate (the ui-05 rule:
the predicate family must not fork). `private static func shouldMaskPreview` becomes
`static func shouldMaskPreview` (internal; static members of an actor are nonisolated,
so `CaptureCoordinator` calls it synchronously). Body unchanged.

(b) Hoist the collapse (today inline in `previewText`, `HistoryQuery.swift:285-288`)
into an internal static, and make `previewText` call it. Behavior-preserving by
construction; the feature-01 preview tests are the regression net.

```swift
/// Single-line whitespace collapse shared by the row preview and the search
/// index entry text, so a preview substring is always a substring of the
/// indexed text (the fallback path can never out-match the index path).
static func collapseToSingleLine(_ text: String) -> String {
    text.components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
}
```

(c) The entries query, the fourth carrier of `notExpiredCondition`:

```swift
/// Everything the in-memory search index may hold: one normalized text entry
/// per visible, non-secret row. The ordering IS the security, same as
/// fullPreview: (1) the SELECT carries notExpiredCondition bound to `now`, so an
/// expired unpinned row is never read or decrypted, even for indexing; (2)
/// shouldMaskPreview runs on metadata BEFORE any ciphertext read, so a
/// secret-shaped row contributes nothing, not even its id; (3) only the
/// plain-text payload is opened (decryptPreviewText, same AAD as the preview).
/// Rows with no decryptable text (images, empty, tampered) are skipped.
public func indexableEntries(now: Date = Date()) async throws -> [SearchIndexEntry] {
    try await dbQueue.read { db in
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, primary_type, redacted, labels_json FROM items
                 WHERE \(Self.notExpiredCondition)
                """,
            arguments: [now.timeIntervalSince1970]
        )
        return rows.compactMap { row -> SearchIndexEntry? in
            guard let id = UUID(uuidString: row["id"]) else { return nil }
            let primaryType = PrimaryType(rawValue: row["primary_type"]) ?? .other
            let redacted: Bool = row["redacted"]
            let labels = Self.decodeLabels(row["labels_json"] ?? "[]")
            guard !Self.shouldMaskPreview(primaryType: primaryType, redacted: redacted, labels: labels)
            else { return nil }
            guard let text = Self.decryptPreviewText(db: db, itemID: id, crypto: crypto)
            else { return nil }
            return SearchIndex.normalizedEntryText(text).map { SearchIndexEntry(id: id, text: $0) }
        }
    }
}
```

No `LIMIT`: the index covers the whole gated store, not the panel's 500-row window
(the window limits what can *render*; see the reach note in Risks). `decryptPreviewText`
is used exactly per its contract: the mask gate ran first, in this function.

### Step 3: `ClipStore` returns what it deleted

`Sources/CopyNestCore/Storage/ClipStore.swift`. Both methods keep their semantics and
gain a return value; SELECT-then-DELETE inside the one write transaction (same
snapshot, no race; RETURNING was considered and skipped to avoid any SQLite-version
sensitivity for zero benefit here).

```swift
@discardableResult
public func purgeExpired(now: Date = Date()) async throws -> [UUID] {
    try await dbQueue.write { db in
        let ids = try String.fetchAll(
            db,
            sql: "SELECT id FROM items WHERE pinned = 0 AND expires_at IS NOT NULL AND expires_at < ?",
            arguments: [now.timeIntervalSince1970]
        )
        guard !ids.isEmpty else { return [] }
        try db.execute(
            sql: "DELETE FROM items WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ",")))",
            arguments: StatementArguments(ids)
        )
        return ids.compactMap(UUID.init(uuidString:))
    }
}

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
        try db.execute(
            sql: "DELETE FROM items WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ",")))",
            arguments: StatementArguments(ids)
        )
        return ids.compactMap(UUID.init(uuidString:))
    }
}
```

`ClipStoring` (in `CaptureCoordinator.swift:13-19`) updates the two requirements with
`@discardableResult`, so existing call sites that ignore the result (the fix-02 tests,
`HistoryQueryExpiryTests`) compile without warnings. `deleteAll(preservePinned:)` has
no call sites today; give it a doc comment noting that whichever plan wires Clear
History must also wipe or prune the search index.

### Step 4: the capture hooks in `CaptureCoordinator`

`Sources/CopyNestCore/Capture/CaptureCoordinator.swift`. New stored `private let
indexer: SearchIndexing?`, new defaulted init param `indexer: SearchIndexing? = nil`
(after `crypto:`, before `onSkip:`; every existing call site compiles unchanged).

The success branch of `handle(...)` (`:175-187`) becomes:

```swift
do {
    try await store.insert(item)
    // Index AFTER the insert succeeds (a failed insert must not leave a ghost
    // entry) and BEFORE the eviction forwarding (so a maxItems edge that evicts
    // the brand-new row also removes its entry). The gate is the SAME predicate
    // the preview/paste/detail reads use; a secret never reaches the index, and
    // the raw `text` captured above is reused, so indexing adds no decrypt.
    if let indexer, let text,
       !HistoryQuery.shouldMaskPreview(
           primaryType: item.primaryType,
           redacted: item.redacted,
           labels: item.classifierLabels
       ),
       let normalized = SearchIndex.normalizedEntryText(text) {
        await indexer.add(id: item.id, text: normalized)
    }
    // Purge before capacity: an expired row must not occupy a slot and evict a
    // live row. Capture is the high-frequency purge cadence; panel-open is the other.
    let purged = try await store.purgeExpired(now: Date())
    let evicted = try await store.enforceCapacity(maxItems: settings.maxItems)
    await indexer?.remove(ids: purged + evicted)
} catch {
    // existing type-only "store write failed" log, unchanged
}
```

Failure mode, stated: `add`/`remove` do not throw (the protocol forbids it); an index
error degrades the index inside the actor and logs the error type on the `search`
category. A store error still hits the existing catch; capture can never fail or skip
because of the index. Note the gate inputs are the *item's* fields (`primaryType`
already carries the credential-shape promotion from `:163`, `redacted` carries
`storeMasked`), so the capture-time decision matches what the DB row will say
byte-for-byte.

### Step 5: the VM search flow

`Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`. New state and seam, following
the fix-03/ui-05 pattern exactly:

```swift
private let searchIndex: SearchIndexing?
/// The search-matched superset of `rows` (category filter not yet applied);
/// `count(for:)` reads it so the pills show live per-category counts of the
/// MATCHED set while searching. Equal to allRows when the search is empty.
private var searchMatchedRows: [HistoryRow] = []
/// In-flight index query. Internal, not private, so tests `await searchTask?.value`
/// for determinism instead of sleeping (the fix-03 rule: no sleeps, no timeouts).
var searchTask: Task<Void, Never>?
```

Init: insert `searchIndex: SearchIndexing? = nil` after `scheduleReload:` (the
established defaulted-param pattern; all call sites use labels and compile unchanged).

`refilter(searchText:filter:)` is promoted from `private` to internal (the test entry
point that bypasses the 120 ms debounce; production callers are unchanged: the
Combine sink and `reload()` still funnel through it) and becomes the dispatcher:

```swift
func refilter(searchText: String, filter: CategoryFilter) {
    searchTask?.cancel()
    let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !needle.isEmpty else {
        apply(matched: allRows, filter: filter)   // synchronous, exactly today
        return
    }
    guard let searchIndex else {
        // No index wired (tests, or a future caller): today's behavior, synchronous.
        apply(matched: allRows.filter { Self.rowMatches($0, needle: needle, contentIDs: nil) },
              filter: filter)
        return
    }
    searchTask = Task { [weak self] in
        // nil = unavailable or unqualified needle -> the fallback predicate below.
        let ids = await searchIndex.matchingIDs(for: needle)
        guard let self, !Task.isCancelled else { return }
        self.apply(matched: self.allRows.filter { Self.rowMatches($0, needle: needle, contentIDs: ids) },
                   filter: filter)
    }
}

/// THE search predicate, pure and unit-tested. Content half: the FTS id set when
/// the index answered (it can only narrow allRows, never add to it: a row absent
/// from the gated recent(now:) result is not here to be matched); otherwise
/// today's preview substring. Metadata half (the union): the source-app name,
/// exactly the scope the rendered list already shows for every row, masked rows
/// included. `needle` is pre-trimmed and lowercased.
static func rowMatches(_ row: HistoryRow, needle: String, contentIDs: Set<UUID>?) -> Bool {
    if let contentIDs {
        if contentIDs.contains(row.id) { return true }
    } else if row.preview.lowercased().contains(needle) {
        return true
    }
    return row.sourceAppName?.lowercased().contains(needle) ?? false
}

/// The single place `rows`, the matched superset, and the selection fallback are
/// written, for both the sync and async paths (so they cannot drift).
private func apply(matched: [HistoryRow], filter: CategoryFilter) {
    searchMatchedRows = matched
    var working = matched
    if let type = filter.primaryType {
        working = working.filter { $0.primaryType == type }
    }
    rows = working
    if selectedID == nil || !working.contains(where: { $0.id == selectedID }) {
        selectedID = working.first?.id
    }
}

public func count(for filter: CategoryFilter) -> Int {
    guard let mapped = filter.primaryType else { return searchMatchedRows.count }
    return searchMatchedRows.filter { $0.primaryType == mapped }.count
}
```

Notes the implementer should not second-guess:

- **The empty-needle path stays synchronous.** `testCategoryFilterAppliesOnFirstChange`
  asserts immediately after a pill click with an empty search; routing that through a
  task would break it and add latency for the common case. Only a non-empty needle
  with a wired index goes async.
- **The 120 ms debounce is kept.** It already exists on `$searchText`
  (`HistoryPanelViewModel.swift:136`); the index query is milliseconds, but the
  debounce keeps one query per pause instead of per keystroke. Category-pill changes
  re-run the index query (no debounce on `$activeFilter`, as today); caching the id
  set across pill clicks is a non-optimization at this cost.
- **Stale results: cancel-on-refilter.** Every `refilter` cancels the previous
  `searchTask`; the post-await `!Task.isCancelled` guard drops a superseded result,
  the same shape as `loadDetail`'s discard. `panelDidHide()` is not extended: a search
  task finishing against a hidden panel writes fresh VM state and nothing renders,
  exactly like the fix-03 fire race, harmless.
- **`reload()` is unchanged** except that its existing `refilter()` call now dispatches
  through the new path, which means the fix-03 expiry fire automatically re-runs an
  active search against the re-gated `allRows`: an expired row drops out of search
  results at its boundary with no new expiry logic (the intersection does it).
- **`count(for:)` semantics change deliberately**: pills now count the matched set
  while a search is active (the light plan's "live per-category counts"). With an
  empty search `searchMatchedRows == allRows`, so the shipped behavior is identical.
- **`searchMatchedRows` carries metadata only** (it is a filtered view of `allRows`,
  whose `preview` is already mask-gated by feature-01). No new content lives in the VM.

### Step 6: highlighting (v1, in-preview, client-side)

The free function, placed next to `maskedDisplay`/`detailDisplay` in
`HistoryPanelViewModel.swift` so the display-shim family stays in one file:

```swift
/// In-preview match highlighting (feature-03 v1). Bolds and tints each
/// case-insensitive occurrence of each whitespace-separated search term inside a
/// preview string. Callers pass text from maskedDisplay's .text branch ONLY; the
/// .masked branch never reaches here, so highlighting cannot leak a secret or its
/// length. Case-insensitive but diacritic-SENSITIVE, matching what the trigram
/// index folds, so the highlight never claims a match the index would not make.
public func highlightedPreview(_ text: String, needle: String) -> AttributedString {
    var attributed = AttributedString(text)
    for term in needle.split(whereSeparator: \.isWhitespace).map(String.init) {
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: term, options: .caseInsensitive, range: searchRange) {
            if let attrRange = Range(found, in: attributed) {
                attributed[attrRange].inlinePresentationIntent = .stronglyEmphasized
                attributed[attrRange].foregroundColor = .accentColor
            }
            searchRange = found.upperBound..<text.endIndex
        }
    }
    return attributed
}
```

`HistoryRowView` gains `var searchNeedle: String = ""` and its `.text` branch
(`HistoryRowView.swift:174-179`) becomes:

```swift
case .text(let preview):
    Text(highlightedPreview(preview, needle: searchNeedle))
        .font(.system(size: metrics.previewFontSize))
        .lineLimit(metrics.previewLineLimit)
        .truncationMode(.tail)
```

(With an empty needle the function returns the plain `AttributedString`, so the
no-search render is byte-identical.) `HistoryPanelView.rowList` passes
`searchNeedle: viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)`.
The strip cell, the quick strip, and `DetailPaneView` are untouched (the strip has no
search field; detail highlighting is deferred with the snippet work).

Honest scope, restated: a row matched by content beyond its 140-char preview window
renders with no highlight; the row appearing at all is the feedback. FTS5
`snippet()`-based rendered snippets are a follow-up that must route through the mask
family if ever built.

### Step 7: `AppDelegate` wiring

`Sources/CopyNestApp/AppDelegate.swift`:

```swift
private var searchIndex: SearchIndex?
```

In `bootstrap()`, after `self.historyQuery = ...` and before the coordinator:

```swift
let searchIndex = SearchIndex()
self.searchIndex = searchIndex
```

Pass `indexer: searchIndex` into the `CaptureCoordinator` init. At the end of
`bootstrap()`, kick the build off the main actor (search falls back until it lands):

```swift
rebuildSearchIndexIfNeeded()
```

with the one helper (also called at the top of `openPanel()`, where it is a no-op
whenever the index is live; this is what restores the index after `lockNow` until
feature-05 puts an auth gate in front of it):

```swift
/// Build (or rebuild after lock/degrade) the in-memory search index in the
/// background. The entries provider runs the mask+expiry-gated decrypt loop in
/// HistoryQuery; the panel searches via the fallback predicate until this lands.
private func rebuildSearchIndexIfNeeded() {
    guard let searchIndex, let query = historyQuery else { return }
    Task(priority: .utility) {
        await searchIndex.rebuildIfNeeded { try await query.indexableEntries(now: Date()) }
    }
}
```

The VM init in `openPanel()` gains `searchIndex: searchIndex,` (after `settings:`).
Removal forwarding:

- `delete(rowID:)`: after `try? await store.delete(id: rowID)`, add
  `await self?.searchIndex?.remove(ids: [rowID])`.
- `purgeExpiredClips()`: the success branch becomes
  `let purged = try await store.purgeExpired(now: Date())` followed by
  `await searchIndex?.remove(ids: purged)`; the catch and its `maintenance` log line
  are unchanged.

`lockNow()` finally does what its comment promised:

```swift
private func lockNow() {
    panel?.hide()
    // §6.4 in-memory hygiene: the search index dies with the lock. The next panel
    // open rebuilds it (feature-05 will gate that behind auth and add the
    // remaining wipes: panelVM detail/peekedID and re-auth on open).
    Task { await searchIndex?.wipe() }
}
```

`pin(rowID:)` needs no index work: pinning changes no text, and a row that was purged
cannot be pinned (it is gone), so index entries and pinned rows cannot disagree.

## Security invariants

- **Mask-before-decrypt extends to indexing.** `shouldMaskPreview` (one function, now
  internal) runs before any ciphertext read in `indexableEntries` and before the
  capture-time `add`. A credential / redacted / credential-shaped-label row contributes
  nothing to the index: no text, no metadata, no id. Verified by querying the built
  index for the secret itself (test table below), not just by reading the code.
- **`notExpiredCondition` stays the one expiry predicate.** `indexableEntries` is its
  fourth carrier; an expired unpinned row is never decrypted for indexing.
  `SearchIndex` itself never compares clocks; expiry visibility at query time is
  enforced by the intersection with the gated `recent(now:)` result.
- **The index narrows, never adds.** `rowMatches` consults `contentIDs` only for rows
  already in `allRows`. A stale index entry (expired, deleted elsewhere, or maliciously
  imagined) cannot surface a row the store query refused to return. This is the load
  bearing invariant; it has a direct test with a fake index returning a foreign id.
- **In memory only, never on disk.** The queue has no path; `temp_store = MEMORY`
  keeps FTS scratch out of /tmp; there is no cleartext column in the persistent DB; no
  schema migration. `wipe()` (lock) and process exit destroy it. Freed heap pages are
  not zeroed, the same accepted residual as ui-05's `detail`.
- **No content or needle ever logs.** The only new log line interpolates
  `String(describing: type(of: error))` on the `search` category. The search text is
  treated as potentially secret and never logged.
- **Index failure degrades, never crashes or lies.** Protocol methods do not throw;
  any internal error drops the index to unavailable (fallback = today's search) and
  logs the type. Capture cannot fail or skip because of the index.
- **Highlighting renders only mask-gated text.** `highlightedPreview` is reachable
  only from `maskedDisplay`'s `.text` branch; the `.masked` branch and the recording
  mask are untouched.
- **Paste, purge cadences, pinned-survive-TTL, screen-capture protection: untouched.**
  The purge/capacity changes return ids; the deletion semantics and ordering
  (purge-then-capacity, locked by `testSuccessfulCaptureRunsPurgeThenCapacity`) are
  unchanged.
- **No new entitlements; nothing leaves the device.**

## Non-goals

- **OCR text in the index**: feature-09 (it will call `SearchIndex.add` with gated OCR
  text once it exists).
- **A persistent (encrypted) index on disk**: out. Rebuild-on-launch is the design.
- **Fuzzy / typo-tolerant matching**: FTS5 does not provide it; `spellfix1` is not in
  the system SQLite. If ever wanted, it is its own plan.
- **FTS5 `snippet()`/`highlight()` rendered snippets**: deferred; v1 highlights
  in-preview occurrences only, list rows only (decision above).
- **Label/tag search**: not searchable today, stays out (feature-08's masking-policy
  call comes first).
- **Search reach beyond the panel's 500-row fetch window**: see Risks; explicitly out
  of scope here.
- **A second expiry predicate, a background reindex timer, or index updates on pin**:
  none exist; the cadences are capture, panel open, delete, and lock.
- **Touch ID / unlock flow**: feature-05; `rebuildIfNeeded` is the seam it will gate.
- **Diacritic-insensitive matching**: trigram does not fold diacritics at the macOS 15
  floor and the highlight deliberately matches that.

## Test plan

XCTest, zero sleeps. Core tests ride `ClipStoreTestCase`; VM tests use the established
`makeViewModelWithStore` + `insertTextItem` harness style, driving
`vm.refilter(searchText:filter:)` directly (the internal seam; the 120 ms debounce is
production-only plumbing already exercised by the existing pipeline test) and awaiting
`vm.searchTask?.value` / `vm.detailTask?.value` for determinism. The fake index is a
`@MainActor final class FakeSearchIndex: SearchIndexing` recording `addedEntries`,
`removedIDs`, and `queries`, returning a settable `result: Set<UUID>?`.

### `SearchIndexTests.swift` (new, Core, 11 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testMatchPatternQuotesAndJoinsTerms` | "rate limiter" → `"rate" AND "limiter"`. |
| 2 | `testMatchPatternRejectsAnyShortTerm` | "rate li" → nil; "ab" → nil (the all-terms->=3 rule; one dead trigram term must not silently AND the query to zero). |
| 3 | `testMatchPatternEscapesEmbeddedQuotes` | a needle containing `"` doubles it inside the quoted string (no FTS5 syntax injection). |
| 4 | `testMatchPatternEmptyNeedleIsNil` | "" and whitespace-only → nil. |
| 5 | `testSubstringMatchIsCaseInsensitive` | build with one entry "The Rate-Limiter Retry Storm"; `matchingIDs("ATE-LIM")` and `matchingIDs("retry")` both return its id (true infix, folded case). |
| 6 | `testMultiTermRequiresAllTerms` | entry "alpha bravo": "alpha bravo" and "bravo alpha" match; "alpha zulu" returns an empty set (not nil). |
| 7 | `testUnbuiltIndexReturnsNil` | a fresh actor answers nil (the VM-fallback signal), not empty. |
| 8 | `testBuiltIndexReturnsEmptySetForNoMatch` | nil vs empty is the load-bearing distinction; "zzz" on a built index → `[]`. |
| 9 | `testAddIsIdempotentPerID` | `add` twice with the same id and new text: old text stops matching, new text matches, exactly one hit. |
| 10 | `testRemoveDropsEntries` | removed ids stop matching; others unaffected. |
| 11 | `testWipeMakesUnavailableAndRebuildRestores` | after `wipe()` matchingIDs is nil; `rebuildIfNeeded` with fresh entries answers again (the lock → reopen cycle). |

### `HistoryQueryIndexableEntriesTests.swift` (new, Core, 9 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testPlainRowYieldsCollapsedEntry` | "line1\n\n  line2\ttab" → one entry, text "line1 line2 tab" (the shared collapse; preview ⊆ index text). |
| 2 | `testCredentialRowYieldsNoEntry` | a `ghp_…` credential: zero entries for it AND no entry's text contains the token substring. |
| 3 | `testRedactedRowYieldsNoEntry` | the `redacted` flag masks independent of type. |
| 4 | `testCredentialShapedLabelYieldsNoEntry` | a mis-promoted secret (`.githubPAT` label on a `.text` row) is excluded. |
| 5 | `testExpiredUnpinnedRowYieldsNoEntry` | `expiresAt: now - 60`, fixed `now` passed in: excluded before any decrypt (the fix-02 gate, mirroring `testFullPreviewReturnsNilForExpiredUnpinnedRow`). |
| 6 | `testExpiredPinnedRowStillIndexed` | pin is the explicit keep, everywhere. |
| 7 | `testImageOnlyAndEmptyRowsYieldNoEntry` | no plain-text payload / whitespace-only → skipped (no `(empty)` junk entries). |
| 8 | `testEntryTextCappedAtBudget` | a > 16_384-char clip indexes exactly `indexedTextBudget` characters. |
| 9 | `testSecretNeverMatchesThroughIndex` | end to end: insert a credential + a plain row, `rebuildIfNeeded` a REAL `SearchIndex` from `indexableEntries`, then `matchingIDs` for a fragment of the secret returns an **empty set** (built and answering, and the secret is simply not there). This is the "assert by querying for the secret" requirement. |

### `HistoryQueryExpiryTests.swift` (+2, Core)

| # | Test | Locks in |
|---|---|---|
| 1 | `testPurgeExpiredReturnsExactlyPurgedIDs` | returns the expired unpinned ids; pinned-expired and live ids absent; rows verifiably gone. |
| 2 | `testEnforceCapacityReturnsEvictedIDs` | returns the oldest-unpinned ids it deleted; `[]` when under capacity. |

### `CaptureCoordinatorTests.swift` (signature ripple +3 cases)

`FakeStore`/`ThrowingStore` update to return `[]` from the two changed requirements.

| # | Test | Locks in |
|---|---|---|
| 1 | `testCaptureIndexesPlainTextNormalized` | a plain-text capture calls `indexer.add` once with the item id and the collapsed text. |
| 2 | `testSecretCaptureNeverReachesIndexer` | a capture classified credential-shape (reuse the file's existing classifier fixtures) records zero `add` calls. |
| 3 | `testPurgedAndEvictedIDsForwardToIndexerRemove` | the fake store returns known id lists from purge/capacity; the indexer's `removedIDs` receives their union, after `add`. |

### `HistoryPanelSearchTests.swift` (new, UI target, 10 cases)

Store-backed VM + `FakeSearchIndex`; every async step awaited via `searchTask`.

| # | Test | Locks in |
|---|---|---|
| 1 | `testIndexHitBeyondPreviewWindowSurfacesRow` | a 200-char clip whose needle sits past char 140 (preview misses it); fake returns its id → the row renders. The content half of the union, and the reason FTS exists. |
| 2 | `testSourceAppMatchStillSurfacesMaskedRow` | a credential row from "1Password"; fake returns `[]`; searching "1password" still shows the row. The metadata half survives, masked rows stay findable, and search reveals nothing the list does not. |
| 3 | `testIndexCannotAddRowOutsideGatedQuery` | fake returns a UUID not present in `allRows`; zero rows render. **The narrowing invariant.** |
| 4 | `testNilIndexAnswerFallsBackToPreviewSubstring` | fake returns nil (unbuilt/wiped/short needle): behavior is byte-identical to today's preview+sourceApp predicate. |
| 5 | `testEmptyNeedleIsSynchronousAndCancelsPending` | clearing the search applies instantly (no task) and cancels an in-flight one. |
| 6 | `testCountsReflectMatchedSetDuringSearch` | pills count the matched superset (category filter not applied), per the light plan's live counts. |
| 7 | `testEmptySearchCountsAllRows` | regression guard: with no search, `count(for:)` equals the old allRows counts. |
| 8 | `testStaleSearchResultIsDiscarded` | refilter A then immediately B; await both tasks; `rows` reflect B (cancel-on-refilter + the isCancelled guard). |
| 9 | `testHighlightedPreviewMarksEachTermCaseInsensitive` | multi-term needle: every occurrence carries `.stronglyEmphasized`; non-matches carry nothing. |
| 10 | `testHighlightedPreviewEmptyNeedlePassthrough` | empty needle returns the plain attributed text (the no-search render is unchanged). |

### `HistoryPanelExpiryReloadTests.swift` (+1, on the existing clock/spy harness)

| # | Test | Locks in |
|---|---|---|
| 1 | `testExpiryFireDropsRowFromActiveSearch` | TTL row matched by an active search (fake index pinned to always return its id); advance the clock past the boundary; `await spy.fire()` then `await vm.searchTask?.value`: the row is gone from `rows` even though the index still claims it. The gate beats the index, live. |

Suite count: 188 → **≈224** (11 + 9 + 2 + 3 + 10 + 1 = 36 new). The exact figure may
shift by a case during implementation; green is the bar.

### Verified by review / manual check, not unit test

- **The AppDelegate wiring** (index construction, rebuild kicks, removal forwarding,
  `lockNow` wipe): review-verified, matching fix-01/02/03 precedent; the logic lives in
  Core/VM and is fully unit-tested.
- **Subsecond typing at 5000 items**: no perf test in the suite (flaky by nature). One
  manual sanity pass: seed ~5000 rows in a debug build (a loop over `insertTextItem`
  semantics or repeated copies), type in the panel, confirm no visible lag and
  `log stream --predicate 'category == "search"'` stays silent. The structural
  argument (in-memory trigram MATCH + debounce) makes this a formality.
- **The trigram tokenizer on the host SQLite**: `swift test` exercises the real FTS5
  + trigram on every dev/CI machine (macOS 15+), so test 5 of `SearchIndexTests`
  doubles as the availability proof.
- Ask the user before any `copynest-ui-automation` live pass, per the standing
  preference; nothing here requires one (search rendering rides existing surfaces).

## Done-criteria checklist

Restated from `feature-03-fts5-search.md` "Done when", plus the steps it names:

- [ ] **Typing matches clip content** (not just metadata): the FTS content half of the
      union. *Verify:* HistoryPanelSearchTests 1 (content beyond the preview window),
      SearchIndexTests 5-6 (substring + multi-term).
- [ ] **Subsecond on ~5000 items.** *Verify:* the structural design (in-memory trigram
      MATCH, 120 ms debounce, background build) + the manual seeding sanity check
      above. The build itself is allowed to take seconds; the criterion is typing.
- [ ] **The index is gone from memory after lock.** *Verify:* SearchIndexTests 11
      (wipe → nil → rebuild restores); code review of `lockNow()` and of
      `SearchIndex.wipe()` (queue released, no path on disk, `temp_store = MEMORY`);
      the heap-zeroing caveat is documented, not promised.
- [ ] **In-memory FTS5 table over decrypted text, never written to disk in cleartext**
      (light-plan steps 1-2). *Verify:* code review (no path, no migration, no new
      column); HistoryQueryIndexableEntriesTests 2-5 + 9 (the gates run first; the
      secret is unqueryable).
- [ ] **Rebuilt after lock** (the "rebuild on unlock" step, scoped to what exists
      pre-feature-05): `rebuildIfNeeded` on panel open restores a wiped index.
      *Verify:* SearchIndexTests 11 + review of the `openPanel()` kick.
- [ ] **Substring + token matching, with the fuzzy gap stated** (step 3, honest form).
      *Verify:* SearchIndexTests 1-6; the non-goal section names fuzzy as undelivered.
- [ ] **Match highlighting (v1 scope).** *Verify:* HistoryPanelSearchTests 9-10 +
      review of the `.text`-branch-only render.
- [ ] **Live per-category counts of the matched set.** *Verify:*
      HistoryPanelSearchTests 6-7.
- [ ] **An expired row is never searchable.** *Verify:* HistoryQueryIndexableEntriesTests
      5 (never indexed once expired), HistoryPanelSearchTests 3 (index cannot add),
      HistoryPanelExpiryReloadTests +1 (drops live at the boundary).
- [ ] **Masked rows: never indexed, still findable by source app.** *Verify:*
      HistoryQueryIndexableEntriesTests 2-4, 9; HistoryPanelSearchTests 2.
- [ ] **Capture never fails because of the index.** *Verify:* protocol shape (non-throwing)
      + CaptureCoordinatorTests 1-3 + review of the degrade path.
- [ ] **`swift build` and `swift test` green (≈224).**

## Risks / open questions

1. **Trigram availability.** Needs SQLite >= 3.34; macOS 15 ships well past that, and
   the suite exercises it on every test run. If a future build configuration lacks it,
   table creation throws and `degrade()` turns feature-03 off (search behaves like
   today) instead of crashing. Contained.
2. **Index memory at the stress target.** 5000 rows × 16K-char budget is an ~80 MB
   text ceiling plus trigram overhead in the pathological all-huge-clips case;
   realistic clip sizes keep it in the tens of MB. The budget constant is the tuning
   knob; revisit only if real profiles complain.
3. **Search reach is the panel's fetch window.** `rows` can only show what
   `recent(limit: 500)` loaded, so content search surfaces at most the 500 most recent
   visible rows even though the index holds everything. At the shipped
   `maxItems: 25` this is moot; it matters only if a user raises capacity past 500.
   The cheap future fix is an id-targeted gated fetch (or a larger reload limit while
   searching); deliberately out of scope, and the index side is already built for it.
4. **Linear-scan deletes on the UNINDEXED id column.** Per-capture and per-purge cost
   is a scan of an in-memory table (≤ a few thousand rows): microseconds-to-
   milliseconds. An actor-held `[UUID: Int64]` rowid map is the upgrade if profiling
   ever demands; do not build it speculatively.
5. **One async paint per keystroke-pause.** Results land milliseconds after the
   debounce; until then the previous rows stay (no clear-then-fill flicker). If the
   user perceives lag on huge stores, an immediate fallback paint before the index
   answer is a contained follow-up; not built now to keep one apply per needle.
6. **`count(for:)` semantic change.** Pills reflect the matched set during search.
   This is the light plan's stated intent, but it IS a visible behavior change;
   flagged for the review pass and locked by tests 6-7.
7. **Capture-time plaintext takes one more hop** (coordinator → index actor). It is
   the same in-memory plaintext the classifier already saw, gated by the same
   predicate, never logged; no new exposure class. Stated for the security review.

---
*Generated: 2026-06-13*
*Based: docs/plan/feature-03-fts5-search.md, docs/plan/PROGRESS.md (feature-01 mask-before-decrypt + index-in-memory rule, fix-02 notExpiredCondition + purge cadences, fix-03 determinism seams, ui-05 decryptPreviewText contract + predicate family), docs/plan/fix-03-expired-row-ux-detailed.md + ui-05-preview-pane-peek-detailed.md (format model), docs/feature-implementation.md §6, docs/design.md §5.3/§6.4/§7.2, CLAUDE.md §3/§6/§7, source at HEAD 484ea76: Sources/CopyNestCore/Storage/{HistoryQuery.swift,ClipStore.swift}, Sources/CopyNestCore/Capture/CaptureCoordinator.swift, Sources/CopyNestCore/Models/Settings.swift (maxItems 25, maxInlineTextBytes 4 MiB), Sources/CopyNestUI/Panel/{HistoryPanelViewModel.swift,HistoryPanelView.swift,HistoryRowView.swift}, Sources/CopyNestApp/AppDelegate.swift, Tests/CopyNestCoreTests/{ClipStoreTestCase.swift,HistoryQueryPreviewTests.swift,HistoryQueryExpiryTests.swift,CaptureCoordinatorTests.swift}, Tests/CopyNestUITests/{HistoryPanelViewModelTests.swift,HistoryPanelExpiryReloadTests.swift}; GRDB 7 FTS5 API confirmed via Context7 (/groue/grdb.swift: FTS5 DSL, notIndexed(), FTS5TokenizerDescriptor(components:), in-memory DatabaseQueue, system-SQLite ENABLE_FTS5)*
*Prompt: Expand the feature-03 light plan into an implementation-ready plan: a SearchIndex actor over an in-memory GRDB DatabaseQueue holding one trigram FTS5 table (text + UNINDEXED id, temp_store=MEMORY), populated through a new gate-first HistoryQuery.indexableEntries(now:) (notExpiredCondition + shouldMaskPreview before any decrypt) and incrementally from capture (gated add) and purge/capacity/delete (returned-id removal), queried from the VM as an id set that narrows allRows (never adds) unioned with the existing source-app metadata predicate, with all-terms->=3 trigram qualification + preview-substring fallback, client-side in-preview term highlighting, live matched-set pill counts, wipe() on lockNow, fix-03-style determinism seams (injected SearchIndexing, awaitable searchTask), and a 36-case test plan growing the suite from 188 to ≈224.*
