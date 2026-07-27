# UI 17 · Inline Move to Secure + Secrets-filter follow: detailed implementation plan

**Track:** UI  **Order:** 17  **Status:** Done* (2026-06-28; user live pass pending)  **Depends on:** U3 (the inline action cluster, shipped), U7 (the row menu, shipped), feature-14 (the reclassify engine + the `moveToSecure(rowID:)` intent, shipped at HEAD `be614e0`)
**Companion to:** `docs/plan/ui-17-inline-move-to-secure.md` (the light plan, the source for this expansion)

This expands the ui-17 light plan into a build-ready, TDD-ready plan against HEAD (`be614e0`, suite
**731**). One sentence frames it: **ui-17 is the surface on top of feature-14's reclassify engine: a
`lock.shield` button in the inline action cluster and a "Move to Secure" row-menu entry, both offered
only on non-secret rows and both routing to the already-shipped `HistoryPanelViewModel.moveToSecure(rowID:)`
intent, plus a one-line filter-follow inside that intent so a row secured while a non-Secrets category
filter is active stays on screen under the Secrets pill.** It adds NO store path, NO crypto path, and NO
new log line; its only new behavior is one published view-state change (`activeFilter`).

## Scope boundary (read this before touching a file)

feature-14 already shipped the engine and the intent. ui-17 is purely the two trigger surfaces plus the
filter-follow. Do not rebuild what is already green.

- **feature-14 (shipped) owns:** `ClipStore.reclassifyAsCredential(id:credentialExpiresAt:now:)` (one
  atomic metadata UPDATE, no re-encryption, one-way), `HistoryPanelViewModel.moveToSecure(rowID:)` (the
  guard on locked / already-credential / gone, the `revealedContent[rowID]` clear, the stale open
  detail/peek drop, and the forward to the injected `onMoveToSecure` closure), and
  `AppDelegate.moveToSecure(rowID:)` (the credential-TTL-from-now compute, the store write, the
  search-index drop, the single metadata-only `security` `AppLog` line, and the panel reload).
- **ui-17 (this plan) owns:** the inline `lock.shield` button in `HistoryRowView` + its
  `onMoveToSecureRow` closure wired in `HistoryPanelView`; the `RowMenuModel` "Move to Secure" entry +
  its `RowMenuAction.moveToSecure` case + the `performMenuAction` route; and the Secrets-filter-follow,
  a single `activeFilter = .credential` line added inside the existing `moveToSecure(rowID:)` intent.

When in doubt whether a change belongs here, ask: "is it a button, a menu row, or the `activeFilter`
view-state change?" If it touches the store, crypto, the TTL, the search index, or the log, it is
feature-14 and is already done.

## Current state at HEAD (verified, so the implementer reuses, not rebuilds)

Reading the shipped code corrects the light plan's remaining assumptions:

| Light plan assumed | Shipped reality at HEAD (`be614e0`) | Consequence for ui-17 |
|---|---|---|
| ui-17 wires `moveToSecure` | `HistoryPanelViewModel.moveToSecure(rowID:)` already exists, fully guarded, clearing `revealedContent` and the open detail/peek, forwarding to `onMoveToSecure` | ui-17 only CALLS it from the two surfaces and adds the filter-follow line inside it |
| The inline cluster is Paste · Pin · Delete (ui-03) | the cluster is `inlineActionCluster` in `HistoryRowView`: a leading reveal eye for secret-shaped rows, then Paste · Pin · Delete, each rendered through the shared `inlineActionButton(systemName:help:action:)` helper, all `.secondary` | ui-17 adds one more `inlineActionButton` (the shield), gated to non-secret rows, between Pin and Delete |
| The menu lists "secure store" as not-yet-modeled | `RowMenuModel.swift:73` documents secure-store among entries "not modeled at all: hidden, not disabled"; there is no `.moveToSecure` `RowMenuAction` case | ui-17 adds the entry to the model, the enum case, and the `performMenuAction` route, and updates that doc comment |
| Set `activeFilter = .credential` after the move | `moveToSecure` does NOT touch `activeFilter` today (verified: zero `activeFilter` references in the method) | ui-17 adds exactly one guarded `activeFilter = .credential` line |
| The shield "takes the accent hover, only Delete stays red" | the inline cluster renders every button identically: `.buttonStyle(.plain)`, `.foregroundStyle(.secondary)`, no red Delete | the shield matches the cluster (another `.secondary` `inlineActionButton`); the light plan's accent/red language does not match the shipped cluster, so ignore it (faithful-to-code) |

The two pure gates ui-17 reuses, never re-derives: `isSecretShaped(row)` (already public in
`HistoryPanelViewModel.swift`, the one predicate the eye, the paste gate, and the Open-URL visibility
all key off) decides whether the shield/menu entry is OFFERED; `maskedDisplay` keeps the secured row
masked after reload. ui-17 adds no second "is this a secret" predicate.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Panel/HistoryRowView.swift` | Add `var onMoveToSecureRow: () -> Void = {}` next to `onPinRow`/`onDeleteRow`; in `inlineActionCluster`, add one `inlineActionButton(systemName: "lock.shield", help: "Move to Secure", action: onMoveToSecureRow)` gated by `if !isSecretShaped(row)`, placed between the Pin and Delete buttons. |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | Wire `onMoveToSecureRow: { viewModel.moveToSecure(rowID: row.id) }` in the `HistoryRowView(...)` call (alongside `onPinRow:`/`onDeleteRow:`). |
| `Sources/CopyNestUI/Panel/RowMenuModel.swift` | Add `case moveToSecure` to `RowMenuAction`; add the "Move to Secure" entry to the pin/ttl section, gated `!isSecretShaped(row)`; update the line ~73 doc comment so "secure store" is no longer listed as unmodeled. |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | Two changes: add `case .moveToSecure: moveToSecure(rowID: rowID)` to `performMenuAction`; add the filter-follow line inside the existing `moveToSecure(rowID:)` intent. |
| `Tests/CopyNestUITests/RowMenuModelTests.swift` | The menu-entry matrix cases (§8). |
| `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` | The filter-follow cases + the `performMenuAction(.moveToSecure)` route case (§8). |
| `docs/feature-implementation.md` | Flip the ui-07 menu note: "Move to Secure" is now wired (shield + menu), not hidden; the row-action-menu count moves from "9 wired, 5 hidden" toward "10 wired, 4 hidden". |
| `docs/ui-design.md` §6.1 / §6.4 | Mark the inline shield and the menu entry SHIPPED; the §6.4 paragraph already describes the filter-follow, leave it. |
| `docs/plan/PROGRESS.md` | Add the ui-17 entry + the new suite count. |

`ClipStore`, `HistoryQuery`, `CryptoBox`, `PasteCoordinator`, `AppDelegate`, the search index, and the
TTL logic are **untouched**: every store/crypto/log/index effect is feature-14's and already green.

## 1. The inline shield button (`HistoryRowView`)

The cluster today (`inlineActionCluster`) renders, in order: a leading reveal eye **only** when
`isSecretShaped(row)`, then Paste, Pin, Delete, each via the shared helper. The eye and the shield are
mutually exclusive by construction: the eye shows only for secret-shaped rows, the shield only for
non-secret rows, so the cluster never shows both. ui-17 inserts the shield between Pin and Delete:

```swift
inlineActionButton(systemName: row.pinned ? "pin.slash" : "pin",
                   help: row.pinned ? "Unpin" : "Pin",
                   action: onPinRow)
// ui-17: escalate a non-secret row to the Secrets category. Offered only when the row is NOT already
// secret-shaped (a credential/redacted row has nothing to escalate); the SAME isSecretShaped gate the
// reveal eye and the menu entry read, so the three can't drift on what counts as a secret. The button
// reads no content: it renders a fixed symbol and acts on the row id through the closure.
if !isSecretShaped(row) {
    inlineActionButton(systemName: "lock.shield", help: "Move to Secure", action: onMoveToSecureRow)
}
inlineActionButton(systemName: "trash", help: "Delete", action: onDeleteRow)
```

Decisions, pinned:

- **SF Symbol:** `lock.shield` (matches the menu entry below and the §6.1/§6.4 mockups). A filled
  variant is not used; the cluster's other glyphs are outline, so `lock.shield` keeps the row visually
  even.
- **Placement:** between Pin and Delete, so the destructive Delete stays the trailing edge of the
  cluster (Paste · Pin · Secure · Delete for a non-secret row; Eye · Paste · Pin · Delete for a secret
  row, where the shield is absent).
- **Styling:** the shared `inlineActionButton` helper only (`.buttonStyle(.plain)`,
  `.foregroundStyle(.secondary)`, 12 pt, 22x22 hit frame). No bespoke color, no accent, no red. The
  light plan's "accent hover / only Delete stays red" describes a design that the shipped cluster does
  not implement; matching the cluster (uniform `.secondary`) is the faithful choice and keeps the diff
  to one `if`.
- **Accessibility / tooltip:** `help: "Move to Secure"`, exactly as the cluster's other buttons label
  themselves; SwiftUI surfaces `.help` to VoiceOver, so the shield reads "Move to Secure" without a
  separate `.accessibilityLabel` (consistent with Paste/Pin/Delete, which set none).
- **Confirmation:** none. The action is one-way and security-positive (it can only ADD protection), so
  an "are you sure?" sheet adds friction to a protective action with no destructive downside. State this
  so the implementer does not add a dialog.
- **Undo:** none, and out of scope. Un-marking a secret would re-expose concealed content and reopen it
  to plaintext previews and the search index; feature-14's store guard is one-way, and "secret back to
  normal" is a deliberate v1 follow-up (`docs/design.md` §6.3). The shield therefore offers no undo
  affordance.

Wiring (`HistoryPanelView`, the single `HistoryRowView(...)` call site), mirroring `onPinRow:`/`onDeleteRow:`:

```swift
onPinRow: { viewModel.togglePin(rowID: row.id) },
onDeleteRow: { viewModel.delete(rowID: row.id) },
onMoveToSecureRow: { viewModel.moveToSecure(rowID: row.id) },
```

The closure passes only `row.id`; the button never reads `row.preview`, so a masked row stays masked
even if a future caller offered the shield by mistake (the VM guard would no-op it anyway).

## 2. The menu entry (`RowMenuModel` + `RowMenuAction` + `performMenuAction`)

The ⌃click/right-click `.contextMenu` and the ⌘. NSMenu render the SAME `RowMenuModel.sections(...)`, so
adding the entry to the model wires both surfaces at once. Three small edits:

**(a) The enum case** (`RowMenuModel.swift`, the `RowMenuAction` enum):

```swift
case moveToSecure   // feature-14 reclassify; ui-17 surface
```

**(b) The entry**, added to the existing pin/ttl section, gated to non-secret rows. A credential or
redacted row has nothing to escalate, so the entry is hidden (not disabled), the same hidden-not-disabled
rule the transform and Open-URL entries follow, and the same `isSecretShaped(row)` gate:

```swift
var stateSection: [RowMenuEntry] = [
    RowMenuEntry(id: "pin", title: row.pinned ? "Unpin" : "Pin",
                 systemImage: row.pinned ? "pin.slash" : "pin", action: .togglePin),
    RowMenuEntry(id: "ttl", title: "Set TTL", systemImage: "timer", submenu: /* unchanged */)
]
// ui-17: escalate to the Secrets category. Offered only for a non-secret row (an already-secret row
// can't be escalated again); the same isSecretShaped gate as the inline shield, so the menu and the
// cluster never disagree. No keyHint: there is no global hotkey for this, and the no-dead-hints rule
// forbids advertising a key that does nothing.
if !isSecretShaped(row) {
    stateSection.append(RowMenuEntry(id: "move-to-secure", title: "Move to Secure",
                                     systemImage: "lock.shield", action: .moveToSecure))
}
sections.append(stateSection)
```

**Ordering:** the entry sits in the pin/ttl (item-state) section, after `ttl`, so the section id order
becomes `["pin", "ttl", "move-to-secure"]` for a non-secret row and stays `["pin", "ttl"]` for a secret
one. This matches the §6.4 ASCII mockup (Pin / Set TTL / Move to Secure grouped together, above the
Open-URL / info / delete groups). No `keyHint` and no `keyEquivalent` (decision above).

**(c) The route** (`HistoryPanelViewModel.performMenuAction`):

```swift
case .moveToSecure: moveToSecure(rowID: rowID)
```

`performMenuAction` already guards `!isLocked` at its top, and `moveToSecure` re-guards locked /
already-credential / gone, so the menu route inherits the same one-way safety as the shield. Both
surfaces converge on the one intent.

**Doc-comment update:** `RowMenuModel.swift` line ~73 lists "secure store" among entries "not modeled at
all"; drop it from that list (it is now modeled). The remaining unmodeled set is tags, edit, and
save-to-file.

## 3. The Secrets-filter-follow (the distinctive UX, the only new behavior)

This is the one piece of new logic ui-17 adds, and it lives inside the existing `moveToSecure(rowID:)`
intent so both surfaces get it from one place.

**The exact behavior (from the light plan, pinned):**

- **Trigger:** a real escalation through `moveToSecure(rowID:)` (the same call the shield and the menu
  make). It runs only AFTER the existing guard passes (not locked, the row exists in `allRows`, the row
  is not already `.credential`), so a no-op move never moves the filter.
- **Rule:** if `activeFilter` is neither `.all` nor `.credential`, set `activeFilter = .credential`. If
  it is already `.all` (the row stays visible regardless) or `.credential` (the secured row will appear
  there after the reload), leave the filter untouched.
- **Why:** when the user is viewing a specific non-Secrets category (Text / Links / Images / Code /
  Personal) and secures a row in it, the reload re-fetches that row as `.credential`, which the current
  filter would exclude, so the row would silently vanish. Following the filter to Secrets keeps the
  just-secured row on screen and shows the user where it went.

The added lines (the rest of the method is feature-14's, shown for placement):

```swift
public func moveToSecure(rowID: UUID) {
    guard !isLocked,
          let row = allRows.first(where: { $0.id == rowID }),
          row.primaryType != .credential
    else { return }
    revealedContent[rowID] = nil
    if selectedID == rowID || peekedID == rowID {
        detailTask?.cancel(); detailTask = nil; detail = nil
    }
    // ui-17 filter-follow: keep the just-secured row on screen. From a specific non-Secrets category
    // the reload would file it under Secrets and the current filter would hide it, so switch to the
    // Secrets pill. From All (still visible) or Secrets (where it lands) leave the filter alone. A
    // pure view-state change: it only re-selects which rows show, never reveals masked content.
    if activeFilter != .all && activeFilter != .credential {
        activeFilter = .credential
    }
    onMoveToSecure(rowID)
}
```

**The seam, and why it is testable:** `activeFilter` is a published property; the filter-follow is a
synchronous assignment to it inside the intent. A unit test asserts the STATE TRANSITION
(`vm.activeFilter` after the call) directly, with no view, no reload, and no clock. The resulting `rows`
recompute (driven by the `CombineLatest` sink and the async AppDelegate reload) is the shipped
`refilter()` pipeline and is not ui-17's to re-test.

**Known, accepted timing detail (document, do not "fix"):** setting `activeFilter = .credential`
synchronously triggers a refilter against the CURRENT `allRows`, where the row is still its old type, so
the row briefly leaves the visible set until the async `onMoveToSecure` → store write → `reload()` lands
it back as `.credential`. The window is sub-frame and the net effect is the intended follow (the row
ends up visible under Secrets). Setting the filter from the VM (synchronously, testably) is chosen over
setting it after the reload because the reload is a fire-and-forget AppDelegate `Task` the VM cannot
await, and the light plan asks for the filter to follow as part of the intent.

**No-op safety:** because the filter-follow sits after the guard, a locked VM, an unknown id, or an
already-`.credential` row returns before it, so the user's filter is never changed for a move that does
nothing. Pinned by a test (§8, the no-op-does-not-follow case).

## 4. The headless seam vs the live pass

What a unit test proves without a view, and what is pure SwiftUI rendering handed to the live pass:

| Concern | Unit-testable seam | Live pass |
|---|---|---|
| Shield offered only for non-secret rows | `isSecretShaped(row)` (public) returns false for text/link/image/code, true for `.credential`/redacted | the button actually appearing/disappearing in the cluster |
| Menu entry offered only for non-secret rows | `RowMenuModel.sections(for:isLocked:)` includes / omits the `move-to-secure` entry | the entry rendering in the `.contextMenu` and the ⌘. NSMenu |
| Both surfaces hit one intent | `performMenuAction(.moveToSecure, rowID:)` calls `moveToSecure`; the menu/shield route is one method | tapping the shield / picking the menu row in the real app |
| The filter-follow transition | `moveToSecure(rowID:)` sets `activeFilter` per the rule (and not on a no-op) | the row visibly moving to the Secrets pill after a reload |
| Button placement / symbol / styling | (not unit-tested) | the shield sits between Pin and Delete, reads `lock.shield`, matches the cluster |
| Shield closure → intent wiring | (review-verified against `onPinRow`/`onDeleteRow`) | the live tap |

The shield's visibility predicate and the menu's visibility predicate are the SAME pure
`isSecretShaped(row)`, so one set of predicate tests covers both surfaces' gating; the rendering of each
is the live pass.

## 5. feature-16 logging (ui-17 adds none)

ui-17 emits no log line. The reclassify already logs exactly one metadata-only `security` line,
`Reclassified a clip to Secret`, from `AppDelegate.moveToSecure` (feature-14), only on a real
escalation. Because the shield and the menu both route through the one `moveToSecure(rowID:)` →
`onMoveToSecure` path, there is exactly one line per escalation no matter which surface triggered it. The
filter-follow is a view-state change, not a settings write or a security action, so it logs nothing. Do
not add a log line in the shield handler, the menu route, or the filter-follow, or the escalation would
double-log.

## 6. Security / invariants (CLAUDE.md §6)

- **No store path, no crypto path.** ui-17 is two trigger surfaces plus one `activeFilter` assignment.
  Every store write, TTL recompute, search-index drop, ConcealedType stamping, and log line is
  feature-14's and already green. ui-17 calls `moveToSecure(rowID:)` and nothing lower.
- **Escalate only, never downgrade.** The shield and the menu entry only route to the one-way intent;
  there is no un-mark affordance. Both are hidden on already-secret rows (the `isSecretShaped` gate), so
  a secret is never even offered a "re-secure"; the store's one-way guard remains the authority behind
  it (defense in depth, visibility is not the boundary).
- **The filter-follow reveals nothing.** Setting `activeFilter = .credential` only changes WHICH rows
  are visible. The secured row renders through the existing `maskedDisplay` gate (empty preview →
  blocks); the follow never decrypts, never reads `row.preview`, and never un-masks. The row appears
  under Secrets already masked.
- **No content read on the trigger path.** The shield closure and the menu route pass only `row.id`; the
  intent looks the row up in `allRows` for its type but never touches its preview or payload.
- **No content logged.** ui-17 adds no log line at all (the one existing line is metadata-only,
  feature-14's).
- **Core stays UI-free.** All ui-17 edits are in `CopyNestUI` (the row view, the panel view, the menu
  model, the view model). No `CopyNestCore` file changes.

## 7. Non-goals (explicit)

- **No un-mark / no reversibility.** Secret back to normal is a v1 follow-up, not this plan.
- **No confirmation dialog and no undo.** The action is one-way and protective (decision in §1).
- **No keyboard shortcut for Move to Secure.** The menu entry carries no `keyHint`/`keyEquivalent` (no
  global binding exists; the no-dead-hints rule forbids advertising one).
- **No store/TTL/index/log work.** All shipped in feature-14.
- **No row reordering.** The secured row keeps its position; `recent` sorts by `pinned, captured_at`,
  neither of which the reclassify changes (feature-14, already proven).

## 8. Test plan (TDD order, security first)

XCTest, UI target. Menu-model cases ride `RowMenuModelTests` (its `makeRow`/`ids`/`entry` helpers, no
SwiftUI). VM cases ride `HistoryPanelViewModelTests` (`makeViewModelWithStore` closure spies +
`insertTextItem`). The shield's pure visibility predicate is `isSecretShaped`, asserted directly. Write
the failing tests first; security-relevant cases are flagged.

### Menu model (`RowMenuModelTests`)

| # | Test | Pins | Security |
|---|---|---|---|
| 1 | `testNonSecretRowOffersMoveToSecure` | a text row's sections contain a `move-to-secure` entry with `title == "Move to Secure"`, `systemImage == "lock.shield"`, `action == .moveToSecure`. | no |
| 2 | `testSecretShapedRowHidesMoveToSecure` | a `.credential` row AND a redacted row both omit the `move-to-secure` entry (an already-secret row is never offered the escalate). | **yes** |
| 3 | `testMoveToSecureSitsInStateSectionAfterTTL` | for a non-secret row the section ids are `["pin", "ttl", "move-to-secure"]` (placement + ordering); a secret row's state section stays `["pin", "ttl"]`. | no |
| 4 | `testMoveToSecureHasNoKeyHint` | the `move-to-secure` entry's `keyHint == nil` (no dead hint). | no |

### The VM route + the filter-follow (`HistoryPanelViewModelTests`)

| # | Test | Pins | Security |
|---|---|---|---|
| 5 | `testPerformMenuActionMoveToSecureRoutesToIntent` | `performMenuAction(.moveToSecure, rowID:)` on a non-secret row fires `onMoveToSecure` with exactly that id (the menu and the shield reach the one intent). | no |
| 6 | `testMoveToSecureFollowsFilterToSecretsFromCategory` (the distinctive UX) | with `activeFilter == .text` and a non-secret text row, `moveToSecure(rowID:)` sets `activeFilter == .credential`. | no |
| 7 | `testMoveToSecureLeavesAllFilterUnchanged` | with `activeFilter == .all`, `moveToSecure(rowID:)` leaves it `.all` (the row stays visible under All). | no |
| 8 | `testMoveToSecureLeavesSecretsFilterUnchanged` | with `activeFilter == .credential`, `moveToSecure(rowID:)` leaves it `.credential` (the row lands there on reload). | no |
| 9 | `testMoveToSecureDoesNotFollowFilterOnNoOp` | with `activeFilter == .text`: a locked VM, an already-`.credential` row, and an unknown id each leave `activeFilter == .text` AND fire no `onMoveToSecure` (the follow runs only on a real escalation). | **yes** |

### The shield visibility predicate (pure, shared with the menu)

| # | Test | Pins | Security |
|---|---|---|---|
| 10 | `testShieldPredicateShownForNonSecretRows` | `isSecretShaped(row) == false` for text/link/image/code rows (the shield is offered). | no |
| 11 | `testShieldPredicateHiddenForSecretRows` | `isSecretShaped(row) == true` for a `.credential` row and a redacted row (the shield is hidden, never offered on a secret). | **yes** |

What is NOT a new test, because feature-14 already covers it (reuse, do not duplicate):
`testMoveToSecureForwardsRowID` (the shield/menu both forward the id), `testMoveToSecureNoOpsWhenLocked
OrAlreadyCredentialOrGone`, `testMoveToSecureClearsRevealedContent`, the open-detail/peek clears,
`testReclassifiedContentIsNoLongerSearchable`, and `testReclassifyLogsMetadataOnlySecurityLine`. ui-17
adds no second copy of these.

The shield closure → intent wiring in `HistoryPanelView` and the actual button/menu rendering are pure
SwiftUI plumbing (identical in shape to `onPinRow`/`onDeleteRow`) and are review-verified + handed to the
live pass, not unit-tested.

**Suite estimate:** baseline **731** at HEAD `be614e0`; this adds the 11 cases above (some fold multiple
assertions), netting roughly **+9 to +11**, so expect **~740**. Green is the bar; the exact figure may
shift by a case or two.

## 9. Done-when (concrete, each test- or step-checkable)

- [ ] **A `lock.shield` button appears in the inline cluster on a non-secret active row, between Pin and
      Delete, and is absent on an already-secret row.** *Verify:* tests 10, 11 (the predicate) + the
      live cluster render.
- [ ] **The shield routes to `moveToSecure(rowID:)`** (the same intent the menu uses), so the row
      reclassifies in place and masks through the existing gates. *Verify:* feature-14's
      `testMoveToSecureForwardsRowID` + the live tap.
- [ ] **A "Move to Secure" menu entry shows in both menu surfaces for non-secret rows, omitted on secret
      rows, sitting after Set TTL in the state section, with no key hint.** *Verify:* tests 1-4.
- [ ] **Picking the menu entry routes to the one intent.** *Verify:* test 5.
- [ ] **From a non-All/non-Secrets filter the panel follows to Secrets and the row stays visible; from
      All or Secrets the filter is unchanged; a no-op move never changes the filter.** *Verify:* tests
      6-9.
- [ ] **ui-17 adds no store/crypto path and no new log line** (the one `security` line is feature-14's,
      one per escalation regardless of surface). *Verify:* the Security section + feature-14's
      `testReclassifyLogsMetadataOnlySecurityLine` (unchanged, still exactly one line).
- [ ] **Un-marking stays out of scope; no confirmation dialog and no undo were added.** *Verify:* code
      review (no new sheet, no reverse store call).
- [ ] **`swift build` (0 warnings) and `swift test` green (~740).**

## Security invariants (stated explicitly)

- **UI-only, no new data path.** Every ui-17 edit is in `CopyNestUI`; no store, crypto, TTL, index, or
  log code changes. The escalation's security properties are feature-14's, already proven.
- **Escalate only.** The shield and menu route to the one-way intent and are hidden on secret rows; there
  is no downgrade affordance anywhere.
- **The filter-follow is a view change.** It re-selects visible rows only; it never decrypts, un-masks,
  reads a preview, or logs. The secured row appears under Secrets already masked.
- **One log line per escalation, no content.** ui-17 adds none; feature-14's single metadata-only
  `security` line stays the whole record, with both surfaces converging on one intent.

---
*Generated: 2026-06-28*
*Based: docs/plan/ui-17-inline-move-to-secure.md (source light plan), docs/plan/feature-14-move-to-secure-reclassify-detailed.md (the shipped engine), docs/plan/ui-13-permissions-settings-detailed.md (format/voice model), docs/ui-design.md §6.1/§6.4, docs/feature-implementation.md (ui-07 row menu), CLAUDE.md §6, docs/plan/PROGRESS.md (suite 731, feature-14 done), source at HEAD be614e0: Sources/CopyNestUI/Panel/{HistoryRowView,HistoryPanelView,RowMenuModel,RowMenuPresenter,HistoryPanelViewModel}.swift, Sources/CopyNestUI/Components/CategoryPill.swift, Sources/CopyNestApp/AppDelegate.swift (moveToSecure wiring), Tests/CopyNestUITests/{RowMenuModelTests,HistoryPanelViewModelTests}.swift*
*Prompt: Expand the ui-17 light plan into an implementation-ready TDD plan: the inline lock.shield button (placement, symbol, gating to non-secret rows, no confirm/undo), the un-hidden RowMenuModel "Move to Secure" entry + RowMenuAction case + performMenuAction route, the Secrets-filter-follow as one guarded activeFilter line inside the shipped moveToSecure intent (trigger, rule, the testable VM seam), the headless predicate/route/transition tests vs the live render, no new store/crypto path, no new log line.*
