# Move to Secure: in-place reclassify (feature-14)
#copynest/storage #arch

> [[logging-arch]]: the one metadata-only `security` line a reclassify emits, and the no-content log invariant
> [[ui-settings-arch]]: the credential category TTL (`AppSettings.categoryTTLs[.credential]`) the recompute reads

**Big docs**:

> [[design]]: §6.3 sensitive-content detection and the Move to Secure user override; §6.1 retention
> [[ui-design]]: §6.4 row-action menu; the shield action that ui-17 surfaces
> [[feature-implementation]]: the build-sheet status row for the reclassify engine

Move to Secure escalates one already-stored clip to the Secrets category
(`PrimaryType.credential`) after capture, for the secret the automatic classifier
missed (an internal URL, a passphrase the entropy layer let through). It is the engine
behind the row-action shield; the inline button and menu item that call it are ui-17.
The whole operation is one atomic metadata UPDATE plus a search-index drop: it flips
`primary_type` to credential and recomputes `expires_at`, and then every existing
`primary_type == .credential` read gate masks the row, gates its reveal/paste/copy
behind Touch ID, and stamps `ConcealedType` on paste. No re-encryption, one-way, no
content logged.

## Links
**Internal**:

- Sources/CopyNestCore/Storage/ClipStore.swift (`reclassifyAsCredential(id:credentialExpiresAt:)`)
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

## The seam

The path mirrors `togglePin` / `delete` / `setTTL`: the view model holds no store or
crypto reference, so the intent forwards an id through a closure the app fills in. Each
layer owns one concern.

| Layer | Type / method | Owns |
|---|---|---|
| Surface (ui-17) | `HistoryRowView` `lock.shield` button, `RowMenuModel` "Move to Secure" entry (⌃click + `⌘.`) | the click; both call the one `viewModel.moveToSecure(rowID:)`. Both gate on `!isSecretShaped(row)`. Not feature-14. |
| View model | `HistoryPanelViewModel.moveToSecure(rowID:)` | the guards (locked / already `.credential` / id gone), clears `revealedContent[rowID]` and any open detail (pane selection / peek), the ui-17 Secrets-filter follow, forwards through `onMoveToSecure`. No store, no crypto. |
| App | `AppDelegate.moveToSecure(rowID:)` | the clock + TTL policy (`settings.categoryTTLs[.credential]` from now), the store call, the search-index drop, the one log line, the panel reload. |
| Store | `ClipStore.reclassifyAsCredential(id:credentialExpiresAt:)` | the one atomic write, the one-way guard, the unpinned-only `expires_at` recompute. Returns `Bool`. |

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
        Clock["expiresAt = categoryTTLs[.credential] from now"]
        OnChange["on changed: searchIndex.remove · appLog.info security · refreshPanelIfNeeded"]
        Wire --> Clock --> OnChange
    end

    subgraph Core["CopyNestCore · Storage"]
        direction TB
        Store["ClipStore.reclassifyAsCredential (one write txn)"]
        OneWay["one-way guard: gone -> false · already .credential -> false"]
        Update["UPDATE primary_type=credential + expires_at (unpinned); crypto columns untouched"]
        Store --> OneWay --> Update
    end

    Guards -->|"onMoveToSecure closure"| Wire
    Clock -->|"await"| Store
    Update -->|"returns true"| OnChange
    OnChange -->|"reload"| Gates["primary_type == .credential gates: mask · Touch-ID reveal/paste/copy · ConcealedType"]
```

## The ui-17 UI layer (two surfaces, one intent)

feature-14 shipped the engine and a single VM intent. ui-17 is the thin UI over it: no
new store, crypto, or log path, only two ways to trigger the existing
`moveToSecure(rowID:)`.

- **Inline shield.** The active row's action cluster grows a `lock.shield` "Move to
  Secure" button, so the cluster reads Paste · Pin · Secure · Delete. Like the rest of
  the cluster it reads no content: a fixed symbol acting on the row id through a closure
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
| `expires_at` | credential category TTL from now, unpinned rows only | a freshly-secured clip must not outlive credential retention |
| `ciphertext`, `nonce`, `tag` | byte-identical | reclassify is not re-encryption |
| `content_hash` (HMAC) | byte-identical | the fingerprint is over payload bytes, not the category, so dedupe stays intact (no duplicate path, no confirmation oracle) |
| `key_id` | byte-identical | the same master key sealed the payload |

Because the payload bytes and the AAD are unchanged, the row still decrypts to its
original plaintext after the flip (`ClipStoreReclassifyTests` pins the crypto columns
byte-for-byte and re-decrypts through `pasteRequest`). This is the deliberate trade-off
of metadata-in-cleartext storage today: the category column is cleartext, so a secret
escalated after the fact is masked at every read gate, but its `primary_type` is not
itself encrypted until SQLCipher whole-DB encryption lands (see [[design]] §6.2).

## The search-index drop

The row was added to the in-memory search index as plaintext at capture (feature-03).
Flipping `primary_type` does not touch that index, so without an explicit drop the
now-secret text would stay matchable this session. Searching the secret's plaintext
would surface, and so confirm, the row: a confirmation-oracle leak. So the app calls
`searchIndex.remove(ids: [rowID])` on a confirmed change. This is the one consequence
that does not fall out of the `primary_type` gates on its own, alongside the
`expires_at` recompute, and it is the step the light plan missed. The index is
in-memory only and rebuilt on unlock, so the drop holds for the session and the row is
absent from the rebuilt index after a lock (it re-fetches masked, with no plaintext to
index).

## The credential-TTL recompute (from now)

The credential category TTL is counted from the reclassify moment, the same "from now"
rule as `setTTL` (ui-07). The app computes the absolute instant
(`settings.categoryTTLs[.credential]?.ttl().map { Date().addingTimeInterval($0) }`, nil
when the category is set to "forever") and hands the store a ready `Date?`. The store
never reads the wall clock, so its tests pass a fixed instant and stay deterministic.

The recompute applies to unpinned rows only. Pinning is the explicit "keep past TTL"
override (purge ignores pinned rows anyway), so a pinned row keeps its existing
`expires_at` and only its category flips. A "forever" credential TTL clears `expires_at`
(NULL). The atomic single transaction matters here: the `primary_type` flip and the
`expires_at` write land together, so a concurrent reader never sees a half-secured row
(masked with the old long TTL, or the old category with a 60 s TTL).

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
| Credential-category TTL from now | the `expires_at` recompute (unpinned) | wired |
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
since the line fires only when the store returns `true`. The store UPDATE, the TTL
recompute, and the search-index drop log nothing further. Detail: [[logging-arch]].

## One-way (escalate, never un-mark)

The method only moves a row to `.credential`; it refuses an already-`.credential` row
(returns `false`). Reversibility would re-expose content the user deliberately
concealed, reopen the row to the search index and to plaintext previews, and run
against the concealed-by-default rule (CLAUDE.md §6). The one-way guard lives in both
the VM (so a surface can hide the action on a secret row) and the store (the authority,
so a raced double-invoke or a future caller cannot reset a secret's TTL or downgrade
it). Un-marking is a deliberate v1 follow-up, not built.

## No permission, no migration

On-device, no permission and no entitlement. `primary_type` and `expires_at` are both
already in the v1 `items` schema, so there is no migration and no new column. The
feature reuses `ClipStore`, `PrimaryType`, and the category-TTL map.

## Tests

| Test file | Pins |
|---|---|
| `ClipStoreReclassifyTests` | the row masks everywhere after reclassify; the crypto columns and `content_hash` are byte-identical and the payload still decrypts; pastes concealed; the unpinned TTL is recomputed from now and a pinned row keeps its override; one-way no-op on a credential / missing row; `captured_at` (and so the position) is kept |
| `HistoryPanelViewModelTests` | the intent forwards the id; no-ops when locked / already credential / gone; clears `revealedContent`; the now-secret content is no longer searchable through a store-backed `SearchIndex`; a real escalation emits exactly one metadata-only `security` line while a no-op emits none; ui-17: the `⌘.`/context-menu route reaches the one intent; the Secrets-filter follow (from a category pill to Secrets; All and Secrets left alone; a no-op never moves the filter) |
| `RowMenuModelTests` (ui-17) | a non-secret row offers a "Move to Secure" entry routing to `.moveToSecure`, glyphed `lock.shield`; an already-secret (credential or redacted) row hides it (the same `isSecretShaped` gate as the inline shield); the entry sits after Set TTL in the state section; it advertises no key hint |

---
*Generated: 2026-06-28*
*Based: Sources/CopyNestCore/Storage/ClipStore.swift, Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift, Sources/CopyNestApp/AppDelegate.swift, Tests/CopyNestCoreTests/ClipStoreReclassifyTests.swift, docs/plan/feature-14-move-to-secure-reclassify(-detailed).md*
*Prompt: Document the feature-14 Move to Secure in-place reclassify flow: the VM intent -> closure -> AppDelegate -> ClipStore seam, the no-re-encrypt rationale (AAD/HMAC/keyID), the search-index drop, the credential-TTL recompute, the one-way guard, and the metadata-only log line.*

*Updated: 2026-06-28*
*Based: ui-17 (HistoryRowView lock.shield button, RowMenuModel move-to-secure entry, HistoryPanelViewModel.moveToSecure filter-follow), Tests/CopyNestUITests/{HistoryPanelViewModelTests,RowMenuModelTests}.swift*
*Prompt: Add the ui-17 UI layer to the feature-14 arch doc: the two trigger surfaces (inline lock.shield + ⌘./context-menu entry, both non-secret rows only) and the Secrets-filter follow, noting they converge on the one VM intent (so still one security log line).*
