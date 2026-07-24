# Storage: ClipStore, HistoryQuery, and dedupe (fix-16)
#copynest/storage #arch

> [[capture-arch]]: the capture pipeline that builds each `ClipItem` and calls `insertOrBump`
> [[classifier-arch]]: `ClassificationOutcome.labels` is what persists as this table's `labels_json`; `isCredentialShape`/`isPII` drive `primary_type`
> [[move-to-secure-arch]]: `reclassifyAsCredential`, the other write path on `ClipStore` outside the capture seam
> [[logging-arch]]: the metadata-only `app_log` table, migrated (v3) in the same `ClipStore` migrator
> [[security-arch]]: `CryptoBox`'s master key comes from here (`MasterKeyStoring`); the fix-20 `KeychainItemEngine`/data-protection-keychain hardening never touches the AAD or a sealed row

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
- Sources/CopyNestCore/Capture/CaptureCoordinator.swift (`ClipStoring`, `InsertOutcome`, `fingerprintInput`)
- Sources/CopyNestCore/Security/CryptoBox.swift (`mac`, `seal`/`open`)
- Tests/CopyNestCoreTests/ClipStoreInsertOrBumpTests.swift
- Tests/CopyNestCoreTests/ClipStoreDedupeRedTests.swift
- Tests/CopyNestCoreTests/FingerprintV2Tests.swift
- Tests/CopyNestCoreTests/ClipStoreMaskFragmentsTests.swift
- Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift
- docs/plan/fix-16-dedupe-bump-correctness.md (scope + done-criteria)
- docs/plan/fix-16-dedupe-bump-correctness-detailed.md (implementation plan, the source for the byte layout and the transaction body below)
- docs/findings.md (the fix-16 dedupe findings, 2026-07-24 entries)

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
| `recent(limit:filter:search:now:)` | `[HistoryRow]` | fix-16: ordered by `pinned DESC, last_seen_at DESC`; metadata search only (`source_app_name`/`source_bundle_id` LIKE), content search is the view model's substring match over the decrypted preview |
| `pasteRequest(for:now:)` | `PasteRequest?` | full decrypted payloads for paste; excludes the OCR-derivative UTI |
| `fullPreview(for:now:)` | `ItemDetail?` | pane/peek read model; masked body for a secret row, image bytes or full text otherwise |
| `revealContentBypassingMask(for:now:)` | `String?` | the one sanctioned mask bypass (feature-05 reveal); single sanctioned caller, see the doc comment in the source |
| `imagePayload(for:now:)` | `Data?` | decrypted best-image payload for the row/detail thumbnail |
| `indexableEntries(now:)` | `[SearchIndexEntry]` | everything the in-memory search index may hold: expiry- and mask-gated, one entry per visible non-secret row |
| `isPinned(_:)` | `Bool?` | metadata only |
| `count(now:)` | `Int` | visible-row count for the menu-bar header, same gate as `recent()` |

`ClipStore.attachOCRText` and `reclassifyAsCredential` reuse `HistoryQuery`'s static
helpers (`notExpiredCondition`, `decodeLabels`, `decryptPreviewText`,
`shouldMaskPreview`) rather than forking the predicates, so the visibility and mask
gates cannot drift between the write and read sides.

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

## Tests

| Test file | Pins |
|---|---|
| `ClipStoreInsertOrBumpTests.swift` | the full bump/purge/insert matrix: pin/UUID/payload survival on bump, pinned-past-expiry still bumps, expired-unpinned twin purged and replaced, `recent()`/eviction order by `last_seen_at`, mask-column refresh (feature-17 R3.1), the custom-TTL-overwrite semantic, the `last_seen_at >= captured_at` invariant, the v1-seed amnesty leaves the old row byte-identical, v6 migration creates the index |
| `ClipStoreDedupeRedTests.swift` | the two hardest security pins in isolation: insert conflict throws and destroys nothing; eviction picks least-recently-seen, not first-captured |
| `FingerprintV2Tests.swift` | the pure `fingerprintInput` framing: pair-boundary separation, UTI inclusion, the domain tag, v1-vs-v2 non-collision, empty-payload/empty-UTI edge injectivity, pair-order sensitivity, the 8-byte big-endian length encoding |
| `CaptureCoordinatorTests.swift` (dedupe section) | end-to-end: v1-seed re-copy inserts fresh and leaves the old row untouched, expired-twin purge forwards its id to the index before the new add, a bump adds no index entry and leaves no ghost, a bump still pulses `onCapture` and logs `.duplicate`, a throwing store surfaces `.storeWriteFailed` with no `onCapture`, a bump runs no purge/capacity/OCR maintenance, mask-column refresh under partial/hide-all styles at `insertOrBump` call time |
| `ClipStoreMaskFragmentsTests.swift` | v5 migration; insert -> `recent()` round-trips `maskHead`/`maskTail`; `clearMaskFragments` purges every row; `deleteAll` destroys rows carrying fragments (the panic-wipe pin) |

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
