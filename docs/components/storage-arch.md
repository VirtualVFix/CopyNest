# Storage: ClipStore, HistoryQuery, and dedupe (fix-16)
#copynest/storage #arch

> [[capture-arch]]: the capture pipeline that builds each `ClipItem` and calls `insertOrBump`
> [[classifier-arch]]: `ClassificationOutcome.labels` is what persists as this table's `labels_json`; `isCredentialShape`/`isPII` drive `primary_type`
> [[move-to-secure-arch]]: `reclassifyAsCredential`, the other write path on `ClipStore` outside the capture seam
> [[logging-arch]]: the metadata-only `app_log` table, migrated (v3) in the same `ClipStore` migrator
> [[security-arch]]: `CryptoBox`'s master key comes from here (`MasterKeyStoring`); the fix-20 `KeychainItemEngine`/data-protection-keychain hardening never touches the AAD or a sealed row; `DecryptFailureClass` (fix-21) is a pure type in `Security/DecryptFailure.swift` that `HistoryQuery` composes, documented in full here
> [[notifications-arch]]: the `decryptFailure`/`secureEnclaveFallback` notice kinds fix-21's `HistoryQuery.setFailureSink` and `AppDelegate.bootstrap()` post into

**Big docs**:

> [[design]]: §5 Information Architecture & Data Model, §5.4 Capture Pipeline
> [[ui-design]]: row age display (last-seen, fix-16 C) and the detail pane's "Captured" field
> [[feature-implementation]]: the build-sheet status row for the dedupe fingerprint

`ClipStore` owns the encrypted SQLite history table (via GRDB) and every write to it;
`HistoryQuery` is the read-only companion actor that turns rows back into
`HistoryRow`/`ItemDetail` view models, gated by expiry and the secret mask. Together
they are the storage layer CopyNest's clipboard history sits on. This doc covers the
schema and its migrations, the dedupe/bump model fix-16 rebuilt, and the recency sort
key fix-16 introduced; `SearchIndex` (the in-memory FTS5 layer these two feed) is
covered inline where it matters and referenced by file until it gets its own doc.

## Links
**Internal**:

- Sources/CopyNestCore/Storage/ClipStore.swift
- Sources/CopyNestCore/Storage/HistoryQuery.swift
- Sources/CopyNestCore/Storage/SearchIndex.swift
- Sources/CopyNestCore/Security/DecryptFailure.swift (fix-21: `DecryptFailureClass`/`Event`/`Ledger`/`Summary`, composed by `HistoryQuery` below)
- Sources/CopyNestCore/Capture/CaptureCoordinator.swift (`ClipStoring`, `InsertOutcome`, `fingerprintInput`)
- Sources/CopyNestCore/Security/CryptoBox.swift (`mac`, `seal`/`open`)
- Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift (`RowDisplayText.unreadable`, `maskedDisplay`)
- Sources/CopyNestUI/Panel/{HistoryRowView,QuickStripView,DetailPaneView}.swift, Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift (the unreadable-caption render arms)
- Sources/CopyNestApp/AppDelegate.swift (`setFailureSink` wiring, the `decryptFailure` log + notice post)
- Tests/CopyNestCoreTests/ClipStoreInsertOrBumpTests.swift
- Tests/CopyNestCoreTests/ClipStoreDedupeRedTests.swift
- Tests/CopyNestCoreTests/FingerprintV2Tests.swift
- Tests/CopyNestCoreTests/ClipStoreMaskFragmentsTests.swift
- Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift
- Tests/CopyNestCoreTests/DecryptFailureClassifierTests.swift
- Tests/CopyNestCoreTests/HistoryQueryDecryptFailureTests.swift
- Tests/CopyNestCoreTests/DecryptFailureSweepTests.swift
- Tests/CopyNestCoreTests/HistoryQuerySearchEscapingTests.swift (fix-22)
- docs/plan/fix-22-low-priority-hardening.md (audit item 1, done-criteria)
- Tests/CopyNestUITests/UnreadableRowDisplayTests.swift
- docs/plan/fix-16-dedupe-bump-correctness.md (scope + done-criteria)
- docs/plan/fix-16-dedupe-bump-correctness-detailed.md (implementation plan, the source for the byte layout and the transaction body below)
- docs/plan/fix-21-decrypt-failure-surfacing-detailed.md (F5, the taxonomy/debounce/signal decisions, the `key_id` mismatch semantics)
- docs/findings.md (the fix-16 dedupe findings, 2026-07-24 entries; the fix-21 findings, 2026-07-25)

## Schema and migrations

One SQLite database (`ClipStore.dbQueue`), two tables (`items`, `payloads`) plus the
feature-16 `app_log` table. `ClipStore.runMigrations` registers each migration once and
diffs `appliedIdentifiers` across `migrate()` so `AppDelegate` can log exactly the ones
that ran this launch ("Database migrated (vN)").

| Migration | Adds | Why |
|---|---|---|
| v1 | `items`, `payloads` tables; `content_hash` UNIQUE on `items`; indexes on `captured_at`, `pinned` | base schema |
| v2 | `items.file_name` (nullable) | display name for image/file clips |
| v3 | `app_log` table + `timestamp` index | feature-16 metadata-only activity log |
| v4 | `items.char_count` (nullable) | feature-17 masked-row hidden-length render |
| v5 | `items.mask_head`, `items.mask_tail` (nullable) | feature-17 partial-mask-style fragments |
| v6 | `items_last_seen_at_idx` on `items(last_seen_at)` | fix-16 C: both hot recency queries (`recent()`, `enforceCapacity`) now order by `last_seen_at`, not `captured_at`; index-only, rewrites no rows |

`content_hash` is a `.blob` UNIQUE column holding the keyed-HMAC dedupe fingerprint
(`CryptoBox.mac`, see [[capture-arch]] for the v2 framed input it now MACs). The
UNIQUE constraint is what makes `insertOrBump`'s twin lookup a single indexed SELECT
returning at most one row.

## Dedupe is bump-based (fix-16)

Before fix-16, dedupe was a single-row `recentHash()` check (compared only the newest
row) plus `INSERT OR REPLACE` as the collision backstop: a match anywhere deeper in
history silently deleted the old row (payloads cascade, pin lost, new UUID, its id
never forwarded to the search index), and re-copying an *expired* row still hit the
duplicate path and stored nothing, losing the fresh copy. fix-16 replaced both defects
with one transactional lookup-and-branch.

### `insertOrBump`

```swift
public enum InsertOutcome: Equatable, Sendable {
    case bumped
    case inserted(purgedExpiredTwin: UUID?)
}

func insertOrBump(_ item: ClipItem, now: Date) async throws -> InsertOutcome
```

`insertOrBump` is now the ONLY commit entry point on `ClipStoring` (the capture seam);
it replaced `insert`/`recentHash`/`touchLastSeen` on the protocol. One `dbQueue.write`
transaction:

```mermaid
flowchart TD
    Start["insertOrBump(item, now)"] --> Select["SELECT id, pinned, expires_at\nFROM items WHERE content_hash = item.contentHash"]
    Select -->|"no row"| Fresh["insertRow(item)\nreturn .inserted(purgedExpiredTwin: nil)"]
    Select -->|"twin found"| Live{"twin.pinned\nOR twin.expiresAt >= now ?"}
    Live -->|"yes: live twin"| Bump["UPDATE last_seen_at, expires_at,\nchar_count, mask_head, mask_tail\nWHERE id = twin.id\nreturn .bumped"]
    Live -->|"no: expired, unpinned"| Purge["deleteItems([twin.id])  -- payloads cascade\ninsertRow(item)\nreturn .inserted(purgedExpiredTwin: twin.id)"]
```

- **Live twin (pinned OR unexpired) -> bump.** The UPDATE touches only
  `last_seen_at` (the injected `now`, never `Date()`, for determinism), `expires_at`
  (the incoming capture's CURRENT category TTL), and the feature-17 mask columns
  (`char_count`/`mask_head`/`mask_tail`, refreshed for the current mask style). NOT
  touched: `id`, `captured_at`, `pinned`, `primary_type`, `redacted`, `labels_json`,
  `source_*`, `byte_size`, `content_hash`, `key_id`, `file_name`, and every payload
  row. A pinned secret re-copied later must never come back unpinned (CLAUDE.md §6),
  and a re-seal would draw a fresh nonce, so the ciphertext must stay byte-identical.
  Pinned exempts a *past-expiry* twin from the purge arm too: pinning is the
  keep-past-TTL override everywhere else in the app, so a bump honors it here.
- **Expired unpinned twin -> purge, then insert fresh.** The twin is deleted through
  the shared `deleteItems` primitive (payloads cascade) and the fresh row inserted in
  the SAME transaction, so the caller-visible outcome is atomic: never a moment with
  both rows present, or neither. The twin's id is returned so the caller (see
  [[capture-arch]]) can forward it to `SearchIndexing.remove` before the fresh row's
  own index add.
- **No twin -> plain INSERT.** `insertRow(_:in:)` is the shared row+payloads INSERT
  primitive; both `insert(_:)` (the public plain-INSERT test-seeding primitive, kept
  off `ClipStoring` so the capture seam has exactly one commit entry point) and every
  arm of `insertOrBump` that stores a fresh row funnel through it, so the two
  statements cannot drift.
- **No `OR REPLACE` anywhere on `items`.** Inside the transaction the SELECT-then-INSERT
  cannot race (GRDB's `DatabaseQueue` serializes writers), so a UNIQUE `content_hash`
  conflict now means a logic bug or a negligible cross-format HMAC collision: it
  throws (`DatabaseError`/`SQLITE_CONSTRAINT`) and propagates to the caller instead of
  silently destroying the existing row. See [[capture-arch]] for how the coordinator
  handles the throw (logs the error TYPE only, posts the non-suppressible
  `.storeWriteFailed` notice, destroys nothing).

### Decided semantics worth knowing

- **A per-row custom TTL (ui-07 `setExpiry`) is overwritten by a bump.** A re-copy is
  treated as a fresh capture event that keeps identity but carries the category TTL,
  the same rule fix-09 already applies to Move to Secure's `expires_at` handling.
  Pinned by `testBumpOverwritesPerRowCustomTTL`; see `docs/findings.md` (2026-07-24)
  if you're weighing whether to change it.
- **A manually-secured row (feature-14) bumped by a re-copy of its non-secret-shaped
  content** takes the incoming category's TTL, not the credential TTL, consistent with
  fix-09 (a secured row keeps its non-credential expiry).
- **`insert(_:)` survives** as a public plain-INSERT primitive purely for test fixture
  seeding; it is deliberately not on `ClipStoring`.

## Fingerprint v2 framing (fix-16 A)

The dedupe fingerprint stays a keyed HMAC (`CryptoBox.mac`, under the HKDF `"CopyNest-
dedupe-hmac"` subkey, unchanged) so the on-disk `content_hash` still cannot be used to
confirm a guessed clipboard value. What changed is the byte layout `mac` runs over,
built by `CaptureCoordinator.fingerprintInput` (see [[capture-arch]] for the call
site):

```
input  := tag || pair_1 || ... || pair_n
tag    := "copynest.fp.v2"                       (14 ASCII bytes, fixed)
pair_i := be64(len(uti_i)) || utf8(uti_i) || be64(len(payload_i)) || payload_i
```

The old input was raw payload bytes concatenated with no delimiter and no UTI at all,
so `{"ab","c"}` and `{"a","bc"}` MAC-collided, and two clips with identical bytes under
different type lists also collided. Length-prefixing every field makes the encoding
injective (no byte can be read as belonging to two different field boundaries); the
UTI inside the input closes the second collision class. `be64` is a fixed-width 8-byte
big-endian length: no varint continuation-bit state, negligible cost at clip sizes,
and an explicit wire order so the digest is a property of the format, not of host
memory order.

**One-time dedupe amnesty.** The `"copynest.fp.v2"` tag domain-separates every v2
digest from the pre-fix unframed-concatenation scheme. Existing rows keep their v1
digest; nothing is re-hashed and no plaintext is ever recomputed. The first re-copy of
pre-fix content after upgrade will not match its old row (`insertOrBump` sees no twin):
it inserts a fresh v2 row beside the old one, which then ages out through its own TTL,
eviction, or manual delete. One-time, per-row, self-healing; the only user-visible
effect is a possible transient duplicate pair in history. Pinned end-to-end by
`testRecopyOfSeededV1RowInsertsFreshRowAndLeavesOldUntouched`
(`Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift`) and at the pure-function level
by `testV1DigestNeverMatchesV2DigestForSameContent` (`FingerprintV2Tests.swift`).

## Recency: `captured_at` is immutable, `last_seen_at` is the sort key (fix-16 C)

`captured_at` stays the first-copy fact forever (the detail pane's "Captured" field,
see [[ui-design]] §6.3, reads it and is untouched by this fix). `last_seen_at` is
written equal to `captured_at` on insert and moved forward by every bump; it is the
recency key everywhere a row's "how recently did I touch this" position matters:

- `HistoryQuery.recent()` orders `pinned DESC, last_seen_at DESC` (was `captured_at
  DESC`) and now SELECTs `last_seen_at` into `HistoryRow.lastSeenAt`.
- `ClipStore.enforceCapacity` evicts `ORDER BY last_seen_at ASC` (was `captured_at
  ASC`), so a frequently re-copied row is never evicted as "oldest" just because its
  original capture is old.
- `HistoryRow.lastSeenAt: Date?` (nil default only spares old test fixtures; production
  always populates it from the NOT NULL column) feeds the row-age display in
  `HistoryRowView`/`QuickStripView` via `RelativeAgeText(capturedAt: row.lastSeenAt ??
  row.capturedAt)`. See [[ui-design]] for the UI-facing consequence: a bumped row reads
  "just now" and sorts first, matching where it now lands.

Because `insertOrBump` never moves `last_seen_at` backward and `insert` seeds it equal
to `captured_at`, `last_seen_at >= captured_at` is an invariant (pinned by
`testLastSeenNeverPrecedesCaptured`); sorting by the column directly needs no
`max(captured_at, last_seen_at)` expression and stays index-friendly (v6's
`items_last_seen_at_idx`).

## `HistoryQuery`: the read side

`HistoryQuery` is a separate actor sharing the same `DatabaseQueue` as `ClipStore`
(exposed as `ClipStore.dbQueue` for exactly this reason). Every content-returning
method funnels through `notExpiredCondition` (`pinned = 1 OR expires_at IS NULL OR
expires_at >= ?`) before any decrypt, and `shouldMaskPreview` (credential /
redacted / credential-shaped label) before any ciphertext SELECT for a secret row.

| Method | Returns | Notes |
|---|---|---|
| `recent(limit:filter:search:now:)` | `[HistoryRow]` | fix-16: ordered by `pinned DESC, last_seen_at DESC`; metadata search only (`source_app_name`/`source_bundle_id` LIKE), content search is the view model's substring match over the decrypted preview. fix-21: a preview-path decrypt failure sets `HistoryRow.unreadable`, never throws. fix-22: the LIKE needle is escaped (below), so `%`/`_` in a search match literally instead of acting as SQL wildcards. |
| `pasteRequest(for:now:)` | `PasteRequest?` | full decrypted payloads for paste; excludes the OCR-derivative UTI. fix-21: a broken row returns nil (paste stays a no-op), same as before, plus a decrypt-failure signal. |
| `fullPreview(for:now:)` | `ItemDetail?` | pane/peek read model; masked body for a secret row, image bytes or full text otherwise. fix-21: a broken non-secret row's body degrades to `.text("")` (the detail pane's accepted residual, see below). |
| `revealContentBypassingMask(for:now:)` | `String?` | the one sanctioned mask bypass (feature-05 reveal); single sanctioned caller, see the doc comment in the source. fix-21: same fail-soft-plus-signal contract as every other read. |
| `imagePayload(for:now:)` | `Data?` | decrypted best-image payload for the row/detail thumbnail. fix-21: every attempted image UTI's failure is collected (deduped by the ledger, so a broken PNG tried before a working TIFF counts once). |
| `indexableEntries(now:)` | `[SearchIndexEntry]` | everything the in-memory search index may hold: expiry- and mask-gated, one entry per visible non-secret row. fix-21: a row with no decryptable text is skipped (no ghost entry) and its failure is still counted. |
| `isPinned(_:)` | `Bool?` | metadata only |
| `count(now:)` | `Int` | visible-row count for the menu-bar header, same gate as `recent()` |

`ClipStore.attachOCRText` and `reclassifyAsCredential` reuse `HistoryQuery`'s static
helpers (`notExpiredCondition`, `decodeLabels`, `decryptPreviewText`,
`shouldMaskPreview`) rather than forking the predicates, so the visibility and mask
gates cannot drift between the write and read sides. `decryptPreviewText` is the
compat wrapper that discards the fix-21 failure signal (accepted residual, see below);
`decryptPreviewTextTracked` is the instrumented primitive every read path actually uses.

## Metadata search: LIKE needle escaping (fix-22)

`recent(search:)` matches `source_app_name`/`source_bundle_id` with a SQL `LIKE
'%needle%'`. Before fix-22 the needle went in unescaped, so a `%` or `_` typed by
the user acted as a SQL wildcard against those two columns instead of matching
itself literally: a search for `"100%"` silently widened to "any string containing
100," and a bare `"%"` or `"_"` needle turned the metadata search into a dragnet
that matched almost every row.

```swift
static func escapeLikeNeedle(_ needle: String) -> String {
    needle
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "%", with: "\\%")
        .replacingOccurrences(of: "_", with: "\\_")
}
```

Both LIKE clauses now carry `ESCAPE '\'`, and the needle is run through
`escapeLikeNeedle` before it is embedded in the `%...%` pattern. **Backslash must be
escaped first.** Doubling the backslash after prefixing `%`/`_` with one would double
the escaping backslashes those two steps just introduced (`"\%"` would become
`"\\\\%"` instead of the correct `"\\\%"`, which literally matches a backslash
followed by a percent). Pinned by
`testEscapeLikeNeedleDoublesBackslashBeforeEscapingWildcards`.

The whitespace-only-needle short circuit is unchanged and sits upstream of escaping:
`recent()` trims the needle first, and an empty result skips the LIKE clause (and
`escapeLikeNeedle`) entirely, so "no filter" still means "no filter," not "match
every row via an empty pattern." Content search (the view model's substring match
over the decrypted preview) is untouched by this fix; only the two SQL metadata
columns were ever wildcard-exposed.

## Decrypt-failure surfacing (fix-21)

Every decrypt call site used to swallow its failure with `try?`/`??` -- fail-soft, but
also silent: a broken row rendered as `preview == ""`, indistinguishable from a genuinely
empty copy, invisible to search, and a no-op on paste with no explanation anywhere. fix-21
keeps every read fail-soft (no throw ever escapes a public `HistoryQuery` method, no row is
deleted or repaired) and makes the failure visible: named, classified, and signaled exactly
once per occurrence.

### Taxonomy and the one choke point

`DecryptFailureClass.classify(error:rowKeyID:activeKeyID:)` (`Security/DecryptFailure.swift`,
pure, Foundation-only, the same posture as `PIITagging`/`ScreenRecordingDetector`) turns a
thrown `CryptoBox.open` error into one of three classes, driven by what CryptoKit's AES-GCM
can actually distinguish:

| Class | When | What it means |
|---|---|---|
| `.keyMismatch` | `authenticationFailure`, row's `key_id` != active `crypto.keyID` | sealed under a different key: a foreign/restored database, or pre-fix-20 orphaning |
| `.authFailure` | `authenticationFailure`, `key_id` matches | tamper or bit-rot -- GCM cannot tell the two apart, this is exactly what the AAD bought detection of |
| `.corruptPayload` | any other thrown error (nonce/tag length, anything unexpected) | a structurally invalid blob |

Every decrypt attempt funnels through one private choke point, `HistoryQuery.attemptOpen`,
so a mismatch/tamper/corruption is never classified two different ways at two call sites:

```mermaid
flowchart TD
    Call["decryptPayloadData(itemID, uti, rowKeyID)"] --> Open["attemptOpen:\ncrypto.open(sealed, aad)"]
    Open -->|"success"| CheckStale{"rowKeyID != crypto.keyID?"}
    CheckStale -->|"yes"| Stale["staleKeyIDs.insert(itemID)\n(log-only anomaly, A1)"]
    CheckStale -->|"no"| Ok(["return data"])
    Stale --> Ok

    Open -->|"throw"| Classify["DecryptFailureClass.classify"]
    Classify --> Event["DecryptFailureEvent\n(itemID, class, uti, rowKeyID)"]
    Event --> Collect["passEvents.append\n(per dbQueue.read pass)"]
```

**The `key_id` comparison never gates the decrypt** (fix-21 A2): `attemptOpen` always tries
`crypto.open` first; the row's stored `key_id` only REFINES the class after a failure already
happened. Skipping the open on a mismatched `key_id` would turn a corrupt-but-recoverable
metadata column into data loss -- the opposite of what this fix exists to prevent. The
anomaly case (`open` SUCCEEDS while `key_id` disagrees with the active key) is not a failure
at all: it is a log-only `staleKeyIDMetadata` event, never a notice, never a row flag; nothing
about the decrypt or the row's `key_id` column is touched.

### Per-pass collection, per-session debounce, one summary

Every public content-reading method runs its `dbQueue.read` block with local `passEvents`/
`passStaleKeyIDs` collectors, then calls the actor's `reportFailures(_:staleKeyIDs:)` once the
block returns. `reportFailures` filters through `DecryptFailureLedger` (a `Set` of
`(itemID, failureClass)` pairs, owned per `HistoryQuery` instance -- not persisted, so a fresh
launch's fresh actor re-notifies for a still-broken row, deliberately: a persisted "already
complained" mute is the wrong direction for a security signal) and, only if anything survives
the filter, builds exactly ONE `DecryptFailureSummary` and hands it to `failureSink`. A repeat
`recent()` call on an already-reported row costs nothing: the capture-driven reload loop
(`HistoryPanelViewModel.reload` on every `changeCount` tick) surfaces a broken row once, not
every tick. `setFailureSink(_:)` is the data-out seam (mirrors `CaptureCoordinator.onSkip`):
`HistoryQuery` imports neither the log store nor the notice center, `AppDelegate.bootstrap()`
wires the sink to one `appLog.error` line (unmuteable audit trail) plus one coalescing
`noticeCenter.post(.decryptFailure(count:))` (dropped by `shouldPresent` if the user suppressed
the kind, see [[notifications-arch]]). A summary carries counts, up to 5 item ids, the distinct
mismatch `key_id`s, and the stale-key-id anomaly count -- never plaintext, ciphertext, or a
content length.

### `key_id` joins every content SELECT

`recent`, `pasteRequest`, `fullPreview`, `imagePayload`, `indexableEntries`, and
`revealContentBypassingMask` all add `key_id` to their existing `items` fetch (a metadata
column, no extra query) and pass the row's real `key_id` down into the decrypt helpers, so
`SealedPayload.keyID` is now the ROW's stored keyID instead of the `crypto.keyID` placeholder
it used to default to. `CryptoBox.open` still ignores the field entirely -- decryption is,
and stays, keyed only by the one active `crypto` instance; `key_id` is read-back metadata for
classification, never a second key source.

### Row rendering: listed, never masked, never absent

`HistoryRow.unreadable: Bool` is set by `recent()` when a row's preview-path decrypt fails
(any class). A secret row never reaches a preview decrypt (`shouldMaskPreview` runs first), so
it can never be flagged unreadable from this path -- mask and unreadable are mutually
exclusive by construction. The shared `maskedDisplay`/`RowDisplayText` shim (in
`HistoryPanelViewModel.swift`) gains a `.unreadable` case, checked after the credential/redacted
mask branch and before the empty-text and image branches (a genuinely empty copy is not
"broken", and a broken row is never mistaken for a photo), rendered as the neutral caption
"Can't read this item" everywhere the shim is consumed: `HistoryRowView`, `QuickStripView`,
`MenuBarPopoverContent`. `DetailPaneView`'s `.unreadable` arm is unit-reachable (the exhaustive
switch needs it) but not reachable through `fullPreview` today: the detail pane's `ItemDetail
.Body` has no unreadable case, so a broken row's detail body degrades to `.text("")` -- an
accepted residual (fix-21 E3), not a regression; a dedicated detail-pane treatment is UI polish
for a later plan. Row affordances stay as they were: paste already no-ops (nil `PasteRequest`),
delete and pin keep working (they're metadata operations that never touch ciphertext).

### Accepted residuals

- The `try?` around the payload-row FETCH in `decryptPayloadData` (a GRDB read fault, not a
  decrypt failure) stays fail-soft and uncounted -- a database fault is a different taxonomy,
  parked for a future pass.
- `ClipStore`'s write-side uses of `decryptPreviewText` (`reclassifyAsCredential`'s char-count
  backfill, `attachOCRText`'s mask re-check) stay un-instrumented: a failure there degrades to a
  nil backfill, benign and outside the read-path story this fix closes.
- The detail pane's blank body for an unreadable row (above).
- Per-session debounce re-notifies every launch for a persistently broken row (deliberate, B1).
- **The `key_id` column itself is forgeable.** It is plain, unauthenticated metadata (the AAD
  covers only `itemID + uti`, never `key_id`), so an attacker with DB write access can flip a
  row's `key_id` to a foreign UUID and downgrade a genuine `.authFailure` tamper signal to the
  strictly more reassuring `.keyMismatch` story. The comparison never gates the decrypt (above),
  so this changes only which class label a tamper gets, never whether the row opens; it is
  already outside fix-20's threat model (DB write access), the same acceptance as the
  tombstone-keyID residual (`docs/findings.md`, fix-20 accepted residuals, 2026-07-24). SQLCipher
  (feature-10) is the systemic answer. Dated: `docs/findings.md`, 2026-07-25.

## Other `ClipStore` writes (outside the capture seam)

These are deliberately NOT on `ClipStoring`: that protocol is the capture seam, and
none of these are things a fresh capture does.

| Method | Purpose | Deleted-row id returned? |
|---|---|---|
| `attachOCRText(itemID:text:now:)` | seals OCR-recognized text as a second payload row (feature-09); re-checks liveness AND the current mask state in one transaction so a row secured mid-OCR gets no new ciphertext | n/a |
| `clearMaskFragments()` | feature-17 R4: NULLs every stored `mask_head`/`mask_tail` (style switch back to hide-all); `@discardableResult Int` = changed-row count, backs fix-26's launch reconcile | n/a |
| `enforceCapacity(maxItems:)` | evicts `ORDER BY last_seen_at ASC` past the cap (fix-16 C) | yes, `[UUID]` |
| `purgeExpired(now:)` | deletes expired unpinned rows | yes, `[UUID]` |
| `deleteAll(preservePinned:)` | Clear History primitive; **no call sites today** | no -- see `docs/findings.md` (2026-07-24), whichever plan wires Clear History must fix this |
| `delete(id:)`, `setPinned(_:id:)`, `setExpiry(_:id:)` | row-menu actions (ui-03/ui-07) | n/a |
| `reclassifyAsCredential(id:style:now:)` | Move to Secure (feature-14); see [[move-to-secure-arch]] | n/a (search-index drop is the caller's job, same as here) |

## Search-index ghost audit (fix-16 D)

A "ghost" is a decrypted-text entry lingering in `SearchIndex` for a row that no
longer exists (or is no longer visible), letting a search confirm content that should
be gone. The pre-fix `OR REPLACE` at the old `insert` was the one real ghost source:
the replaced row's id never reached `SearchIndex.remove`. fix-16 closes it by
forwarding the expired-twin id from `insertOrBump`'s purge arm (see [[capture-arch]]
for where the coordinator calls `indexer.remove(ids:)`, BEFORE the fresh row's index
add). Every other removal path already forwarded ids correctly (`CaptureCoordinator`
maintenance, `AppDelegate.delete`/`moveToSecure`/`purgeExpiredClips`) and needed no
change. `deleteAll` is the one open gap, tracked as a finding, not fixed here (no
caller exists yet).

## Security invariants

- **No path may destroy a row as a side effect of insert.** The whole point of fix-16:
  `OR REPLACE` is gone from `items`; a `content_hash` UNIQUE conflict throws loudly
  (error TYPE only, never the message, which can embed SQL and bound payload bytes)
  instead of silently deleting an unrelated row. Pinned by
  `testInsertConflictThrowsAndDestroysNothing`.
- **A pinned row's pin, UUID, and payload ciphertext survive a re-copy.** SECURITY PIN
  by `testBumpKeepsUUIDPinAndPayloadsAndRefreshesTTL` and
  `testPinnedRowPastExpiryBumpsNotReplaced`: a pinned secret silently coming back
  unpinned (re-TTL'd to 60s) is the CLAUDE.md §6 data-loss violation this fix exists
  to close.
- **The fingerprint stays a keyed HMAC**, under the unchanged HKDF subkey: the store
  still cannot be used to confirm guessed clipboard values, and v2 adds no new
  plaintext at rest (the domain tag and lengths exist only inside the MAC input, never
  a stored column).
- **The expired-twin purge forwards its id to the search index in a non-throwing call**
  ordered before any new add, so no decrypted text outlives its row.
- **`content_hash` is still cleartext metadata at rest.** Closing that is feature-10
  (SQLCipher whole-DB encryption), not this fix.
- **A metadata search needle can't act as a wildcard probe (fix-22).** `escapeLikeNeedle`
  plus `ESCAPE '\'` means a `%`/`_` in a search matches itself, never "any string" or
  "any character"; a crafted needle can no longer widen a metadata search into a
  dragnet over `source_app_name`/`source_bundle_id`. SECURITY PIN:
  `testBarePercentNeedleMatchesOnlyLiteralPercentRows`,
  `testBareUnderscoreNeedleMatchesOnlyLiteralUnderscoreRows`.
- **A decrypt failure is visible, never data loss (fix-21).** The `key_id` comparison only
  classifies a failure after it happens; it never gates whether `crypto.open` is attempted, so
  a lying metadata column can never turn a recoverable row into a silently skipped one.
  SECURITY PIN: `testKeyIDComparisonNeverGatesTheDecrypt`.
- **A masked row never decrypts, so it can never emit a decrypt-failure event from preview
  (fix-21).** `shouldMaskPreview` still runs before any ciphertext SELECT on every preview
  path; this fix adds no new decrypt path and no mask bypass. SECURITY PIN:
  `testMaskedRowNeverDecryptsAndNeverFlagsUnreadable`.
- **Fail-soft plus exactly one signal per `(row, class)` per session (fix-21).** A broken row
  never throws out of a public `HistoryQuery` method and is signaled once, not once per reload
  tick. SECURITY PIN: `testMismatchRowRendersFailSoftAndSignalsExactlyOnce`,
  `testDebounceAcrossReloadsOnSameQueryInstance`, `testFreshQueryInstanceReNotifiesAfterRestart`.
- **No content ever rides a decrypt-failure signal (fix-21).** Every log line, notice, summary,
  and event in the new path carries metadata only (ids, classes, counts, keyIDs); the
  `MasterKeySecretSweepTests` pattern applied to this surface. SECURITY PIN:
  `DecryptFailureSweepTests.testNoContentLeaksAcrossTheEntireSignalPath`.

## Tests

| Test file | Pins |
|---|---|
| `ClipStoreInsertOrBumpTests.swift` | the full bump/purge/insert matrix: pin/UUID/payload survival on bump, pinned-past-expiry still bumps, expired-unpinned twin purged and replaced, `recent()`/eviction order by `last_seen_at`, mask-column refresh (feature-17 R3.1), the custom-TTL-overwrite semantic, the `last_seen_at >= captured_at` invariant, the v1-seed amnesty leaves the old row byte-identical, v6 migration creates the index |
| `ClipStoreDedupeRedTests.swift` | the two hardest security pins in isolation: insert conflict throws and destroys nothing; eviction picks least-recently-seen, not first-captured |
| `FingerprintV2Tests.swift` | the pure `fingerprintInput` framing: pair-boundary separation, UTI inclusion, the domain tag, v1-vs-v2 non-collision, empty-payload/empty-UTI edge injectivity, pair-order sensitivity, the 8-byte big-endian length encoding |
| `CaptureCoordinatorTests.swift` (dedupe section) | end-to-end: v1-seed re-copy inserts fresh and leaves the old row untouched, expired-twin purge forwards its id to the index before the new add, a bump adds no index entry and leaves no ghost, a bump still pulses `onCapture` and logs `.duplicate`, a throwing store surfaces `.storeWriteFailed` with no `onCapture`, a bump runs no purge/capacity/OCR maintenance, mask-column refresh under partial/hide-all styles at `insertOrBump` call time |
| `ClipStoreMaskFragmentsTests.swift` | v5 migration; insert -> `recent()` round-trips `maskHead`/`maskTail`; `clearMaskFragments` purges every row; `deleteAll` destroys rows carrying fragments (the panic-wipe pin) |
| `DecryptFailureClassifierTests.swift` | fix-21 taxonomy + ledger, pure: the classification matrix across error shapes and `key_id` pairs, the ledger's per-`(itemID, class)` debounce (including a changed class re-reporting), an anomaly-only pass builds no summary |
| `HistoryQueryDecryptFailureTests.swift` | fix-21 end to end through every read path: fail-soft + exactly-once signal, debounce across reloads and across a fresh instance (restart), `key_id` never gates the decrypt, the mask gate holds, `indexableEntries` skips the broken row with no ghost, `pasteRequest`/`imagePayload`/`fullPreview`/`revealContentBypassingMask` on a broken row, the stale-`key_id` anomaly's own per-item debounce |
| `Tests/CopyNestUITests/UnreadableRowDisplayTests.swift` | `RowDisplayText.unreadable` renders the caption, not bullets, not blank |
| `DecryptFailureSweepTests.swift` | fix-21 §6 sentinel sweep: seeds sentinel plaintext, forces every failure class plus the anomaly, asserts the sentinel/ciphertext/base64 never appear anywhere in the new signal path |
| `HistoryQuerySearchEscapingTests.swift` | fix-22: `%`/`_` match literally in both searched columns, the backslash-first escape ordering (`escapeLikeNeedle`), a bare `%`/`_` needle matches only literal-metachar rows (not every row), a stored literal backslash stays findable, mixed backslash+wildcard sequences are matched independently, and a whitespace-only needle still skips the clause entirely |

---
*Generated: 2026-07-24*
*Based: Sources/CopyNestCore/Storage/ClipStore.swift, Sources/CopyNestCore/Storage/HistoryQuery.swift, Sources/CopyNestCore/Storage/SearchIndex.swift, Sources/CopyNestCore/Capture/CaptureCoordinator.swift (ClipStoring/InsertOutcome/fingerprintInput), docs/plan/fix-16-dedupe-bump-correctness(-detailed).md, Tests/CopyNestCoreTests/ClipStoreInsertOrBumpTests.swift, Tests/CopyNestCoreTests/ClipStoreDedupeRedTests.swift, Tests/CopyNestCoreTests/FingerprintV2Tests.swift*
*Prompt: Create the storage-arch component doc (fix-16 dedupe correctness plan loop, docs step): the schema and migrations through v6, the insertOrBump bump/purge/insert transaction replacing recentHash/touchLastSeen/OR REPLACE, the v2 framed fingerprint and its one-time amnesty, the last_seen_at recency decision, the HistoryQuery read surface, the other ClipStore write methods, the search-index ghost audit, and the security invariants + tests.*

*Updated: 2026-07-24*
*Based: docs/components/classifier-arch.md (fix-18 alphabet-aware hex secret detection)*
*Prompt: Cross-link the new classifier-arch component doc from the TOC (labels_json is classifier output, persisted here unchanged by fix-18).*

*Updated: 2026-07-24*
*Based: docs/components/security-arch.md (fix-20 master key store hardening)*
*Prompt: Cross-link the new security-arch component doc from the TOC: the master key it hardens is what CryptoBox seals payloads under, unchanged by fix-20 (no AAD/HMAC/ClipStore change).*

*Updated: 2026-07-25*
*Based: Sources/CopyNestCore/Security/DecryptFailure.swift, Sources/CopyNestCore/Storage/HistoryQuery.swift, Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift (RowDisplayText/maskedDisplay), Sources/CopyNestUI/Panel/{HistoryRowView,QuickStripView,DetailPaneView}.swift, Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift, Sources/CopyNestApp/AppDelegate.swift, docs/plan/fix-21-decrypt-failure-surfacing-detailed.md (sections A, B, E)*
*Prompt: Add the "Decrypt-failure surfacing (fix-21)" section: the DecryptFailureClass taxonomy and the attemptOpen choke point, the key_id-never-gates rule and the log-only staleKeyIDMetadata anomaly, per-pass collection + per-session ledger debounce + the setFailureSink data-out seam, key_id joining every content SELECT, the HistoryRow.unreadable / RowDisplayText.unreadable row rendering (listed, never masked, never absent) and the accepted detail-pane residual, plus new security invariants and the fix-21 test-file rows.*

*Updated: 2026-07-25*
*Based: Sources/CopyNestCore/Storage/HistoryQuery.swift (escapeLikeNeedle, recent()), docs/plan/fix-22-low-priority-hardening.md (audit item 1), Tests/CopyNestCoreTests/HistoryQuerySearchEscapingTests.swift*
*Prompt: Add the "Metadata search: LIKE needle escaping (fix-22)" section: escapeLikeNeedle and the ESCAPE '\' clause on both searched metadata columns, the backslash-first ordering rationale, and the whitespace-only-needle short circuit staying upstream of escaping. New security invariant and the fix-22 test-file row.*
