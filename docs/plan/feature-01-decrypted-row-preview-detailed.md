# Feature 01 · Decrypted row preview — detailed implementation plan

**Track:** Feature  **Order:** 1  **Status:** Done (2026-06-09; see the light plan + PROGRESS.md)  **Depends on:** none
**Companion to:** `docs/plan/feature-01-decrypted-row-preview.md` (scope + done-criteria)

This is the implementation-ready plan. It names the exact files, functions,
SQL, AAD bytes, and the skip-preview predicate so the build can happen with no
guesswork. Everything stays in `CopyNestCore`; no UI imports leak in.

## Overview

`HistoryQuery.recent(...)` builds each `HistoryRow` with `preview: ""` (see
`Sources/CopyNestCore/Storage/HistoryQuery.swift:78`, the `TODO(v0.2)`). The
panel therefore renders metadata only and the view-model's substring search over
`row.preview` (`HistoryPanelViewModel.refilter`,
`Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift:74-77`) has nothing to
match. This feature decrypts a short, single-line, ~140-char text snippet per
row **in memory at fetch time** and never persists it in cleartext.

The change is contained almost entirely in `HistoryQuery.recent`. We add one
extra SQL read against the `payloads` table for the plain-text UTI, reconstruct
the per-payload AAD exactly as `ClipStore.insert` sealed it, call
`CryptoBox.open`, normalize+truncate the result, and pass it into the existing
`HistoryRow.preview` field. Credential/redacted rows skip decryption entirely and
keep `preview: ""` so `HistoryRowView` continues to render `▓▓▓`.

Two load-bearing facts from the code that shape the design:

1. **Credential rows DO have a decryptable text payload.** In
   `CaptureCoordinator.handle`
   (`Sources/CopyNestCore/Capture/CaptureCoordinator.swift:109-126`), the
   payload-sealing loop runs for every accepted item regardless of rule.
   A credential (classifier `.shortTTL`, e.g. a `ghp_…` token) is stored inline
   and encrypted, with `primaryType` forced to `.credential`
   (`CaptureCoordinator.swift:159`) but `redacted` left `false`. So a credential
   row's ciphertext is fully openable. The **only** thing keeping its plaintext
   off-screen is that we must decide "skip preview" *before* we decrypt. This is
   the central security invariant of the feature.

2. **`redacted` is effectively always `false` from the live pipeline today.**
   `redacted` is set only when `outcome.rule == .storeMasked`
   (`CaptureCoordinator.swift:165`), and `Classifier.classify`
   (`Sources/CopyNestCore/Classifier/Classifier.swift`) never returns
   `.storeMasked` — it returns `.drop`, `.shortTTL`, or `.tag`. We still honor
   `redacted` in the predicate (the column exists, `HistoryRowView` already masks
   on it, and a future `.storeMasked` policy or a synced/imported row could set
   it), but it cannot be the *primary* credential signal. `primaryType` and the
   labels carry that.

## Exact change sites

### 1. `Sources/CopyNestCore/Storage/HistoryQuery.swift` — `HistoryQuery.recent`

This is the core change site. Today the closure passed to `dbQueue.read` fetches
only `items` columns and hard-codes `preview: ""`. After this change it also
resolves a preview per row.

Concretely:

- **Add a named constant for the preview UTI and budget** at file scope (or as
  `private static` on `HistoryQuery`):

  ```swift
  // Preview is built from the plain-text payload only; never from rtf/html/image/file UTIs.
  private static let previewUTI = PasteboardUTI.utf8PlainText   // "public.utf8-plain-text"
  private static let previewCharBudget = 140
  ```

  `PasteboardUTI.utf8PlainText` is defined in
  `Sources/CopyNestCore/Models/PasteboardMarkers.swift:25` as
  `"public.utf8-plain-text"`. This is the exact UTI `CaptureCoordinator` reads
  text under (`CaptureCoordinator.handle`,
  `Sources/CopyNestCore/Capture/CaptureCoordinator.swift:97`:
  `snapshot.string(forType: PasteboardUTI.utf8PlainText)`), and a normal text
  copy is stored as a `payloads` row whose `uti` column equals this string.
  Selecting on it guarantees we read the right payload and never an image/file
  blob row.

- **Inside the existing `rows.compactMap { ... }`**, after `redacted` is read but
  before constructing `HistoryRow`, compute the preview:

  ```swift
  let primaryType = PrimaryType(rawValue: row["primary_type"]) ?? .other
  let redacted: Bool = row["redacted"]
  let labels = Set(decodedLabels)   // existing labels decode, hoisted above

  let preview = Self.previewText(
      db: db,
      itemID: id,
      primaryType: primaryType,
      redacted: redacted,
      labels: labels,
      crypto: crypto
  )
  ```

  Then pass `preview: preview` instead of `preview: ""`, and reuse the
  already-computed `primaryType` / `redacted` / `labels` locals in the
  `HistoryRow(...)` initializer (avoids reading the same columns twice).

  Note `crypto` is already a stored property on the actor
  (`HistoryQuery.crypto`, `HistoryQuery.swift:25`) and is passed into the
  `init` (`HistoryQuery.swift:27-30`); it is wired from `AppDelegate.openPanel`
  with the same `CryptoBox` the store sealed with
  (`Sources/CopyNestApp/AppDelegate.swift:121`,
  `HistoryQuery(dbQueue: dbQueue, crypto: crypto)`), and `dbQueue` is the store's
  own configured queue (`AppDelegate.swift:63`). So decryption uses the correct
  key with no extra plumbing.

- **The `db.read` closure is synchronous and runs on GRDB's reader.** All the new
  work (the SELECT, `CryptoBox.open`, string normalization) is synchronous and
  fine to run there. `CryptoBox` is a `struct` value type (`CryptoBoxing:
  Sendable`), so capturing it in the closure is safe under Swift 6 strict
  concurrency.

### 2. New private helper `HistoryQuery.previewText(...)`

A `private static` (or instance) function on `HistoryQuery`, in the same file. It
owns the skip decision, the payload fetch, the decrypt, and the normalization, so
`recent` stays readable. Signature:

```swift
private static func previewText(
    db: Database,
    itemID: UUID,
    primaryType: PrimaryType,
    redacted: Bool,
    labels: Set<ClassifierLabel>,
    crypto: CryptoBox
) -> String
```

Body, in order:

1. **Skip gate (mask-by-default).** If the row is a secret, return `""`
   immediately — no SELECT, no decrypt. Predicate spelled out in the
   "Skip-preview predicate" section below.

2. **Fetch the text payload row.** One scalar-ish read for exactly the plain-text
   payload of this item:

   ```sql
   SELECT ciphertext, nonce, tag
     FROM payloads
    WHERE item_id = ? AND uti = ?
    LIMIT 1
   ```
   arguments: `[itemID.uuidString, previewUTI]`.

   Use `try? Row.fetchOne(db, sql: ..., arguments: ...)`. The `try?` means a
   read error degrades to `nil` → `""` rather than throwing out of the whole
   fetch.

   - If there is no such row (`nil`), return `""` (item has no plain-text
     payload, e.g. an image- or file-only clip).
   - Read the three columns as **optionals**, matching the repo's nullable-column
     idiom (`HistoryQuery.swift:72` uses `(row["expires_at"] as Double?)`):
     ```swift
     guard
         let ciphertext = payloadRow["ciphertext"] as Data?,
         let nonce = payloadRow["nonce"] as Data?,
         let tag = payloadRow["tag"] as Data?
     else { return "" }
     ```
     For a `.blob` payload these three are `NULL`
     (`ClipStore.insert` `.blob` branch,
     `Sources/CopyNestCore/Storage/ClipStore.swift:110-123`, inserts
     `ciphertext NULL, nonce NULL, tag NULL`), so the guard fails → `""`. We never
     touch `blob_path` and never read external blob bytes. (Today
     `CaptureCoordinator` emits only `.inline` refs, so a text payload always has
     the three blob columns populated; the guard is the correct defensive
     behavior regardless.)

3. **Reconstruct AAD exactly and decrypt.** The seal-time AAD is fixed by
   `ClipStore.insert` `.inline` branch
   (`Sources/CopyNestCore/Storage/ClipStore.swift:97`):
   ```swift
   let aad = Data(item.id.uuidString.utf8) + Data(ref.uti.utf8)
   ```
   Reconstruct the identical bytes here:
   ```swift
   let aad = Data(itemID.uuidString.utf8) + Data(Self.previewUTI.utf8)
   ```
   `itemID.uuidString` round-trips through the DB unchanged (it was written as
   `item.id.uuidString` at `ClipStore.swift:77` and re-parsed via
   `UUID(uuidString:)` at `HistoryQuery.swift:63`, which preserves the canonical
   uppercase form), and `previewUTI` is byte-for-byte the `ref.uti` that was
   sealed (`"public.utf8-plain-text"`). AAD must match exactly or
   `AES.GCM.open` throws (proven by `CryptoBoxTests.testWrongAADFailsOpen`,
   `Tests/CopyNestCoreTests/CryptoBoxTests.swift:21`).

   Then:
   ```swift
   let sealed = SealedPayload(ciphertext: ciphertext, nonce: nonce, tag: tag, keyID: crypto.keyID)
   guard let plaintext = try? crypto.open(sealed, aad: aad),
         let text = String(data: plaintext, encoding: .utf8)
   else { return "" }
   ```
   `SealedPayload(ciphertext:nonce:tag:keyID:)` is the public memberwise init
   (`Sources/CopyNestCore/Security/CryptoBox.swift` via `SealedPayload` in
   `CaptureCoordinator.swift:31-43`). `open(_:aad:)` is
   `CryptoBox.open` (`CryptoBox.swift:41-45`). `keyID` on the `SealedPayload` is
   not consulted by `open` (it authenticates via the box's key + AAD), so passing
   `crypto.keyID` is harmless and correct.

   The `try?` on `open` satisfies hard-requirement #5: a decrypt failure
   (tampered ciphertext, wrong key after a future key rotation, AAD mismatch)
   degrades to `""` and never crashes the fetch.

4. **Normalize to a single line and truncate.** Collapse all whitespace runs
   (spaces, tabs, newlines) to single spaces, trim ends, then cap to the
   character budget:
   ```swift
   let collapsed = text
       .components(separatedBy: .whitespacesAndNewlines)
       .filter { !$0.isEmpty }
       .joined(separator: " ")
   guard !collapsed.isEmpty else { return "" }   // whitespace-only payload
   return collapsed.count > Self.previewCharBudget
       ? String(collapsed.prefix(Self.previewCharBudget))
       : collapsed
   ```
   `prefix` is grapheme-cluster safe (operates on `Character`s), so the cap never
   splits an emoji or combining sequence. Using `.whitespacesAndNewlines` for the
   split guarantees the snippet is single-line, which is what `HistoryRowView`'s
   2-line `Text` wants (`Sources/CopyNestUI/Panel/HistoryRowView.swift:56-59`).

No new column, no new table, no logging of `text`/`plaintext`/`collapsed`
anywhere. The decrypted string lives only as a `HistoryRow.preview` value held by
the in-memory `[HistoryRow]` the actor returns.

### 3. Update the stale comments in `HistoryQuery.recent`

- Replace the `TODO(v0.2): populate by decrypting…` block at
  `HistoryQuery.swift:76-78` — it's now done.
- The v0.1 search comment at `HistoryQuery.swift:46-48` ("Full-text search
  against decrypted previews is tracked in HistoryRow.preview TODO below") still
  describes FTS5, which is feature-03, not this one. Trim it to drop the dangling
  "TODO below" reference but keep the note that SQL-level search is still
  metadata-only (the in-memory substring match over `preview` in the view-model
  is the only content search this feature enables). Do not expand SQL search
  here; that's `docs/plan/feature-03-fts5-search.md`.

Keep comments to the "why" only, per `CLAUDE.md §7`: one line on *why* the skip
gate runs before decrypt (so secrets never decrypt), one on *why* AAD is rebuilt
from id+UTI (must match seal time or `open` throws). No narration of the SQL.

### 4. No UI changes required

`HistoryRowView.content`
(`Sources/CopyNestUI/Panel/HistoryRowView.swift:50-61`) already does the right
thing: it renders `▓` when `isMasked || row.redacted`, otherwise shows
`row.preview` (falling back to `"(empty)"` when the preview is blank). Because
credential rows return `""` from the helper AND carry `primaryType ==
.credential`, they render with the red `lock.fill` icon and an `(empty)` body
rather than leaking content. The mask glyph count uses `row.preview.count`
(`HistoryRowView.swift:52`); with `preview == ""` it falls back to the `max(8,…)`
floor, so the bar still draws. No view edit is needed for correctness. (A future
polish could mask credential previews with a fixed-width bar, but that's out of
scope and not a security gap — `""` leaks nothing.)

`HistoryPanelViewModel.refilter`
(`Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift:67-86`) already filters on
`row.preview.lowercased().contains(needle)`; once previews are populated, search
starts matching content for non-credential rows automatically. No view-model edit
needed.

## Decrypt approach (summary of the join/AAD strategy)

- **Strategy:** keep the existing single `items` SELECT in `recent`, and issue
  **one targeted follow-up SELECT per non-skipped row** against `payloads`
  filtered by `(item_id, uti = 'public.utf8-plain-text')`. A correlated subquery
  or `LEFT JOIN payloads … AND uti = ?` in the main statement is a valid
  alternative, but the per-row read is simpler, keeps the skip gate in Swift
  (where the predicate lives), and avoids decrypting rows we filter out. With the
  panel's `limit: 500` (`HistoryPanelViewModel.reload`,
  `HistoryPanelViewModel.swift:59`) and the `(item_id, uti)` primary key on
  `payloads` (`ClipStore.swift:56`, `t.primaryKey(["item_id", "uti"])`), each
  lookup is an index hit; 500 point lookups + GCM opens on a background actor are
  cheap. If profiling ever shows this hot, switch to the `LEFT JOIN` form — the
  decrypt/normalize logic is unchanged.
- **AAD:** `Data(itemID.uuidString.utf8) + Data("public.utf8-plain-text".utf8)`,
  reconstructed to byte-match `ClipStore.insert` (`ClipStore.swift:97`).
- **Truncation/normalization:** whitespace-collapsed, single line, `prefix(140)`
  graphemes, blank → `""`.

## Skip-preview predicate (exact rule, justified)

Return `""` (skip decrypt entirely) when **any** of these holds:

```swift
private static func shouldMaskPreview(
    primaryType: PrimaryType,
    redacted: Bool,
    labels: Set<ClassifierLabel>
) -> Bool {
    if primaryType == .credential { return true }      // live secret signal
    if redacted { return true }                        // storeMasked / future / synced
    if labels.contains(where: { $0.isCredentialShape }) { return true } // belt-and-braces
    return false
}
```

Justification against the security spec (`CLAUDE.md §6`, hard-requirement #2):

- **`primaryType == .credential`** is the authoritative live signal. It is set in
  `CaptureCoordinator.handle` (`CaptureCoordinator.swift:159`) whenever any
  classifier label `isCredentialShape`, covering API keys, JWTs, AWS keys, GCP
  service accounts, SSH private blocks, credit cards, GitHub PATs, Slack tokens,
  `.env` lines, bearer tokens, and high-entropy secrets
  (`ClassifierLabel.isCredentialShape`,
  `Sources/CopyNestCore/Models/ClassifierLabel.swift:29-38`). These are exactly
  the rows whose plaintext must never reach the panel. The
  `CategoryFilter.credential` "Secrets" filter
  (`HistoryPanelViewModel.swift:104-113`) maps to this same `PrimaryType`.

- **`redacted`** covers any `.storeMasked` item
  (`CaptureCoordinator.swift:165`). It is dormant in the current classifier but
  must be honored: `HistoryRowView` already masks on it
  (`HistoryRowView.swift:51`), and a synced or future-policy row could set it.
  Honoring it keeps the data path and the render path consistent.

- **`labels.contains(where: \.isCredentialShape)`** is defense in depth. If a
  future code path ever stored a credential-shaped clip without promoting
  `primaryType` to `.credential` (e.g. a refactor regression, or a synced row
  from another device with a different `primaryType` mapping), the label check
  still masks it. The labels are already round-tripped from `labels_json`
  (`HistoryQuery.swift:64-65`, `ClipStore.insert` `labelsJSON`,
  `ClipStore.swift:66-68`), so this costs nothing.

"When in doubt, mask" (hard-requirement #2): the predicate is intentionally
broad and is the very first thing the helper does, so no secret-shaped row is
ever decrypted for preview. PII labels that are **not** credential-shaped
(`personName`, `postalAddress`, `phoneNumber`, `email`, `iban`, `ssn` —
`ClassifierLabel.isCredentialShape` returns `false` for these,
`ClassifierLabel.swift:35-37`) are deliberately **not** masked here: they are
stored as ordinary `.tag` items with their real `primaryType` (text/other) and
are meant to be searchable/visible per design §6.3 ("not auto-redacted but
tagged"). Masking them would contradict the classifier's own rule. The one that
might surprise a reviewer is `ssn`/`iban`: they are `Tag`/visible by the
classifier's current policy, so previewing them is consistent with how they're
stored; tightening that is a classifier-policy change, not a preview change, and
belongs in feature-08 (NaturalLanguage PII), not here.

## Edge cases

| Case | Source in code | Behavior |
|---|---|---|
| Credential row (`.credential`) | `CaptureCoordinator.swift:159` | Skip gate → `""`; never decrypted. `HistoryRowView` shows lock icon + `(empty)`. |
| `redacted == true` row | `CaptureCoordinator.swift:165` | Skip gate → `""`; `HistoryRowView` renders `▓▓▓`. |
| Credential-shaped label, non-credential primary | `ClassifierLabel.isCredentialShape` | Skip gate → `""` (belt-and-braces). |
| No plain-text payload (image/file/color-only clip) | `payloads` has no `uti = 'public.utf8-plain-text'` row | `Row.fetchOne` → `nil` → `""`. `HistoryRowView` shows `(empty)`; image rows already lean on the type icon. |
| `.blob` payload ref | `ClipStore.swift:110-123` inserts `ciphertext/nonce/tag = NULL` | optional-column guard fails → `""`. External blob bytes are never read. |
| Decrypt failure (bad key / tamper / AAD mismatch) | `CryptoBox.open` throws (`CryptoBox.swift:41-45`) | `try?` → `nil` → `""`. Fetch continues; no crash (hard-req #5). |
| Empty / whitespace-only plaintext | normalization step | collapsed string empty → `""`. `HistoryRowView` shows `(empty)`. |
| Multi-UTI item (text + rtf + html) | `CaptureCoordinator.handle` loop stores one `payloads` row per UTI (`CaptureCoordinator.swift:109-126`) | SELECT pins `uti = 'public.utf8-plain-text'`, so only the plain-text payload is opened; rtf/html are ignored. |
| Snippet longer than budget | normalization step | `prefix(140)` graphemes, no mid-grapheme split. |
| Corrupt `id` (won't parse) | existing guard `HistoryQuery.swift:63` | Row already skipped before preview logic runs; unchanged. |
| Item with text payload but classifier gave it short TTL and it's expired-but-not-purged | `purgeExpired` is lazy (`ClipStore.swift:159`) | Such a row, if surfaced, is by definition `.credential`/secret-shaped (short-TTL path), so the skip gate masks it anyway. |

## Test plan

All tests are **XCTest** (the suite has no Swift Testing usage; matches
`Tests/CopyNestCoreTests/CryptoBoxTests.swift`, `ClassifierTests.swift`,
`CaptureCoordinatorTests.swift`). New file:
`Tests/CopyNestCoreTests/HistoryQueryPreviewTests.swift`, with the standard GPL
header (copy from `CryptoBoxTests.swift:1-4`).

**Harness.** There is no existing `HistoryQuery`/`ClipStore` integration test, so
establish a small in-memory one (the rest of the suite uses fakes, but preview
correctness needs the real seal→store→open round-trip):

- Build a real `ClipStore` over an in-memory DB. GRDB supports
  `DatabaseQueue()` (no path) for an in-memory database, but `ClipStore.init`
  takes a `databasePath` (`ClipStore.swift:15`). Use a unique temp-file path
  per test under `NSTemporaryDirectory()` (e.g.
  `…/copynest-test-\(UUID()).sqlite`) and delete it in `tearDown`; or pass
  `":memory:"` as the path, which GRDB treats as an in-memory DB and which
  `DatabaseQueue(path:)` accepts. Prefer `":memory:"` for speed and zero disk
  residue (no plaintext ever hits disk in the test).
- One `CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())` shared
  between the `ClipStore` and the `HistoryQuery`, mirroring how `AppDelegate`
  wires them (`AppDelegate.swift:53,59,121`). Reusing the same `CryptoBox` is
  what makes `open` succeed.
- Insert `ClipItem`s via `store.insert(...)` using `ContentRef(uti:
  PasteboardUTI.utf8PlainText, storage: .inline(Data(text.utf8)), byteSize:)`
  and an `EncryptionMetadata(keyID: crypto.keyID)`, then read back via
  `HistoryQuery(dbQueue: store.dbQueue, crypto: crypto).recent(...)`.
- A helper `makeItem(text:primaryType:redacted:labels:)` keeps the tests terse,
  in the spirit of the fakes in `CaptureCoordinatorTests.swift:94-121`.

| # | Test | Security intent | Assertion |
|---|---|---|---|
| 1 | `testPlainTextRowYieldsRealSnippet` | The happy path actually decrypts and shows content (the whole point of the feature). | Insert text "hello world"; `recent()[0].preview == "hello world"`. |
| 2 | `testCredentialRowYieldsEmptyPreview` | **Secrets never decrypt.** A `.credential` row must not expose plaintext. | Insert item with `primaryType: .credential` (or a `ghp_…` body run through the real `CaptureCoordinator` so the pipeline sets `.credential`); assert `recent()[0].preview.isEmpty` even though the payload decrypts fine when opened directly. |
| 3 | `testRedactedRowYieldsEmptyPreview` | `redacted` flag is honored independently of `primaryType`. | Insert text item with `redacted: true`, `primaryType: .text`; assert `preview.isEmpty`. |
| 4 | `testCredentialShapedLabelMasksEvenIfPrimaryNotCredential` | Belt-and-braces label gate catches a mis-promoted secret. | Insert `primaryType: .text` but `labels: [.githubPAT]`; assert `preview.isEmpty`. |
| 5 | `testSnippetIsCappedAtBudget` | Bounded disclosure; no full-document leak into the row. | Insert 1000-char text; assert `preview.count == 140`. |
| 6 | `testSnippetCollapsesWhitespaceToSingleLine` | Snippet renders on one line; newlines/tabs don't leak structure or break layout. | Insert "line1\n\n  line2\ttab"; assert `preview == "line1 line2 tab"` and contains no `\n`. |
| 7 | `testDecryptFailureYieldsEmptyNotCrash` | **Graceful degradation (hard-req #5).** Corrupt ciphertext must not throw out of `recent`. | After insert, mutate the `payloads.ciphertext` (or `tag`) blob to garbage via `dbQueue.write`; assert `recent()` returns without throwing and that row's `preview.isEmpty`. |
| 8 | `testNoPlainTextPayloadYieldsEmpty` | Image/file-only clip has no text to preview. | Insert an item whose only `ContentRef` uses `uti: PasteboardUTI.png`, `primaryType: .image`; assert `preview.isEmpty` and the row still returns. |
| 9 | `testWhitespaceOnlyPayloadYieldsEmpty` | Whitespace-only content normalizes to empty, no stray blank preview. | Insert "   \n\t  "; assert `preview.isEmpty`. |
| 10 | `testNonCredentialPiiIsPreviewed` (optional but recommended) | Confirms the predicate is not over-broad: tagged PII stays visible per design §6.3. | Insert `primaryType: .text`, `labels: [.email]`, text "user@example.com"; assert `preview == "user@example.com"`. |
| 11 | `testMultiUtiItemPreviewsOnlyPlainText` (optional) | Preview reads the text payload, not rtf/html, on a multi-UTI clip. | Insert item with both `public.utf8-plain-text` ("plain") and `public.rtf` ("rtf-bytes") refs; assert `preview == "plain"`. |

Tests 2, 3, 4, 5, 7 are the required set from the plan brief (credential/redacted
→ empty, real snippet, length cap, decrypt-failure → empty not crash); 1, 6, 8,
9 round out the behavioral contract; 10, 11 guard against over/under-masking.

Run with `swift test` (per `CLAUDE.md §7`). No UI/XCUITest needed — the entire
change is in `CopyNestCore` and is verifiable headless.

## Done-criteria checklist (mirrors `feature-01-decrypted-row-preview.md`)

- [ ] **Text/link/code rows show a real snippet.** `HistoryQuery.recent`
      populates `HistoryRow.preview` from the decrypted `public.utf8-plain-text`
      payload for non-secret rows (tests 1, 10, 11).
- [ ] **Credential rows stay masked.** Skip-preview predicate returns `""` for
      `primaryType == .credential`, `redacted`, or any credential-shaped label,
      before any decrypt (tests 2, 3, 4).
- [ ] **Preview kept in memory only; never persisted in cleartext.** No new
      column/table; decrypted string exists only on the returned `HistoryRow`
      values; no logging of content (code review + grep for the plaintext locals).
- [ ] **Empty-string placeholder dropped.** The `preview: ""` hard-code and its
      `TODO(v0.2)` comment at `HistoryQuery.swift:76-78` are removed; rows render
      real content via the existing `HistoryRowView` / `HistoryPanelViewModel`
      paths.
- [ ] **Search (F3) and the preview pane (U5) have content.**
      `HistoryPanelViewModel.refilter`'s `row.preview` substring match now hits
      real text (no view-model change required; verified by the preview being
      non-empty for text rows).
- [ ] **AAD reconstructed exactly** as `Data(id.uuidString.utf8) +
      Data("public.utf8-plain-text".utf8)`; decrypt failures degrade to `""`
      (tests 5–9 prove cap, normalization, and no-crash).
- [ ] **All in `CopyNestCore`, no UI imports**; `swift build` and `swift test`
      green.

---
*Generated: 2026-06-09*
*Based: docs/plan/feature-01-decrypted-row-preview.md, docs/feature-implementation.md §6, docs/design.md §5.3/§6.2/§6.3, CLAUDE.md §6-§7, Sources/CopyNestCore/{Storage/HistoryQuery.swift,Storage/ClipStore.swift,Security/CryptoBox.swift,Capture/CaptureCoordinator.swift,Models/{ClipItem.swift,ClassifierLabel.swift,PasteboardMarkers.swift},Classifier/Classifier.swift}, Sources/CopyNestUI/Panel/{HistoryRowView.swift,HistoryPanelViewModel.swift}, Sources/CopyNestApp/AppDelegate.swift, Tests/CopyNestCoreTests/**
*Prompt: Write a concrete, implementation-ready plan for feature-01 "Decrypted row preview": exact change sites, decrypt/AAD/snippet strategy, skip-preview predicate, edge cases, and a security-focused test plan.*
