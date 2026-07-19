# Move to Secure: in-place reclassify (feature-14)
#copynest/storage #arch

> [[logging-arch]]: the one metadata-only `security` line a reclassify emits, and the no-content log invariant
> [[ui-settings-arch]]: the credential category TTL (`AppSettings.categoryTTLs[.credential]`) a freshly captured credential still gets (fix-09 stopped Move to Secure from reading it on escalation)

**Big docs**:

> [[design]]: §6.3 sensitive-content detection and the Move to Secure user override; §6.1 retention
> [[ui-design]]: §6.4 row-action menu; the shield action that ui-17 surfaces
> [[feature-implementation]]: the build-sheet status row for the reclassify engine

Move to Secure escalates one already-stored clip to the Secrets category
(`PrimaryType.credential`) after capture, for the secret the automatic classifier
missed (an internal URL, a passphrase the entropy layer let through). It is the engine
behind the row-action shield; the inline button and menu item that call it are ui-17.
The whole operation is one write transaction plus a search-index drop: it flips
`primary_type` to credential and leaves `expires_at` untouched (fix-09: a secured clip
keeps its original expiry, pinned or not), and then every existing
`primary_type == .credential` read gate masks the row, gates its reveal/paste/copy
behind Touch ID, and stamps `ConcealedType` on paste. No re-encryption, one-way, no
content logged. **feature-17** added one exception to "metadata UPDATE only": the same
transaction backfills `char_count` and, when the live mask style is partial, the
`mask_head`/`mask_tail` fragment columns too, with one shared transient decrypt when
those columns are still NULL (see "The char_count + mask fragment backfill" below).

## Links
**Internal**:

- Sources/CopyNestCore/Storage/ClipStore.swift (`reclassifyAsCredential(id:style:now:)`)
- Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift (`moveToSecure(rowID:)` + `onMoveToSecure` + the Secrets-filter follow)
- Sources/CopyNestUI/Panel/HistoryRowView.swift (the `lock.shield` inline button, ui-17)
- Sources/CopyNestUI/Panel/RowMenuModel.swift (the `move-to-secure` entry, ui-17)
- Sources/CopyNestApp/AppDelegate.swift (`moveToSecure(rowID:)` wiring)
- Sources/CopyNestCore/Storage/SearchIndex.swift (`remove(ids:)`)
- Sources/CopyNestCore/Storage/HistoryQuery.swift (`shouldMaskPreview`, `pasteRequest`)
- Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift
- Tests/CopyNestUITests/HistoryPanelViewModelTests.swift
- Tests/CopyNestUITests/RowMenuModelTests.swift (ui-17 entry matrix)
- docs/plan/feature-14-move-to-secure-reclassify.md (scope + done-criteria)
- docs/plan/feature-14-move-to-secure-reclassify-detailed.md (implementation plan)
- docs/plan/ui-17-inline-move-to-secure.md (the UI consumer)
- docs/plan/fix-09-secrets-reveal-ux.md (dropped the `expires_at` recompute, see below)
- docs/plan/feature-17-secret-mask-options.md (the `char_count` column, the v5 `mask_head`/`mask_tail`
  columns added by the 2026-07-05 revision, and the reclassify backfill for both)
- Sources/CopyNestCore/Security/SecretMaskPolicy.swift (`storedFragments`, the capture/backfill-side
  write policy; `renderFragments`, the display-side derive that never decrypts)
- Tests/CopyNestCoreTests/ClipStoreCharCountTests.swift (v4 migration, insert round-trip, char_count backfill)
- Tests/CopyNestCoreTests/ClipStoreMaskFragmentsTests.swift (v5 migration, insert/`touchLastSeen`
  round-trip, `clearMaskFragments`, the panic-wipe pin)

## The seam

The path mirrors `togglePin` / `delete` / `setTTL`: the view model holds no store or
crypto reference, so the intent forwards an id through a closure the app fills in. Each
layer owns one concern.

| Layer | Type / method | Owns |
|---|---|---|
| Surface (ui-17) | `HistoryRowView` `lock.shield` button, `RowMenuModel` "Move to Secure" entry (⌃click + `⌘.`) | the click; both call the one `viewModel.moveToSecure(rowID:)`. Both gate on `!isSecretShaped(row)`. Not feature-14. |
| View model | `HistoryPanelViewModel.moveToSecure(rowID:)` | the guards (locked / already `.credential` / id gone), clears `revealedContent[rowID]` and any open detail (pane selection / peek), the ui-17 Secrets-filter follow, forwards through `onMoveToSecure`. No store, no crypto. |
| App | `AppDelegate.moveToSecure(rowID:)` | the store call, the search-index drop, the one log line, the panel reload. No TTL policy here since fix-09 (it used to compute `now + categoryTTLs[.credential]`). |
| Store | `ClipStore.reclassifyAsCredential(id:style:now:)` | the one atomic write (`primary_type`, plus a `char_count` + `mask_head`/`mask_tail` backfill since feature-17, `style` defaulting to `.hideAll` and passed by the caller as the live `settings.secretMaskStyle`) and the one-way guard. `expires_at` is untouched (fix-09). Returns `Bool`. |

`reclassifyAsCredential` is deliberately NOT on the `ClipStoring` protocol: that
protocol is the capture seam, and capture never reclassifies. This matches the call
CLAUDE.md §6 already made for `setExpiry` / `setPinned`.

```mermaid
flowchart TD
    subgraph UI["CopyNestUI (the VM intent; ui-17 surfaces call it)"]
        direction TB
        Surface["lock.shield button + RowMenu/⌘. entry (ui-17, non-secret rows)"]
        Intent["HistoryPanelViewModel.moveToSecure(rowID:)"]
        Guards["guard: !locked · row exists · not .credential · clears revealedContent + open detail · Secrets-filter follow"]
        Surface --> Intent --> Guards
    end

    subgraph App["CopyNestApp"]
        direction TB
        Wire["AppDelegate.moveToSecure(rowID:)"]
        OnChange["on changed: searchIndex.remove · appLog.info security · refreshPanelIfNeeded"]
        Wire --> OnChange
    end

    subgraph Core["CopyNestCore · Storage"]
        direction TB
        Store["ClipStore.reclassifyAsCredential (one write txn)"]
        OneWay["one-way guard: gone -> false · already .credential -> false"]
        Update["UPDATE primary_type=credential (+ char_count / mask_head / mask_tail backfill if NULL, feature-17); expires_at (fix-09) and crypto columns untouched"]
        Store --> OneWay --> Update
    end

    Guards -->|"onMoveToSecure closure"| Wire
    Wire -->|"await"| Store
    Update -->|"returns true"| OnChange
    OnChange -->|"reload"| Gates["primary_type == .credential gates: mask · Touch-ID reveal/paste/copy · ConcealedType"]
```

## The ui-17 UI layer (two surfaces, one intent)

feature-14 shipped the engine and a single VM intent. ui-17 is the thin UI over it: no
new store, crypto, or log path, only two ways to trigger the existing
`moveToSecure(rowID:)`.

- **Inline shield.** The active row's action cluster gets a `lock.shield` "Move to
  Secure" button in its leading slot, so the cluster reads Secure · Paste · Pin · Delete
  (the leading slot's fixed ordering is fix-09, see below). Like the rest of the cluster
  it reads no content: a fixed symbol acting on the row id through a closure
  (`onMoveToSecureRow` -> `viewModel.moveToSecure(rowID:)`).
- **Menu entry.** `RowMenuModel` adds a "Move to Secure" entry (`RowMenuAction.moveToSecure`)
  in the Pin / Set TTL section, just after Set TTL. The one `RowMenuModel` feeds both the
  `.contextMenu` and the `⌘.` NSMenu, so the two render the same entry. It carries no
  `keyHint`: there is no global hotkey for it, and the no-dead-hints rule forbids
  advertising a key that does nothing.

Both surfaces gate on the same `!isSecretShaped(row)`: an already-secret row has nothing
to escalate, so neither offers the action. That one predicate keeps the shield and the
menu from ever disagreeing, and it is the same gate the reveal eye reads (so the eye and
the shield are mutually exclusive on a row). Because both surfaces converge on the one
`moveToSecure(rowID:)`, all the engine behaviour below holds whichever the user clicks,
and a real escalation still emits exactly one `security` log line (see [[logging-arch]]).

Since fix-09, the inline cluster renders straight off
`HistoryRowView.inlineActionOrder(isSecretShaped:revealed:pinned:)`, a single ordered
`[InlineRowAction]` array whose leading slot is always exactly one of `.reveal` or
`.moveToSecure`, then Paste · Pin · Delete. Before fix-09 the eye rendered first and the
shield rendered third (after Paste and Pin), so the control jumped position as a row's
secret shape changed; the shared ordering function fixed that and is unit-tested
directly (`Tests/CopyNestUITests/HistoryRowViewTests.swift`) without a view inspector.

### The Secrets-filter follow

The one behaviour ui-17 adds to the intent itself: keep the just-secured row on screen.
After the guard (so only a real escalation runs it), `moveToSecure` nudges the active
category filter:

```swift
if activeFilter != .all && activeFilter != .credential {
    activeFilter = .credential
}
```

From a specific non-Secrets category (Text / Links / Images / Code / Personal) the reload
re-files the row under the Secrets category, which the current filter would hide, so the
view follows the row to the Secrets pill. From All (the row is still visible) or Secrets
(where it lands) the filter is left alone. It sits past the guard, so a no-op (locked,
already a secret, id gone) never moves the filter. This is a pure view-state change: it
only re-selects which rows show, never reveals masked content. The same placement also
clears any open detail (when `selectedID` or `peekedID` is the secured row) so the cached
plaintext body does not keep rendering until the selection moves; the post-reload
re-derive then loads the now-masked detail.

## No re-encryption (AAD / HMAC / keyID)

Reclassify is a metadata change, not a re-seal. The seal AAD is
`Data(id.uuidString.utf8) + Data(uti.utf8)`, computed the same way on the write
(`ClipStore.insert`) and the read (`HistoryQuery.decryptPayloadData`). It does not
include `primary_type`, the category, or any TTL. The dedupe fingerprint `content_hash`
is the keyed HMAC over the payload bytes, again category-free. So flipping
`primary_type` (and `expires_at`, a plain metadata column) leaves every crypto input
untouched.

| Column | Reclassify effect | Why it can stay |
|---|---|---|
| `primary_type` | `text` / `link` / `code` / `other` -> `credential` | the authoritative secret signal `shouldMaskPreview` reads first |
| `expires_at` | untouched (fix-09): keeps whatever expiry the row already had, pinned or not | manually securing an existing clip is not a fresh credential capture; the user asked to keep the original lifetime |
| `ciphertext`, `nonce`, `tag` | byte-identical | reclassify is not re-encryption |
| `content_hash` (HMAC) | byte-identical | the fingerprint is over payload bytes, not the category, so dedupe stays intact (no duplicate path, no confirmation oracle) |
| `key_id` | byte-identical | the same master key sealed the payload |
| `char_count` | NULL -> the decrypted plain-text's character count (feature-17); already-set -> untouched | write-side metadata backfill, not a render-path decrypt (see below) |
| `mask_head`, `mask_tail` | NULL -> `SecretMaskPolicy.storedFragments` output for the live style, from the SAME transient decrypt as `char_count` (feature-17, 2026-07-05 revision); already-set -> untouched; `.hideAll` style leaves both NULL | write-side metadata backfill under the SAME "fill only when NULL" rule as `char_count` (see below) |

Because the payload bytes and the AAD are unchanged, the row still decrypts to its
original plaintext after the flip (`ClipStoreReclassifyTests` pins the crypto columns
byte-for-byte and re-decrypts through `pasteRequest`). This is the deliberate trade-off
of metadata-in-cleartext storage today: the category column is cleartext, so a secret
escalated after the fact is masked at every read gate, but its `primary_type` is not
itself encrypted until SQLCipher whole-DB encryption lands (see [[design]] §6.2).

## The char_count + mask fragment backfill (feature-17)

The one exception to "reclassify never decrypts": when the row's `char_count` column is
still NULL, OR the live mask style is partial and both `mask_head`/`mask_tail` are still
NULL, `reclassifyAsCredential` decrypts the plain-text payload ONCE, inside the same
write transaction, and writes `char_count` and (for a partial style)
`SecretMaskPolicy.storedFragments(text:style:)`'s output alongside the `primary_type`
flip. One shared decrypt feeds both columns; there is no second decrypt for the
fragments. This is legitimate precisely because of ordering: at the moment reclassify
reads the row it is still non-secret (its plaintext was previewable a moment before the
user clicked the shield), so the decrypt happens before the row becomes a secret, not
after; the same argument holds whether the write fills one column or three. It reuses
`HistoryQuery.decryptPreviewText` (promoted from `private` to internal for this one
caller), the same canonical decrypt the row preview uses, not `HistoryRow.preview`: the
preview is capped at 140 characters and whitespace-collapsed, so it under-counts a long
or multiline secret. The feature-01 invariant this doc's "masks in the list and detail"
table row above rests on is "never decrypt to RENDER a masked row"; a write-side
metadata fix that runs before the row is masked is a different thing and does not
violate it. Each column fills only when NULL and is never refreshed once set. The two
NULL checks are independent (`charCountIsNull || (style is partial && maskColumnsAreNull)`),
so a single reclassify call can still trigger the shared decrypt purely to backfill
fragments on a row whose `char_count` was already set at its original capture (every
capture writes `char_count` regardless of category) but whose mask columns are still
NULL, e.g. because the row was captured before the user turned on a partial style, or
under `hideAll`; the COALESCE UPDATE leaves the already-set `char_count` unchanged and
fills only the mask columns. Reclassify itself is one-way (see below), so this is a
single-call scenario, not a repeat call on an already-`.credential` row. `.hideAll`
never writes fragments even when it decrypts for `char_count`.
Detail: `docs/plan/feature-17-secret-mask-options.md` R2-R3 (the 2026-07-05 revision;
Decision 1 covers the original `char_count`-only shape); render-side consumer:
`Sources/CopyNestCore/Security/SecretMaskPolicy.renderFragments`.

## The search-index drop

The row was added to the in-memory search index as plaintext at capture (feature-03).
Flipping `primary_type` does not touch that index, so without an explicit drop the
now-secret text would stay matchable this session. Searching the secret's plaintext
would surface, and so confirm, the row: a confirmation-oracle leak. So the app calls
`searchIndex.remove(ids: [rowID])` on a confirmed change. This is the one consequence
that does not fall out of the `primary_type` gates on its own (fix-09 removed the only
other one, the `expires_at` recompute), and it is the step the light plan missed. The index is
in-memory only and rebuilt on unlock, so the drop holds for the session and the row is
absent from the rebuilt index after a lock (it re-fetches masked, with no plaintext to
index).

## The original expiry is preserved (fix-09)

Escalating a clip no longer touches `expires_at` at all: the row keeps whatever expiry
it already had (or none), pinned or not. Before fix-09 the store recomputed the
credential category TTL counted from the reclassify moment (the same "from now" rule
as `setTTL`, ui-07) and applied it to unpinned rows only, so a long-lived clip that got
manually secured couldn't outlive the 60-second credential-retention default.

That recompute is gone as a deliberate relaxation the user asked for: manually securing
an existing clip is not the same act as a fresh credential capture, and cutting a
long-lived clip down to 60 seconds the moment you protect it works against the point of
protecting it. Fresh CAPTURE into the credential category is unaffected, it still gets
the category's TTL through its own path (`ClipStore.insert`), counted from the capture
instant.

This is a conscious trade-off against the concealed-by-default conservative-retention
rule (CLAUDE.md §6): a secured clip can now outlive credential retention. It's recorded
as an accepted trade-off in `docs/plan/fix-09-secrets-reveal-ux.md`, not a bug.

## What the secret consequences inherit from the category

The point of the feature is that the row is a secret afterward in every surface, and
almost all of that is automatic: it falls out of the existing gates that key off
`primary_type == .credential`, given the panel reload that replaces the stale in-memory
preview. feature-14 wires only the two that do not happen on their own.

| Consequence | How it holds | Automatic / wired |
|---|---|---|
| Masks in the list and detail | `HistoryQuery.recent` / `fullPreview` build the preview through `shouldMaskPreview` (first clause `primaryType == .credential`), yielding `preview == ""` / `body == .masked` | automatic after reload |
| No thumbnail | `imagePayload` returns nil for a masked row | automatic |
| Reveal eye + Touch-ID reveal gate | `isSecretShaped(row)` returns true, so reveal requires `requireTouchIDForCredentials` auth | automatic after reload |
| Touch-ID-gated paste / copy | `deliverGated` classifies via `isSecretShaped` | automatic after reload |
| `ConcealedType` stamped on paste / copy | `pasteRequest` sets `concealed = shouldMaskPreview(...)`, reading the DB fresh | automatic, even before reload |
| Keeps its original expiry | `expires_at` is left untouched by the UPDATE (fix-09) | automatic |
| Dropped from the search index | `searchIndex.remove(ids:)` | wired (security-relevant) |
| Keeps its position (no jump to top) | `recent` orders by `pinned DESC, captured_at DESC`; neither changed column is in the sort | automatic |
| No stale decrypted snippet in memory | the reload re-fetches `preview == ""`; the VM clears `revealedContent[rowID]` so a revealed row re-masks at once | wired |

## Relation to feature-08 (PII tagging is tag-only)

feature-08's NaturalLanguage layer tags a clip as `PrimaryType.personalInfo` so the
user can filter it and set its category TTL. That is **tag-only**: a PII row stays a
normal, previewable, pasteable row (`isCredentialShape == false`), never masked, never
dropped, never promoted to `.credential`. Move to Secure is the explicit user
escalation the automatic layers cannot make on their own: the user marks a row as a
secret, and from that point the credential consequences in the table above apply. The
two are complementary, one machine-driven and reversible-by-nature (a tag for
filtering), the other user-driven and one-way (an escalation of protection).

## The one log line

Reclassifying is a security action, so it emits exactly one metadata-only line through
the already-injected `appLog`, after a confirmed change:

```swift
appLog?.info("security", "Reclassified a clip to Secret")
```

It is a fixed string (`source: .app`, category `security`, level `.info`): no preview,
no decrypted text, no byte size, and not even the row id (a bare id buys nothing and
could correlate to a known secret). A no-op (row gone or already secret) logs nothing,
since the line fires only when the store returns `true`. The store UPDATE and the
search-index drop log nothing further. Detail: [[logging-arch]].

## One-way (escalate, never un-mark)

The method only moves a row to `.credential`; it refuses an already-`.credential` row
(returns `false`). Reversibility would re-expose content the user deliberately
concealed, reopen the row to the search index and to plaintext previews, and run
against the concealed-by-default rule (CLAUDE.md §6). The one-way guard lives in both
the VM (so a surface can hide the action on a secret row) and the store (the authority,
so a raced double-invoke or a future caller cannot re-trigger the escalation or
downgrade it). Un-marking is a deliberate v1 follow-up, not built.

## No permission, no migration

On-device, no permission and no entitlement. `primary_type` and `expires_at` are both
in the v1 `items` schema, so escalating a row needs no migration and touches no new
column beyond the feature-17 exception above: `char_count` is the `v4` migration and
`mask_head`/`mask_tail` are the `v5` migration (both nullable, same alter shape as
`v2`'s `file_name`), added for the Secret display feature, not for reclassify itself,
and reclassify only ever backfills a value already NULL, it does not add a column. The
feature reuses `ClipStore` and `PrimaryType`; since fix-09 it no longer reads the
category-TTL map at all.

## Tests

| Test file | Pins |
|---|---|
| `ClipStoreReclassifyTests` | the row masks everywhere after reclassify; the crypto columns and `content_hash` are byte-identical and the payload still decrypts; pastes concealed; an unpinned row keeps its original `expires_at` and a pinned row keeps its override (fix-09: neither is recomputed); one-way no-op on a credential / missing row; `captured_at` (and so the position) is kept; feature-17: a NULL `char_count` is backfilled (grapheme count) on a real reclassify, an already-set `char_count` is never overwritten, a no-op reclassify never backfills, and an image-only row (no plain-text payload to decrypt) leaves `char_count`/mask columns NULL without throwing; 2026-07-05 revision: a partial style backfills fragments AND `char_count` together from one shared decrypt (`testReclassifyWithPartialStyleBackfillsFragmentsAndCharCountTogether`), `.hideAll` leaves the mask columns NULL even when it backfills `char_count` (`testReclassifyWithHideAllLeavesMaskColumnsNull`), already-set mask columns are never overwritten (`testReclassifyDoesNotOverwriteExistingMaskColumns`), and a row with `char_count` already set can still backfill just the mask columns in one call (`testReclassifyBackfillsOnlyMaskColumnsWhenCharCountAlreadySet`) |
| `ClipStoreMaskFragmentsTests` | v5 migration applies; insert → `recent()` round-trips `maskHead`/`maskTail`; `touchLastSeen` writes and NULLs the columns on a dedupe bump; `clearMaskFragments` purges every row; `deleteAll` destroys rows carrying fragments (the panic-wipe pin) |
| `HistoryPanelViewModelTests` | the intent forwards the id; no-ops when locked / already credential / gone; clears `revealedContent`; the now-secret content is no longer searchable through a store-backed `SearchIndex`; a real escalation emits exactly one metadata-only `security` line while a no-op emits none; ui-17: the `⌘.`/context-menu route reaches the one intent; the Secrets-filter follow (from a category pill to Secrets; All and Secrets left alone; a no-op never moves the filter) |
| `RowMenuModelTests` (ui-17) | a non-secret row offers a "Move to Secure" entry routing to `.moveToSecure`, glyphed `lock.shield`; an already-secret (credential or redacted) row hides it (the same `isSecretShaped` gate as the inline shield); the entry sits after Set TTL in the state section; it advertises no key hint |

---
*Generated: 2026-06-28*
*Based: Sources/CopyNestCore/Storage/ClipStore.swift, Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift, Sources/CopyNestApp/AppDelegate.swift, Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift, docs/plan/feature-14-move-to-secure-reclassify(-detailed).md*
*Prompt: Document the feature-14 Move to Secure in-place reclassify flow: the VM intent -> closure -> AppDelegate -> ClipStore seam, the no-re-encrypt rationale (AAD/HMAC/keyID), the search-index drop, the credential-TTL recompute, the one-way guard, and the metadata-only log line.*

*Updated: 2026-06-28*
*Based: ui-17 (HistoryRowView lock.shield button, RowMenuModel move-to-secure entry, HistoryPanelViewModel.moveToSecure filter-follow), Tests/CopyNestUITests/{HistoryPanelViewModelTests,RowMenuModelTests}.swift*
*Prompt: Add the ui-17 UI layer to the feature-14 arch doc: the two trigger surfaces (inline lock.shield + ⌘./context-menu entry, both non-secret rows only) and the Secrets-filter follow, noting they converge on the one VM intent (so still one security log line).*

*Updated: 2026-07-04*
*Based: fix-09 (ClipStore.reclassifyAsCredential(id:now:), AppDelegate.moveToSecure, HistoryRowView.InlineRowAction/inlineActionOrder), Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift, Tests/CopyNestUITests/HistoryRowViewTests.swift, docs/plan/fix-09-secrets-reveal-ux.md*
*Prompt: Correct the doc for fix-09: reclassify no longer recomputes `expires_at` from the credential TTL, it leaves the row's original expiry untouched (pinned or not) as a deliberate relaxation; and the inline lock.shield/reveal button now renders off the single `inlineActionOrder` ordering so it never swaps position with the eye.*

*Updated: 2026-07-05*
*Based: feature-17 (ClipStore.reclassifyAsCredential's char_count backfill, the v4 migration, HistoryQuery.decryptPreviewText promoted to internal), Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift, Tests/CopyNestCoreTests/ClipStoreCharCountTests.swift, docs/plan/feature-17-secret-mask-options.md*
*Prompt: Add the feature-17 char_count backfill exception to the move-to-secure doc: reclassify now decrypts once (inside the same write transaction) when char_count is still NULL, why that one transient decrypt does not violate the feature-01 never-decrypt-to-render invariant, and the new column in the no-re-encryption table and the no-migration section.*

*Updated: 2026-07-05*
*Based: feature-17 "fragments as stored metadata" revision (`docs/plan/feature-17-secret-mask-options.md` R1-R9), ClipStore.reclassifyAsCredential(id:style:now:), the v5 migration, Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift, Tests/CopyNestCoreTests/ClipStoreMaskFragmentsTests.swift*
*Prompt: Re-sync the char_count backfill section for the mid-flight revision: reclassifyAsCredential now takes a style parameter and backfills mask_head/mask_tail from the SAME transient decrypt as char_count, fill-only-when-NULL per column independently; add the v5 migration to the no-migration section, the mask columns to the no-re-encryption table, and the mask-fragment tests to the Store row and the Tests table.*
