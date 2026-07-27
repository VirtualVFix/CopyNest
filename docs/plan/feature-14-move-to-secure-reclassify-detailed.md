# Feature 14 · Move to Secure (reclassify a clip as a secret): detailed implementation plan

**Track:** Feature  **Order:** 14  **Status:** Done (2026-06-28)  **Depends on:** none (relates feature-08 classifier)
**Downstream:** ui-17 (inline shield + ⌘. menu item + Secrets-filter follow) consumes the `moveToSecure(rowID:)` intent this plan adds
**Companion to:** `docs/plan/feature-14-move-to-secure-reclassify.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (`bfa5a5e`, suite **710**). One sentence frames the
design: **a stored clip is escalated to the Secrets category in place by one atomic metadata UPDATE
(`primary_type` to `credential`, plus a recomputed `expires_at` for unpinned rows), which leaves the
ciphertext, nonce, tag, `content_hash` HMAC, and `key_id` byte-identical, drops the row from the
in-memory search index, and re-masks it through every existing read gate that already keys off
`primary_type == .credential`.** It only ever escalates (text to secret), never the reverse, and logs
one metadata-only `security` line.

## Scope boundary (read this before touching a file)

feature-14 is **the store mutation + the view-model intent + the app wiring + the one log line**. It
stops short of the surfaces that call the intent.

- **feature-14 (this plan) owns:** the new `ClipStore.reclassifyAsCredential(id:credentialExpiresAt:)`
  store method, the `HistoryPanelViewModel.moveToSecure(rowID:)` intent + the `onMoveToSecure` closure
  (the `onPin`/`onDelete` pattern), the `AppDelegate.moveToSecure(rowID:)` wiring (store write, TTL
  recompute from settings, search-index drop, panel reload), and the single metadata-only
  `Reclassified a clip to Secret` `AppLog` line.
- **ui-17 owns:** the inline shield button in `HistoryRowView`, un-hiding the `RowMenuModel`
  "Move to Secure" entry + its `RowMenuAction` case in `performMenuAction`, and the
  Secrets-filter-follow (`activeFilter = .credential` so the just-hidden row stays on screen). ui-17
  calls `viewModel.moveToSecure(rowID:)`; it adds no store or crypto path.

When in doubt whether a change belongs here, ask: "does a Core/VM unit test prove it without a live
view or a rendered button?" If no, it is probably ui-17.

## Overview: what exists at HEAD (and where the light plan is now stale)

Reading the shipped code corrects a few of the light plan's assumptions. Stated up front so the
implementer does not rebuild what is already there:

| Light plan assumed | Shipped reality at HEAD | Consequence for feature-14 |
|---|---|---|
| feature-16 is a future dependency for the log line | feature-16 is **done**: `AppLogging`/`AppLog`, `LogMessage`, the `app_log` v3 table, and `appLog` injected into the VM + AppDelegate all ship | feature-14 **emits** the line through the existing `appLog`; it adds no logging plumbing |
| Add `ClipStore.setPrimaryType(_:id:)` (one column) + reuse `setExpiry` (two writes) | `setPinned`/`setExpiry` exist as single-column UPDATEs, but they are two separate transactions | feature-14 adds ONE atomic method so the mask flip and the TTL recompute land in a single transaction (see §2 for why) |
| The reclassified row "comes back with an empty preview" | `HistoryQuery.recent`/`fullPreview`/`imagePayload` all build the preview through `shouldMaskPreview`, whose first clause is `primaryType == .credential` | the empty preview + the full mask are **automatic after a reload**; the reload is the load-bearing step (the in-memory `HistoryRow.preview` still holds the old snippet until then) |
| (not mentioned) | the row was added to the in-memory search index as text at capture | feature-14 **must** drop the now-secret row from the search index, or its plaintext stays searchable this session (a confirmation-oracle leak). New requirement, see §3 |
| `ClipStore.setPrimaryType` re-files the row | the seal AAD is `id.uuidString + uti` (`ClipStore.insert`, `HistoryQuery.decryptPayloadData`); `content_hash` is the HMAC over payload bytes; `key_id` is the master key id | changing `primary_type` touches **no** crypto input: no re-seal, no re-fingerprint (see §2) |

Two facts the light plan got right and feature-14 keeps: the operation is one-way (escalate only,
never un-mark), and it logs no content.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Storage/ClipStore.swift` | Add `reclassifyAsCredential(id:credentialExpiresAt:) async throws -> Bool`: one write transaction, the one-way guard, the `primary_type` UPDATE, and the unpinned-only `expires_at` recompute. Not on `ClipStoring` (that protocol is the capture seam, same call CLAUDE.md made for `setExpiry`/`setPinned`). |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | Add the `onMoveToSecure: (UUID) -> Void` closure (defaulted no-op) + the `moveToSecure(rowID:)` intent that guards and forwards. No new mask path. |
| `Sources/CopyNestApp/AppDelegate.swift` | Wire `onMoveToSecure:` in `buildPanelIfNeeded`; add `private func moveToSecure(rowID:)` that computes the credential TTL from `settings`, calls the store, drops the id from the search index, emits the one `security` line, and refreshes the panel. |
| `Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift` **(new)** | The store-level cases (§7). Rides `ClipStoreTestCase` (real in-memory `ClipStore` + `HistoryQuery` + one shared `CryptoBox`). |
| `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` | The VM intent + the store-backed security integration cases (§7). |

`CryptoBox`, `PasteCoordinator`, `RowMenuModel`, `HistoryRowView`, `HistoryQuery`, and the classifier
are **untouched**: the security properties fall out of the existing `primary_type`-keyed gates, and
the menu/inline surfaces are ui-17.

## 1. Current state + the seam ui-17 calls

Today there is no reclassify path. `RowMenuModel.sections` documents "secure store" among the menu
entries that "are not modeled at all: hidden, not disabled" (`RowMenuModel.swift:73`), and `ClipStore`
has only `setPinned` / `setExpiry` as metadata UPDATEs. The mask is already authoritative on category:
`HistoryQuery.shouldMaskPreview` returns true when `primaryType == .credential`
(`HistoryQuery.swift:450`), and the UI's `isSecretShaped` / `maskedDisplay` derive from that one gate.

**The seam ui-17 calls is `HistoryPanelViewModel.moveToSecure(rowID:)`.** It mirrors `togglePin` /
`delete` / `setTTL`: the VM holds no store or crypto reference, so it forwards the id to an
`onMoveToSecure` closure that the app fills in. The app owns the store write, the clock for the TTL
recompute, the search-index drop, the log line, and the reload, exactly as it owns `onPin` /
`onSetTTL`. Keeping the VM a thin forwarder is what lets ui-17's inline button and ⌘. menu item both
call one method without either touching Core.

## 2. The reclassify store operation

### What changes, and what does not

The operation is one atomic write transaction on the `items` row:

| Column | Before | After | Why |
|---|---|---|---|
| `primary_type` | `text` / `link` / `code` / `other` / ... | `credential` | the authoritative secret signal `shouldMaskPreview` reads first |
| `expires_at` | the original category TTL (or NULL / a per-row TTL) | the credential category TTL counted from now, **for unpinned rows only** | a freshly-secured clip must not outlive credential retention |
| `ciphertext`, `nonce`, `tag` (payloads) | sealed bytes | **unchanged, byte-identical** | reclassify is not re-encryption |
| `content_hash` (HMAC) | keyed dedupe fingerprint | **unchanged** | the fingerprint is over payload bytes, not the category (§4) |
| `key_id` | master key id | **unchanged** | the same key sealed the payload |
| `labels_json`, `redacted`, `byte_size`, `captured_at`, `source_*` | as captured | **unchanged** | the user override is recorded as the category, not by fabricating a classifier label |

**No re-seal, confirmed.** The seal AAD is `Data(id.uuidString.utf8) + Data(uti.utf8)` on both the
write (`ClipStore.insert`, the `.inline` branch) and the read (`HistoryQuery.decryptPayloadData`,
`pasteRequest`). It does not include `primary_type`, the category, or any TTL. `content_hash` is
`crypto.mac(hashInput)` over the concatenated payload bytes (`CaptureCoordinator.handle`), again
category-free. So changing `primary_type` (and `expires_at`, a plain metadata column) leaves every
crypto input untouched: the payload still decrypts with the same AAD, and the dedupe fingerprint is
unchanged. A store test pins this byte-for-byte (§7, test 2).

### Direction: one-way only (escalate, never un-mark)

Recommended and chosen: **one-way.** The method only moves a row to `.credential`; it refuses an
already-`.credential` row. Reversibility (secret back to normal) would re-expose content the user
deliberately concealed, a downgrade of protection that runs against the concealed-by-default rule
(CLAUDE.md §6). It also reopens the row to the search index and to plaintext previews. The design doc
already commits to this: "It only ever escalates protection (text to secret) ... Un-marking is a
deliberate follow-up, not in v1" (`docs/design.md` §6.3). The one-way guard lives in **both** the VM
(so the surfaces can hide the action on a secret row) and the store (the authority, so a raced
double-invoke or a future caller cannot reset a secret's TTL or downgrade it).

### The single atomic method (vs the light plan's two writes)

The light plan proposed `setPrimaryType` + a separate `setExpiry`. That is two transactions, and the
window between them is observable: after the `primary_type` write but before the `expires_at` write a
concurrent reload would show the row masked with the OLD (possibly long) TTL, or, in the other order,
show the OLD category (decrypting its preview as text) with a 60 s TTL. Neither is a new leak, but the
mask flip and the TTL change are exactly the two effects this feature exists to apply together. One
transaction makes them atomic, so a reader ever sees either the pre-state or the full post-state, never
a half-secured row. This is the safer default; it costs one more line than two `UPDATE`s and removes a
race.

```swift
/// Move-to-secure (feature-14): escalate one stored clip to the Secrets category in place. One-way
/// (an already-`.credential` row is a no-op) and atomic: the `primary_type` flip and the credential
/// TTL recompute land in a single write transaction so a reader never sees a half-secured row. Touches
/// ONLY metadata columns: the ciphertext, nonce, tag, `content_hash` HMAC, and `key_id` stay
/// byte-identical, so the payload still decrypts and the dedupe fingerprint is unchanged
/// (reclassifying is not re-encrypting). `credentialExpiresAt` is the credential category TTL counted
/// FROM NOW by the caller (nil = the Secrets category is set to "forever"); it is applied only to
/// UNPINNED rows, since pinning is the explicit "keep past TTL" override (ui-03/fix-02). Returns true
/// when a row was escalated, false when the row is gone or was already `.credential`, so the caller
/// logs + reloads only on a real change. Deliberately NOT on `ClipStoring`: that protocol is the
/// capture seam, and capture never reclassifies (same call as `setExpiry`/`setPinned`).
public func reclassifyAsCredential(id: UUID, credentialExpiresAt: Date?) async throws -> Bool {
    try await dbQueue.write { db in
        guard let row = try Row.fetchOne(
            db, sql: "SELECT primary_type, pinned FROM items WHERE id = ?", arguments: [id.uuidString]
        ) else { return false }                                   // row gone (purged/deleted/expired)
        let primaryType = PrimaryType(rawValue: row["primary_type"]) ?? .other
        guard primaryType != .credential else { return false }    // one-way: already secret, no-op
        let pinned: Bool = row["pinned"]
        try db.execute(
            sql: "UPDATE items SET primary_type = ? WHERE id = ?",
            arguments: [PrimaryType.credential.rawValue, id.uuidString]
        )
        if !pinned {
            // Pinned rows keep their override (purge ignores pinned anyway); unpinned rows get the
            // credential TTL from now, so a secured clip can't outlive credential retention.
            try db.execute(
                sql: "UPDATE items SET expires_at = ? WHERE id = ?",
                arguments: [credentialExpiresAt?.timeIntervalSince1970, id.uuidString]
            )
        }
        return true
    }
}
```

The clock and the TTL policy stay app-side, mirroring `setTTL` / `setExpiry`: the caller computes
`credentialExpiresAt` from `settings.categoryTTLs[.credential]` and `Date()` (§7 below). The store
takes a ready `Date?` and never reads the wall clock, so the store tests pass a fixed instant and stay
deterministic.

## 3. Security consequences that must hold after reclassify

The point of the feature: the row is a secret afterward, in every surface. Each consequence below is
marked **automatic** (falls out of the `primary_type`-keyed gates, given a reload) or **wired**
(feature-14 adds an explicit step).

| Consequence | How it holds | Auto / wired |
|---|---|---|
| **Masks in the list** | `HistoryQuery.recent` builds `preview` via `previewText` -> `shouldMaskPreview`, which returns true for `primaryType == .credential` and yields `preview == ""`; the row then renders `▓▓▓` through `maskedDisplay` (`row.primaryType == .credential`). | automatic **after reload** (the reload replaces the stale in-memory `HistoryRow.preview`) |
| **Masks in the detail pane / peek** | `HistoryQuery.fullPreview` runs `shouldMaskPreview` before any ciphertext SELECT, so `body == .masked`; `detailDisplay` renders blocks. | automatic |
| **No thumbnail** | `imagePayload` returns nil for a masked row; `thumbnail(for:)` also gates on `isSecretShaped`. | automatic |
| **Reveal eye + Touch-ID reveal gate** | `isSecretShaped(row)` now returns true, so the eye appears and `toggleReveal` requires `requireTouchIDForCredentials` auth before the one sanctioned `revealContentBypassingMask`. | automatic (after reload) |
| **Touch-ID-gated paste / copy** | `deliverGated` classifies the row via `isSecretShaped`; a secret row with the gate on must pass auth before `onPaste`/`onCopy`. | automatic (after reload) |
| **ConcealedType stamped on paste / copy** | `HistoryQuery.pasteRequest` sets `concealed = shouldMaskPreview(...)`, true for `.credential`; `PasteCoordinator` then stamps `org.nspasteboard.ConcealedType` (+ `source`). `pasteRequest` reads the DB fresh, so no in-memory staleness. | automatic (immediately, even before reload) |
| **Credential-category TTL from the reclassify moment** | the `expires_at` recompute in §2 (unpinned rows); the fix-02 query gate + the purge cadences read the new value with no further work. | wired (the `expires_at` UPDATE) |
| **Dropped from the in-memory search index** | the row was indexed as text at capture; the app calls `searchIndex.remove(ids: [rowID])` on reclassify so its plaintext is no longer searchable this session. Without this, searching the secret's text would surface (and so confirm) the row. | **wired (new, security-relevant)** |
| **Keeps its position (never jumps to top)** | `recent` orders by `pinned DESC, captured_at DESC`; neither `primary_type` nor `expires_at` is in the sort, and `captured_at` is unchanged. | automatic |
| **No stale decrypted snippet in memory** | the reload re-fetches the row with `preview == ""`. The VM intent also clears `revealedContent[rowID]` so a row the user had revealed re-masks at once (it re-mask anyway on hide/lock; clearing it here makes the escalation take effect immediately). | wired (the reload + the `revealedContent` clear) |

The two wired security steps (the `expires_at` recompute and the **search-index drop**) are the ones
that do not happen on their own. The index drop is the one the light plan missed; treat it as a
release-relevant requirement, pinned by test 7.

## 4. Dedupe / fingerprint

Unchanged, and unaffected. `content_hash` is the keyed HMAC `crypto.mac(hashInput)` computed at
capture over the payload bytes, stored once, and `UNIQUE`. Reclassify never reads or writes it, and the
bytes it fingerprints are not re-sealed, so the column is byte-identical afterward. Dedupe still works:
`recentHash()` returns the newest row's hash ordered by `captured_at DESC` (reclassify does not change
`captured_at`), and re-copying the same content still matches via `touchLastSeen(hash:)`. A reclassified
row therefore never spawns a duplicate. Pinned by test 3 (the `content_hash` column is identical before
and after).

## 5. Persistence + migration

**No migration, no new column.** `primary_type` and `expires_at` are both in the v1 `items` schema
(`ClipStore.swift:40`, `:39`). The operation reuses them. There is nothing to add to the migrator and
no `decodeIfPresent` back-compat to write. (For contrast, feature-08's `.personalInfo` and the v2
`file_name` / v3 `app_log` additions each needed schema work; this one does not.)

## 6. feature-16 logging

Reclassifying a clip to a secret is a security action, so it emits exactly **one** metadata-only line
through the already-injected `appLog`, app-side, after a confirmed change:

```swift
appLog?.info("security", "Reclassified a clip to Secret")
```

- `source: .app` (the `AppLog` forwarder stamps it), category `security`, level `.info`, matching the
  feature-16 forward-declaration ("feature-14 emits it later through `AppLog`").
- **Metadata only:** no preview, no decrypted text, no payload, no byte size, and **not the row id**
  (a bare id buys nothing and could correlate to a known secret). The fact of the reclassify is the
  whole record. It is a fixed string, like the reveal line (`appLog?.info("security", "Revealed a
  credential")`), so there is no interpolation that could carry content.
- Emitted **only when the store returns `true`** (a real escalation). A no-op (row gone or already
  secret) logs nothing.
- This is the one app-action line feature-14 adds. The store UPDATE and the TTL recompute log nothing
  further; the search-index drop logs nothing.

## 7. The view-model intent + the app wiring

### `HistoryPanelViewModel` (CopyNestUI)

Add the closure next to `onPin` / `onDelete` (defaulted no-op so every existing test compiles), and the
thin guarded intent:

```swift
/// Asks the app to reclassify a row to the Secrets category (feature-14). The app owns the store
/// write, the credential-TTL recompute, the search-index drop, and the reload. No-op default for tests.
private let onMoveToSecure: (UUID) -> Void

/// "Move to Secure": escalate a row to the Secrets category in place (feature-14). One-way, so it is a
/// no-op on a row that is already `.credential`; also a no-op when locked or when the id is gone. The
/// app reloads after the write, which re-fetches the row masked. Clearing `revealedContent[rowID]` here
/// re-masks a row the user had revealed at once, rather than waiting for the next hide/lock.
public func moveToSecure(rowID: UUID) {
    guard !isLocked,
          let row = allRows.first(where: { $0.id == rowID }),
          row.primaryType != .credential
    else { return }
    revealedContent[rowID] = nil
    onMoveToSecure(rowID)
}
```

ui-17 later adds a `.moveToSecure` `RowMenuAction` case that routes here through `performMenuAction`;
feature-14 does not touch `performMenuAction`.

### `AppDelegate` (CopyNestApp)

Wire the closure in `buildPanelIfNeeded` (alongside `onPin:` / `onSetTTL:`):

```swift
onMoveToSecure: { [weak self] id in self?.moveToSecure(rowID: id) },
```

and add the mutation, mirroring `pin` / `setTTL` (clock + TTL policy app-side, store write, index
prune, reload):

```swift
/// Escalate a row to the Secrets category in place (feature-14). The credential category TTL is
/// counted FROM NOW (the ui-07 "from now" rule, same as setTTL); the store applies it only to unpinned
/// rows. On a real change: drop the now-secret row from the in-memory search index (its plaintext must
/// not stay searchable this session), log one metadata-only security line, and refresh the open panel
/// so the row re-fetches masked, keeping its position. Metadata only; no decrypt.
private func moveToSecure(rowID: UUID) {
    guard let store else { return }
    let expiresAt = settings.categoryTTLs[.credential]?.ttl().map { Date().addingTimeInterval($0) }
    Task { [weak self] in
        let changed = (try? await store.reclassifyAsCredential(id: rowID, credentialExpiresAt: expiresAt)) ?? false
        guard changed else { return }
        await self?.searchIndex?.remove(ids: [rowID])
        self?.appLog?.info("security", "Reclassified a clip to Secret")
        await self?.refreshPanelIfNeeded()
    }
}
```

## 8. Test plan (TDD order, security first)

XCTest. Store cases ride `ClipStoreTestCase` (a real in-memory `ClipStore` + `HistoryQuery` + one
shared `CryptoBox`, so the seal -> store -> open round-trip is genuine; `insertTextItem(...)` seeds
rows). VM cases ride `HistoryPanelViewModelTests`'s `makeViewModel` (closure spies) and
`makeViewModelWithStore` (real store + query + crypto + a wired `SearchIndex`). Write the failing tests
in this order; security first. Tests touching whether content stays masked, decryptable, or searchable
are **security-relevant** and flagged.

### Security (write first)

| # | Test | File | Pins | Security |
|---|---|---|---|---|
| 1 | `testReclassifiedRowIsSecretShapedAndMasksEverywhere` | `ClipStoreReclassifyTests` | insert a plain-text row; `reclassifyAsCredential`; `query.recent(now:)` returns the row with `primaryType == .credential` and `preview == ""`; `query.fullPreview` body is `.masked`. | yes |
| 2 | `testReclassifyDoesNotReEncryptAndPayloadStillDecrypts` | `ClipStoreReclassifyTests` | snapshot `ciphertext`/`nonce`/`tag`/`key_id` before; reclassify; the columns are byte-identical, and `query.pasteRequest(for:)` still decrypts to the original plaintext (so the AAD is unaffected). | yes |
| 3 | `testReclassifyLeavesContentHashUnchanged` | `ClipStoreReclassifyTests` | snapshot `content_hash` before; reclassify; the column is identical (dedupe fingerprint untouched, no duplicate path). | yes |
| 4 | `testReclassifiedRowPastesConcealed` | `ClipStoreReclassifyTests` | after reclassify, `query.pasteRequest(for:).concealed == true` (so `PasteCoordinator` stamps ConcealedType). | yes |
| 5 | `testReclassifyRecomputesUnpinnedTTLFromNow` | `ClipStoreReclassifyTests` | insert with a far-future TTL (or none); `reclassifyAsCredential(credentialExpiresAt: now+60)`; the row is visible (masked) at `now+30` and hidden at `now+61` through the SAME `recent(now:)` gate; a `forever` credential TTL (`credentialExpiresAt: nil`) clears `expires_at`. | yes |
| 6 | `testReclassifyKeepsPinnedRowOverride` | `ClipStoreReclassifyTests` | a pinned row: reclassify; `primary_type` is `credential` but `expires_at` is unchanged (the pin override survives), and the row stays visible past the credential TTL. | yes |
| 7 | `testReclassifiedContentIsNoLongerSearchable` | `HistoryPanelViewModelTests` (store-backed) | with a wired `SearchIndex` seeded from the row's text and `onMoveToSecure` wired to `store.reclassifyAsCredential` + `searchIndex.remove` + reload: searching the secret's plaintext returns the row before reclassify and **no row** after. | yes |

### Behavior + the VM intent

| # | Test | File | Pins | Security |
|---|---|---|---|---|
| 8 | `testReclassifyIsOneWayNoOpOnCredentialRow` | `ClipStoreReclassifyTests` | a `.credential` row: `reclassifyAsCredential` returns `false` and changes nothing (no TTL reset). | yes |
| 9 | `testReclassifyMissingRowReturnsFalse` | `ClipStoreReclassifyTests` | a random id returns `false`, writes nothing. | no |
| 10 | `testReclassifyKeepsCapturedAtAndPosition` | `ClipStoreReclassifyTests` | insert A then B (B newer); reclassify A; `recent` order is still `[B, A]` (no promotion to top). | no |
| 11 | `testMoveToSecureForwardsRowID` | `HistoryPanelViewModelTests` | `moveToSecure(rowID:)` with an `onMoveToSecure` spy forwards exactly that id (the `onPin`/`onDelete` precedent). | no |
| 12 | `testMoveToSecureNoOpsWhenLockedOrAlreadyCredentialOrGone` | `HistoryPanelViewModelTests` | locked, an already-`.credential` row, and an unknown id each leave `onMoveToSecure` unfired. | yes |
| 13 | `testMoveToSecureClearsRevealedContent` | `HistoryPanelViewModelTests` | a row with `revealedContent[id]` set re-masks (`revealedContent[id] == nil`) after `moveToSecure`. | yes |

### The log line

| # | Test | File | Pins | Security |
|---|---|---|---|---|
| 14 | `testReclassifyLogsMetadataOnlySecurityLine` | `HistoryPanelViewModelTests` (store-backed) or an AppDelegate-seam test | wiring `onMoveToSecure` through a `RecordingAppLog`: a real escalation emits exactly one `.info` `security` line equal to `Reclassified a clip to Secret`, containing no preview/plaintext/byte-size substring and not the row id; a no-op (already secret) emits none. | yes |

The `AppDelegate.moveToSecure` wiring itself (the `onMoveToSecure` closure, the index `remove`, the
reload) is review-verified against the `pin` / `delete` / `setTTL` precedent; its logic lives in the
store method + the VM intent, which are unit-tested above. The store-backed VM cases (7, 14) exercise
the same composition without a live window.

**Suite estimate:** baseline **710**; this adds roughly 14 named cases, netting about **+14**, so
expect **~724**. Green is the bar; the exact figure may shift by a case or two during implementation.

## 9. Done-when (concrete, checkable)

- [ ] **A reclassified row persists as `.credential` across reload, masks in the list and detail, and
      keeps its position.** *Verify:* tests 1, 10; review of the reload wiring.
- [ ] **The reclassified row is secret-shaped everywhere:** it grows the reveal eye, gates reveal /
      paste / copy behind Touch ID (when the setting is on), and pastes with ConcealedType stamped.
      *Verify:* tests 1, 4 (the reveal/paste gates derive from `isSecretShaped`, exercised by the
      shipped feature-05 suite once the row is `.credential`).
- [ ] **Only `primary_type` and (for unpinned rows) `expires_at` change; the ciphertext, nonce, tag,
      `content_hash`, and `key_id` are byte-identical, and the payload still decrypts.** *Verify:*
      tests 2, 3 (release-relevant).
- [ ] **A secured unpinned clip's `expires_at` reflects the credential TTL from the reclassify moment;
      a pinned row keeps its override.** *Verify:* tests 5, 6.
- [ ] **The now-secret row is no longer searchable by its plaintext this session.** *Verify:* test 7
      (security-relevant; the index drop the light plan missed).
- [ ] **The operation is one-way:** an already-`.credential` row (and a missing id) is a no-op that
      writes nothing and logs nothing. *Verify:* tests 8, 9, 12.
- [ ] **Reclassifying emits exactly one `security` `AppLog` line (`Reclassified a clip to Secret`) that
      carries no content and no row id.** *Verify:* test 14.
- [ ] **`swift build` and `swift test` green (~724).**
- [ ] Un-marking (secret back to normal) is out of scope (a deliberate v1 follow-up).

## Security invariants (stated explicitly)

- **Escalate only, never downgrade.** The store refuses an already-`.credential` row; there is no
  path back to a plaintext-previewable, searchable, un-concealed state in v1. Pinned by tests 8, 12.
- **Metadata only, no re-encryption.** Reclassify touches only `primary_type` and `expires_at`; the
  ciphertext, nonce, tag, `content_hash` HMAC, and `key_id` are byte-identical, so the payload still
  decrypts and the dedupe fingerprint is unchanged. Pinned by tests 2, 3.
- **Atomic flip.** The `primary_type` change and the TTL recompute land in one transaction, so a reader
  never sees a half-secured row (masked-but-long-TTL, or old-category-but-short-TTL).
- **No searchable secret.** The row is dropped from the in-memory search index on reclassify, so its
  plaintext can neither be matched nor confirmed this session. Pinned by test 7.
- **No content logged.** The one `security` line is a fixed metadata string with no interpolation, no
  preview, no byte size, and no row id. Pinned by test 14.
- **Core stays UI-free.** The store method is Foundation + GRDB only; the VM intent is a thin forwarder
  with no store/crypto reference; the surfaces (shield, menu, filter) are ui-17.

---
*Generated: 2026-06-28*
*Based: docs/plan/feature-14-move-to-secure-reclassify.md, docs/plan/ui-17-inline-move-to-secure.md, docs/plan/feature-16-notice-log-store-detailed.md (format), docs/design.md §6.3/§6.1, CLAUDE.md §6, docs/plan/PROGRESS.md (suite 710), source at HEAD bfa5a5e: Sources/CopyNestCore/Storage/{ClipStore,HistoryQuery,SearchIndex}.swift, Sources/CopyNestCore/Models/{ClipItem,ClassifierLabel,Settings}.swift, Sources/CopyNestCore/Classifier/Classifier.swift, Sources/CopyNestCore/Security/{CryptoBox,PasteCoordinator}.swift, Sources/CopyNestCore/Logging/LogMessage.swift, Sources/CopyNestUI/Panel/{HistoryPanelViewModel,RowMenuModel}.swift, Sources/CopyNestApp/AppDelegate.swift, Tests/CopyNestCoreTests/{ClipStoreExpiryTests,ClipStoreTestCase}.swift*
*Prompt: Expand the feature-14 light plan into an implementation-ready TDD plan: the atomic ClipStore.reclassifyAsCredential store method (columns changed, no re-seal, one-way), the security consequences that follow from the primary_type-keyed gates vs the two that need wiring (TTL recompute + search-index drop), the keyed-HMAC dedupe being unaffected, no migration, the single metadata-only security log line, the moveToSecure VM intent + onMoveToSecure closure + AppDelegate wiring, and the security-first test order with the security-relevant cases flagged.*
