# Fix 16 · Dedupe correctness (bump, framing, expired rows): detailed plan

**Track:** Fix  **Order:** 46  **Status:** Done (2026-07-24; implemented as specified; review SHIP)  **Depends on:** fix-13 (fingerprint built in the payload loop)
**Companion to:** `docs/plan/fix-16-dedupe-bump-correctness.md` (defects, the taken bump decision, done-criteria)

The light plan's three defects share one design: a newest-row-only `recentHash`
check, a UNIQUE `content_hash` column, and `INSERT OR REPLACE` as the collision
backstop. The decision is taken (bump-existing-row dedupe); this plan makes the
three steps concrete: the framed v2 fingerprint (A), the one-transaction
insert-or-bump (B), the recency sort key (C), the search-index ghost audit (D),
the test-first list (E), and the scope fences (F).

## Current state (verified at HEAD, 2026-07-23)

Line numbers below are current; the light plan's citations drifted (its
`ClipStore.swift:215-228, 242` are now `238-260, 287-300`).

- `ClipStore.swift:47` - `content_hash` UNIQUE constraint (schema v1).
- `ClipStore.swift:132` - `INSERT OR REPLACE INTO items`: any deeper-history
  fingerprint match silently deletes the old row (payloads cascade, pin lost,
  new UUID), and nothing forwards the destroyed id to the search index.
- `ClipStore.swift:238-242` - `recentHash()`: newest row only, no expiry
  condition.
- `ClipStore.swift:253-260` - `touchLastSeen(hash:charCount:maskHead:maskTail:)`:
  updates `last_seen_at` + the feature-17 mask columns, never `expires_at`.
- `ClipStore.swift:287-300` - `enforceCapacity` orders by `captured_at ASC`
  (line 295), so a frequently re-copied row would still be evicted as "oldest".
- `ClipStore.swift:117` - `let registered = ["v1", "v2", "v3", "v4", "v5"]`
  (migration bookkeeping; C adds "v6").
- `CaptureCoordinator.swift:262-298` - the payload loop appends raw payload
  bytes to `hashInput` (line 296): no length framing, and the UTI is not part
  of the input at all.
- `CaptureCoordinator.swift:356-361` - the bare-SHA upgrade note plus
  `crypto.mac(hashInput)` and the `recentHash()` compare;
  `CaptureCoordinator.swift:376-385` - the duplicate arm (touch + pulse + skip).
- `CaptureCoordinator.swift:436-451` - the insert do/catch: logs the error TYPE
  only, posts the `.storeWriteFailed` notice. Reused unchanged by B's conflict
  behavior.
- `CryptoBox.swift:32-39` - `mac(_:)`: HMAC-SHA256 under the HKDF subkey
  (info `"CopyNest-dedupe-hmac"`). Untouched by this fix.
- `HistoryQuery.swift:167` - `notExpiredCondition` (the shared liveness
  predicate); `HistoryQuery.swift:206` - `ORDER BY pinned DESC, captured_at
  DESC`.
- UI age display: `HistoryRowView.swift:289, 320` and `QuickStripView.swift:182`
  render `RelativeAgeText(capturedAt: row.capturedAt)`;
  `DetailPaneView.swift:169` formats `detail.capturedAt` as the "Copied" fact.
- `last_seen_at` is written on insert (equal to `captured_at`) and by
  `touchLastSeen`, but no query, sort, or eviction reads it. It has been a
  write-only column since v1; C makes it load-bearing.

## A. Fingerprint framing v2

### Byte layout

One pure helper, unit-testable with fixed byte literals:

```swift
// CaptureCoordinator (static) or a small FingerprintV2 enum in Capture/.
static func fingerprintInput(_ pairs: [(uti: String, payload: Data)]) -> Data
```

```
input  := tag || pair_1 || ... || pair_n
tag    := "copynest.fp.v2"                (14 ASCII bytes, fixed)
pair_i := be64(len(uti_i)) || utf8(uti_i) || be64(len(payload_i)) || payload_i
```

- `be64` is a fixed-width 8-byte big-endian unsigned length. Fixed-width over a
  varint: no continuation-bit state, constant cost (8 bytes is nothing at clip
  sizes), and the encoding is injective - every field is length-prefixed, so no
  byte can be read as belonging to two different boundaries. `{"ab","c"}` vs
  `{"a","bc"}` now differ. Big-endian is chosen as an explicit wire order so the
  digest is a property of the format, never of host memory order (both shipping
  architectures are little-endian; the format should not know that).
- The UTI is inside the input. Today's input is payload bytes only, so two clips
  with identical bytes under different type lists also MAC-collide (a second,
  quieter collision class than the split one). Framing closes both.
- Pair order: advertised order, first occurrence only - exactly the existing
  `seenTypes` discipline in the payload loop. Same representations in a
  different advertised order fingerprint differently; that is today's behavior
  too, and a false-negative dedupe is harmless (two rows, no data loss).
- The payload loop collects `pairs` instead of appending raw bytes;
  `crypto.mac(Self.fingerprintInput(pairs))` replaces `crypto.mac(hashInput)`.

### Versioning: domain tag inside the MAC input (chosen) vs a version column (rejected)

Chosen: the fixed `"copynest.fp.v2"` tag as the first bytes of the MAC input.
`CryptoBox.mac` and its HKDF subkey stay byte-for-byte unchanged, so no crypto
change and no plaintext recompute of old rows, ever. A v1 digest (MAC over the
raw unframed concatenation) can only equal a v2 digest if the old row's raw
bytes were themselves a valid v2 encoding starting with the tag - which
requires that exact content to have been copied earlier (planted), and even
then the failure is a wrong bump (a metadata refresh on an existing row),
never destruction, because `OR REPLACE` is gone (B). Accepted residual.

Rejected: a `fingerprint_version` column. It needs a schema migration, an extra
WHERE clause on every dedupe lookup, and buys nothing: v1 rows never need to be
identified, they only need to never match, and the digest itself already
carries that separation.

### One-time dedupe amnesty

Existing rows keep their v1 digests. The first re-copy of pre-fix content will
not match its old row: it inserts a fresh v2 row beside it, and the old row
ages out through its own TTL, eviction, or manual delete. One-time, per-row,
self-healing, no user-visible breakage beyond a possible transient duplicate
pair in history. The stale bare-SHA upgrade note at
`CaptureCoordinator.swift:356-359` is replaced by this amnesty note; the
companion light plan and `docs/design.md`'s storage section get one line each.

## B. The dedupe transaction: insertOrBump

### API

`ClipStoring` (the capture seam, `CaptureCoordinator.swift:12-29`) changes:

```swift
public enum InsertOutcome: Equatable, Sendable {
    /// A live twin (unexpired or pinned) with the same fingerprint was bumped in place.
    case bumped
    /// A fresh row was inserted. `purgedExpiredTwin` is the id of the expired-unpinned
    /// same-fingerprint row deleted in the same transaction (forward to
    /// SearchIndex.remove), or nil when there was no twin.
    case inserted(purgedExpiredTwin: UUID?)
}

// Replaces insert(_:), recentHash(), and touchLastSeen(...) on the protocol.
func insertOrBump(_ item: ClipItem, now: Date) async throws -> InsertOutcome
```

- `recentHash()` and `touchLastSeen(...)` are deleted from both the protocol and
  `ClipStore` (no other production call sites; test churn listed in E).
- `ClipStore.insert(_:)` survives as a public plain-INSERT primitive (the
  `OR REPLACE` is dropped from its SQL) because tests seed fixtures through it;
  it leaves the protocol so the capture seam has exactly one commit entry
  point. Internally, the row+payloads INSERT is factored into a private
  `insertRow(_ item: ClipItem, in db: Database)` shared by `insert(_:)` and
  `insertOrBump`, so the two statements cannot drift.

### Transaction body (one `dbQueue.write`)

1. `SELECT id, pinned, expires_at FROM items WHERE content_hash = ?` - the
   UNIQUE column guarantees at most one twin; the lookup rides the implicit
   unique index.
2. Branch on liveness in Swift with the same semantics as
   `HistoryQuery.notExpiredCondition` (`pinned OR expires_at IS NULL OR
   expires_at >= now`). It cannot reuse the SQL literal directly because the
   three-way branch (live twin / expired twin / no twin) needs the row either
   way; a comment binds the two and a test pins the pinned-past-expiry arm.
3. Live twin -> bump, return `.bumped`:

   ```sql
   UPDATE items SET last_seen_at = ?, expires_at = ?,
          char_count = ?, mask_head = ?, mask_tail = ?
    WHERE id = ?
   ```

   - `last_seen_at` = the injected `now` (determinism; no `Date()` inside).
   - `expires_at` = `item.expiresAt` - the value the coordinator computed from
     the CURRENT category TTL for this capture, NULL when the category has
     none. This is the "refresh TTL from the current category TTL" arm.
   - `char_count`/`mask_head`/`mask_tail` = the incoming item's values: the
     exact feature-17 R3.1 contract `touchLastSeen` carries today, including
     purge-by-bump under `.hideAll` (nil fragments overwrite to NULL).
   - NOT touched: `id`, `captured_at`, `pinned`, `primary_type`, `redacted`,
     `labels_json`, `source_*`, `byte_size`, `content_hash`, `key_id`,
     `file_name`, and every payload row (ciphertext byte-identical; E pins it).
   - Decided semantics, documented in code:
     - Refreshing a pinned row's `expires_at` is harmless (pin overrides
       expiry everywhere) and means a later unpin starts from the fresher TTL.
     - A per-row custom TTL (ui-07 `setExpiry`) is overwritten by a re-copy: a
       re-copy is a fresh capture event that keeps identity, and a fresh
       capture would have carried the category TTL. If the owner ever wants
       preserve-custom-TTL-on-bump, that is a follow-up toggle, not this fix.
     - A manually-secured row (feature-14) bumped by a re-copy of its content
       (which classifies non-secret - that is why it needed manual securing)
       takes the incoming category's TTL. Consistent with fix-09 (a secured
       row keeps its non-credential expiry) and the mirror of feature-17's
       accepted mask-column edge on this same path.
4. Expired-unpinned twin -> `Self.deleteItems(ids: [twinID], in: db)` (the
   shared primitive at `ClipStore.swift:319-326`; payloads cascade), then
   `insertRow(item)`, return `.inserted(purgedExpiredTwin: twinID)`. This kills
   defect 2: the fresh copy is stored, the dead ciphertext is gone, and the
   caller can forward the twin id to the index.
5. No twin -> `insertRow(item)`, return `.inserted(purgedExpiredTwin: nil)`.
6. Conflict behavior: the INSERT is plain. Inside the transaction the
   SELECT-then-INSERT cannot race (GRDB's `DatabaseQueue` serializes writers),
   so a UNIQUE violation now means a logic bug or a negligible cross-format
   HMAC collision - let GRDB's `DatabaseError` (SQLITE_CONSTRAINT) propagate.
   The coordinator's existing catch (`CaptureCoordinator.swift:436-451`)
   already logs the error TYPE only (never the message, which can embed SQL
   and bound payload bytes) and posts the non-suppressible `.storeWriteFailed`
   notice. Loud, user-visible, and no existing row is ever destroyed. No new
   error enum needed.

### Coordinator rewiring (`handle()`)

- Delete the `recentHash` compare and the whole pre-insert duplicate arm
  (`CaptureCoordinator.swift:360-385`). The `maskFragments` F2b recompute note
  updates: with `recentHash()`'s suspension gone there is now NO store
  suspension between reading live actor settings and the single write call, a
  strict tightening of the F2b window. The in-flight-write vs style-switch
  race is unchanged and stays covered by fix-26's launch reconcile.
- Build the `ClipItem` exactly as today, then one call inside the existing
  do/catch: `let outcome = try await store.insertOrBump(item, now: Date())`.
- `.bumped`: fire `onCapture?(committedType)`, then
  `noteSkip(.duplicate, types, app: sourceAppName)`, then return. Same
  observable UX as today's duplicate arm (icon pulse, panel refresh, skip log
  line); no index add (the row's entry already exists and the per-id upsert
  would be idempotent anyway), no maintenance, no OCR.
- `.inserted(purgedExpiredTwin)`: immediately
  `await indexer?.remove(ids: [twinID])` when the twin is non-nil - its own
  call, right after the insert returns and before the index add, NOT folded
  into the maintenance block (a `purgeExpired` throw there would skip the
  removal and ghost the twin; `SearchIndexing.remove` never throws, so this
  cannot fail the capture). Then the existing post-insert sequence runs
  unchanged: index add, purge + capacity + forward, OCR, log line,
  `onCapture`.

## C. Recency sort: keep captured_at immutable, sort and evict by last_seen_at

Decision: `captured_at` stays the immutable first-copy fact; `last_seen_at`
becomes the recency key everywhere.

Because `insert` sets `last_seen_at = captured_at` and a bump only moves
`last_seen_at` forward, `last_seen_at >= captured_at` is an invariant, so
`max(captured_at, last_seen_at)` is always just `last_seen_at`. Sort by the
column directly; no expression index needed.

Changes:

- `HistoryQuery.recent()` (line 206): `ORDER BY pinned DESC, last_seen_at DESC`
  and add `last_seen_at` to the SELECT list.
- `ClipStore.enforceCapacity()` (line 295): `ORDER BY last_seen_at ASC`. A
  frequently bumped row is never evicted as "oldest"; the row that goes is the
  one least recently SEEN, which is the retention notion users expect.
- Migration v6: `CREATE INDEX items_last_seen_at_idx ON items(last_seen_at)`,
  registered as "v6" and appended to the list at `ClipStore.swift:117`. Not
  strictly needed at this table size, but both hot queries now order by the
  column and v1 set the precedent by indexing `captured_at`; an index-only
  migration rewrites no rows (the "prefer no schema change" bar: row shape and
  data are untouched).
- `HistoryRow` gains `public let lastSeenAt: Date?` with a `nil` default in the
  explicit init (production always populates it from the NOT NULL column; the
  default only spares existing test fixtures, matching the init's stated
  pattern). The three row-age call sites (`HistoryRowView.swift:289, 320`,
  `QuickStripView.swift:182`) switch to
  `RelativeAgeText(capturedAt: row.lastSeenAt ?? row.capturedAt)`.
- UI string staleness: the row's relative age must follow the sort key. If it
  stayed on `captured_at`, a bumped row would sit at the top reading "3d ago"
  above a row reading "5m ago" - it looks like a sort bug. With the swap, the
  visible age and the ordering agree ("last seen just now"). The detail pane
  (`DetailPaneView.swift:169`) keeps `capturedAt` as the "Copied" fact,
  unchanged - that field is exactly what C preserves.

Rejected: bumping `captured_at`. It permanently rewrites when content first
entered history (the detail pane and any future sync/merge would lie), makes
`last_seen_at` redundant while the schema keeps carrying it, and cannot be
undone once rewritten. Its only advantage - no ORDER BY edits - is trivial,
since both queries change one column name either way. Also rejected: ordering
by `max(captured_at, last_seen_at)`, which the invariant reduces to
`last_seen_at` with a worse, non-indexable plan.

## D. Search-index ghost audit

The one real ghost source is the `OR REPLACE` at `ClipStore.swift:132`: the
destroyed row's id was never forwarded to `SearchIndex.remove`, so its
decrypted text lingered in the in-memory index until lock/wipe. Fix-16 removes
the REPLACE entirely and forwards the expired-twin id (B).

Audited clean (every current removal path forwards ids):

- `CaptureCoordinator.handle` maintenance (`purged + evicted`,
  `CaptureCoordinator.swift:473-479`).
- `AppDelegate.delete(rowID:)` (`AppDelegate.swift:1063-1070`).
- `AppDelegate.moveToSecure` (`AppDelegate.swift:1107-1117`).
- `AppDelegate.purgeExpiredClips` (`AppDelegate.swift:1122-1138`).

Out of fix-16 scope, recorded as findings:

- `ClipStore.deleteAll(preservePinned:)` (`ClipStore.swift:330-338`): no call
  sites today; its comment already obligates the future Clear History caller
  to prune or wipe the index. Whichever plan wires Clear History must make it
  return ids (or wipe) - ledger finding, not this fix.
- `attachOCRText`'s `INSERT OR REPLACE` (`ClipStore.swift:224`) targets the
  payloads `(item_id, uti)` PK on the SAME item: it replaces a derived payload
  row, destroys no items row, and the per-id index upsert is delete-then-insert,
  so no ghost. Noted so B's "no OR REPLACE" rule is not over-applied to it.
- Expired-but-unpurged rows keep their index entries until a purge cadence
  forwards them; the index contract is "narrows, never adds" and the visible
  rows come from the expiry-gated query, so nothing is disclosed. Pre-existing,
  accepted; not a ghost of a deleted row.

## E. Test-first list (the red step)

Determinism rule (fix-03): every expiry case injects `now`; every fingerprint
comes from fixed byte literals; the v1-amnesty seed row is written directly
with `crypto.mac(rawConcat)` so no test depends on time or ordering flakiness.
Crafted fixtures beat time-based flakiness everywhere a TTL boundary appears.

Store-level (real `ClipStore` via `ClipStoreTestCase`), new file
`ClipStoreInsertOrBumpTests.swift`:

1. `testBumpKeepsUUIDPinAndPayloadsAndRefreshesTTL` - pinned row, same-
   fingerprint item, `.bumped`; UUID, `pinned = 1`, and payload ciphertext
   byte-identical; `expires_at` equals the incoming item's; `last_seen_at`
   advanced. SECURITY PIN: a pinned secret silently unpinned is the §6
   data-loss violation this fix exists for.
2. `testPinnedRowPastExpiryBumpsNotReplaced` - pinned row with `expires_at` in
   the past still takes the bump arm (pin is the keep-past-TTL override), never
   the purge arm. SECURITY PIN.
3. `testExpiredUnpinnedTwinPurgedAndFreshRowInserted` - expired unpinned twin;
   `.inserted(purgedExpiredTwin: oldID)`; old row and payloads gone, fresh row
   with new UUID and fresh TTL. SECURITY PIN: defect 2 silently lost the only
   copy of a re-copied credential.
4. `testInsertConflictThrowsAndDestroysNothing` - seed a row with hash H via
   `insert(_:)`, `insert(_:)` a second item with hash H: throws
   `DatabaseError` (SQLITE_CONSTRAINT), and the first row plus payloads are
   still intact. SECURITY PIN: no path may destroy a row as an insert side
   effect.
5. `testBumpedRowSurfacesFirstInRecent` - two rows, bump the older; `recent()`
   returns it first (C's ordering).
6. `testEvictionPicksLeastRecentlySeenNotFirstCaptured` - three rows, capacity
   two, bump the first-captured; `enforceCapacity` evicts the least recently
   seen row, not the bumped one, and returns its id.
7. `testBumpRefreshesMaskColumnsFromCurrentStyle` and
   `testBumpUnderHideAllNullsStoredFragments` - the feature-17 R3.1 contract
   migrated from `ClipStoreMaskFragmentsTests`' `touchLastSeen` tests.
8. `testBumpOverwritesPerRowCustomTTL` - pins B's decided setExpiry-clobber
   semantic so a later change is deliberate.
9. `testLastSeenNeverPrecedesCaptured` - the C invariant across insert and
   bump.

Fingerprint framing (pure function, new `FingerprintV2Tests.swift` or a section
in `CaptureCoordinatorTests`):

10. `testFramingSeparatesPairBoundaries` - `{"ab","c"}` vs `{"a","bc"}` (same
    concatenated bytes) produce different inputs, hence different MACs.
    SECURITY PIN: the framing-collision defect itself.
11. `testFramingIncludesUTI` - identical payload bytes under different type
    lists differ.
12. `testFramingInputStartsWithV2DomainTag` - pins the amnesty mechanism bytes.
13. `testV1DigestNeverMatchesV2DigestForSameContent` - `crypto.mac(rawConcat)`
    vs the v2 digest of the same clip differ (the amnesty, unit level).

Coordinator-level (`FakeStore` / `FakePasteboard` / `FakeSearchIndex`):

14. `testRecopyOfSeededV1RowInsertsFreshRowAndLeavesOldUntouched` - seed a row
    whose `content_hash` is the v1 digest of content X, capture X: a fresh row
    is inserted, the old row untouched (amnesty, end to end).
15. `testExpiredTwinReplacementForwardsTwinIdToSearchIndex` - the
    `.inserted(purgedExpiredTwin:)` arm calls `remove([twinID])` before the new
    row's add. SECURITY PIN: a ghost is decrypted text lingering for a dead id.
16. `testBumpAddsNoIndexEntryAndLeavesNoGhost` - after a bump the index holds
    exactly the original id, no duplicate, no removal.
17. `testBumpPulsesOnCaptureAndLogsDuplicateSkip` - `.bumped` still fires
    `onCapture(committedType)` and records `.duplicate` (UX preservation).
18. `testInsertOrBumpThrowSurfacesStoreWriteFailedNotice` - a throwing store
    produces `onFailure(.storeWriteFailed)` and no `onCapture` (the loud-
    failure requirement of B step 6).

Known test churn the red step should expect: the `ClipStoring` conformances in
`CaptureCoordinatorTests.FakeStore` and `GatedRecentHashStore` (the gated-
`recentHash` F2b race harness loses its suspension point; its race re-expresses
as "fragments passed to `insertOrBump` reflect the style at call time"),
`ClassifierPIITests.FakeStore`, `ScreenshotWatcherTests.FakeStore`, the
`ScreenshotWatcherPauseTests` fake, and the `touchLastSeen` tests in
`ClipStoreMaskFragmentsTests` (migrate to item 7).

## F. Scope fences (what fix-16 does NOT do)

- No re-fingerprint or re-hash of stored rows, and no plaintext recompute,
  ever. Amnesty only.
- No row-data migration; the only migration is the v6 index add.
- UI change is limited to `HistoryRow.lastSeenAt` plus the three
  `RelativeAgeText` call sites. No new screens, no new strings, detail pane
  untouched.
- `deleteAll` / Clear History index wiring: stays a documented obligation for
  the future Clear History plan (findings.md).
- `attachOCRText`'s payload-level `OR REPLACE`: out of scope (D explains why it
  is not a ghost or a destroy hazard).
- The style-switch vs in-flight-write fragment race: pre-existing, covered by
  fix-26's launch reconcile; untouched.
- fix-14 residuals (case-sensitive deny matching, no-declared-source
  attribution) and fix-22 items: untouched.
- The `content_hash` column itself is still cleartext metadata at rest; closing
  that is feature-10 (SQLCipher), not this fix.

## Security analysis

- The §6 violation here is data loss: a pinned secret silently unpinned (and
  re-TTL'd to 60s) by an ordinary re-copy. B makes that structurally
  impossible: no code path deletes a row as a side effect of insert, and the
  only twin deletion is the expired-unpinned purge that TTL policy already
  mandates.
- The fingerprint stays a keyed HMAC under the unchanged HKDF subkey: the store
  still cannot be used to confirm guessed clipboard values, and v2 adds no new
  plaintext at rest (the tag and lengths exist only inside the MAC input).
- The conflict path fails loud through the existing error-type-only log and the
  non-suppressible notice; no GRDB message (which can embed payload bytes) is
  ever logged.
- The expired-twin purge forwards its id to the in-memory index in a
  non-throwing call ordered before any new add, so no decrypted text outlives
  its row.

## Done when

- Re-copying any live row bumps it: pin, UUID, payload ciphertext intact, TTL
  refreshed from the current category, row first in `recent()`.
- Re-copying an expired unpinned row stores a fresh row and purges the twin,
  with the twin id forwarded to the search index.
- No path deletes a row as a side effect of insert; a UNIQUE conflict throws
  and surfaces as `.storeWriteFailed`.
- Eviction orders by `last_seen_at`; a freshly bumped row is never evicted as
  oldest.
- All of E green; `swift build` + `swift test` green.

---
*Generated: 2026-07-23 00:00:00*
*Based: docs/plan/fix-16-dedupe-bump-correctness.md; code at HEAD on dev: Sources/CopyNestCore/Storage/ClipStore.swift, Sources/CopyNestCore/Capture/CaptureCoordinator.swift, Sources/CopyNestCore/Security/CryptoBox.swift, Sources/CopyNestCore/Storage/SearchIndex.swift, Sources/CopyNestCore/Storage/HistoryQuery.swift, Sources/CopyNestApp/AppDelegate.swift (delete/moveToSecure/purge paths), Sources/CopyNestUI/Panel/HistoryRowView.swift + QuickStripView.swift + DetailPaneView.swift (age display); docs/plan/PROGRESS.md rows 43-46; format model: docs/plan/feature-10-sqlcipher-detailed.md*
*Prompt: Detail fix-16 (dedupe correctness) for the plan loop: concretize the light plan's three steps - framed v2 fingerprint with exact byte layout and versioning/amnesty, the one-transaction insertOrBump replacing recentHash/touchLastSeen/OR REPLACE with live-bump / expired-purge-insert / loud-conflict arms, the recency-sort decision (captured_at vs last_seen_at) including eviction and UI age, the search-index ghost audit, the test-first list with security pins, and scope fences.*
