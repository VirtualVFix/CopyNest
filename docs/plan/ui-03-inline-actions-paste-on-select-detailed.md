# UI 03 · Inline actions + paste-on-select: detailed implementation plan

**Track:** UI  **Order:** 3  **Status:** Done (2026-06-09)  **Depends on:** ui-01 (view settings), infra-02 (panel paste wiring)
**Companion to:** `docs/plan/ui-03-inline-actions-paste-on-select.md` (scope + done-criteria)

This is the implementation-ready plan. It names the exact files, the new view-model
methods and app callbacks, the row layout for the inline buttons, the gesture
precedence that keeps a button tap from falling through to the row body, and the
testable seam so the build can happen with no guesswork. Two behaviors ship here,
and they ship to **different depths on purpose**:

1. **Inline actions, full ship.** The `inlineActions` toggle goes live, and the
   selected/hovered row grows **Paste · Pin · Delete** controls that act on the row
   without opening a menu.
2. **Paste-on-select, logic only (toggles stay dormant).** The body-tap branch
   that pastes-and-closes when `pasteOnSelect && !previewPaneEnabled` is wired and
   unit-tested now, but the `Paste on select` and `Show preview pane` toggles stay
   disabled until ui-05 lands the preview pane (the only thing that makes
   `previewPaneEnabled == false` reachable). See "The paste-on-select split" for why.

No new reads, no decrypt surface, no entitlements. Pin and Delete are store
mutations through methods that already exist (`ClipStore.setPinned`,
`ClipStore.delete`); inline Paste reuses infra-02's secure decrypt-and-place path.
The mask gate that keeps secrets off-screen is untouched, and the inline buttons act
on a row **id** only, never on `row.preview`.

## Overview

ui-01 added the six view-settings fields to `AppSettings`
(`Sources/CopyNestCore/Models/Settings.swift:31-36`, defaults at `158-163`:
`inlineActions` true, `pasteOnSelect` false, `previewPaneEnabled` true), persisted
and synced, with the controls in `ViewSettingsControls`
(`Sources/CopyNestUI/Settings/SettingsView.swift:49-68`). `inlineActions`,
`pasteOnSelect`, and `previewPaneEnabled` currently sit inside the
`.disabled(true)` `Group` (`SettingsView.swift:58-64`) because their features
hadn't shipped. **Do not re-add any of those fields.**

infra-02 gave the panel its paste path: the VM holds an `onPaste: (UUID, Bool) -> Void`
callback (`HistoryPanelViewModel.swift:31`), `AppDelegate.openPanel()` supplies it
(`AppDelegate.swift:155`), and `AppDelegate.paste(rowID:asPlainText:)`
(`AppDelegate.swift:169-181`) is the template every store-touching action mirrors:
`Task { … await store/coordinator op …; self?.panel?.hide()/refresh }`.
`refreshPanelIfNeeded()` (`AppDelegate.swift:183-186`) reloads an open panel.

ui-04 just relaid the row. The current row is an `HStack(alignment: .top, spacing: 10)`
of `selectionIndicator` → `quickNumberBadge` → `typeIndicatorView` → `primaryColumn`
→ `Spacer` → `trailingMeta` (`HistoryRowView.swift:29-41`), with
`.contentShape(Rectangle())` already on the row so the whole row is hit-testable.
The selection accent is the leading 3pt `Rectangle` (`selectionIndicator`,
`HistoryRowView.swift:61-65`); the byte-size sits in `trailingMeta`
(`HistoryRowView.swift:176-184`). Inline actions slot in next to `trailingMeta`.

ui-03 does four things across `CopyNestUI` and `CopyNestApp`:

1. **VM:** add `togglePin(rowID:)` and `delete(rowID:)` (mirroring `pasteSelected`),
   plus two new callbacks `onPin: (UUID) -> Void` and `onDelete: (UUID) -> Void`
   (mirroring `onPaste`), and a small pure decision helper
   `tapAction(for:)` that returns `.paste` or `.select` from the two bools so the
   paste-on-select branch is unit-testable without a view.
2. **AppDelegate:** supply `onPin`/`onDelete` in `openPanel()`, and add
   `pin(rowID:pinned:)` / `delete(rowID:)` handlers that mirror `paste`: a `Task`
   that calls the store mutator then `refreshPanelIfNeeded()` (neither closes the
   panel).
3. **HistoryRowView + HistoryPanelView:** render the inline action cluster on the
   selected/hovered row when `inlineActions` is on, with the gesture precedence that
   stops a button tap from triggering the row-body tap; route the body tap through
   the VM's `tapAction(for:)` decision so a body click pastes-and-closes in
   paste-on-select mode and only selects otherwise.
4. **Settings:** move the **Inline row actions** toggle out of the `.disabled(true)`
   group (it now drives a real render); leave `Paste on select` and `Show preview
   pane` disabled (their live effect needs ui-05); update the explanatory comment.

Two facts shape the design:

- **Gesture precedence is the real footgun.** A SwiftUI `Button` placed inside a
  view that itself carries `.onTapGesture` can let the tap fall through to the row
  body. The plan is explicit about hit-testing so a Pin/Delete press never also
  selects-or-pastes the row, and the inline Paste press pastes-and-closes exactly
  once. See "Gesture precedence".
- **Testability lives in the VM, not the view body.** The button handlers are thin
  calls to `togglePin`/`delete`/`pasteSelected`, and the paste-on-select decision is
  a pure function (`tapAction(for:)`). Tests reach all of it through
  `@testable import CopyNestUI` over an in-memory `ClipStore`, the way
  `HistoryPanelViewModelTests` already does; the view itself is verified live.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | Add `onPin`/`onDelete` callbacks (init params, defaulted no-op like `onPaste`). Add `togglePin(rowID:)` (looks up the row, calls `onPin`), `delete(rowID:)` (calls `onDelete`), and `pasteRow(id:asPlainText:)` for the inline Paste button. Add the pure `tapAction(for rowID:) -> RowTapAction` decision used by the body tap. Keep `@MainActor`; callbacks `Sendable`-clean. |
| `Sources/CopyNestUI/Panel/HistoryRowView.swift` | Add an `inlineActions: Bool` property and a `@State private var isHovered`. Add an `inlineActionCluster` (Paste · Pin · Delete) rendered before/with `trailingMeta` when `inlineActions && (isSelected || isHovered)`. Each control is a `.plain` `Button` calling a closure the row receives; wire `.onHover`. The buttons consume their own hits so they don't fall through to the body tap. |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | Pass `inlineActions: viewModel.settings.inlineActions` and three action closures (`onPaste`/`onPin`/`onDelete` row callbacks → `viewModel.pasteRow(id:…)` / `viewModel.togglePin(rowID:)` / `viewModel.delete(rowID:)`) into `HistoryRowView`. Replace the bare `.onTapGesture { viewModel.select(row.id) }` (`HistoryPanelView.swift:163`) with a handler that consults `viewModel.tapAction(for: row.id)`: `.select` → `select`, `.paste` → `pasteRow(id:asPlainText:false)`. |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Move the **Inline row actions** `Toggle` out of the `.disabled(true)` `Group` so it's interactive. Leave `Show preview pane`, `Quick-strip mode`, `Paste on select` disabled. Update the comment at `SettingsView.swift:44-48` to record that inline actions ship (ui-03) while paste-on-select + preview pane stay dormant pending ui-05. |
| `Sources/CopyNestApp/AppDelegate.swift` | In `openPanel()` (`AppDelegate.swift:150-156`) pass `onPin:` and `onDelete:` alongside `onPaste:`. Add `pin(rowID:pinned:)` and `delete(rowID:)` private handlers mirroring `paste`: a `Task` that calls `store.setPinned(!current, id:)` / `store.delete(id:)` then `await refreshPanelIfNeeded()`. Neither hides the panel. |
| `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` | Add the VM-contract tests: `togglePin`/`delete` invoke the right callback with the id; `tapAction(for:)` matrix over the two bools; inline Paste routes through `onPaste`; selection repoints after a real delete+reload over an in-memory store. (See Test plan.) |

No new file is needed: the VM additions sit beside the existing paste methods, and
the row's inline cluster is a few `private` computed properties on `HistoryRowView`.
The store mutators (`delete`, `setPinned`) and the cascade already exist in
`CopyNestCore` and are covered by Core tests; ui-03 wires to them, it doesn't build
them.

## The inline-actions UI design

### Where the cluster sits

The inline cluster lives at the **trailing edge** of the row, sharing the trailing
zone with the byte-size `trailingMeta`. The row's `HStack` today ends with
`Spacer(minLength: 0)` then `trailingMeta` (`HistoryRowView.swift:35-37`). The
cluster goes **between** the `Spacer` and `trailingMeta`, so on a selected row you
read left-to-right:

```
[accent ▌] [ 1 ] [T]  "preview text…"        [⏎] [⤴] [🗑]   1.2 KB
 selection  quick type   primaryColumn          inline        trailingMeta
 indicator  number indicator                    cluster       (byte size)
```

Rationale for trailing placement: the leading columns (selection accent, quick
number, type indicator) are ui-02/ui-04 territory and column-aligned down the whole
list; dropping buttons there would shove the preview text and break that alignment.
The trailing zone already varies per row (byte size only) and is the natural home
for affordances that appear only on the active row. The byte-size stays visible
(it's small and informational); the buttons sit just inboard of it.

### Reveal rule: selected OR hovered

```swift
// HistoryRowView
@State private var isHovered = false
// …
.onHover { isHovered = $0 }
```

Render the cluster when `inlineActions && (isSelected || isHovered)`. Selected
covers the keyboard-driven path (the selected row always shows its actions, matching
the mockup's "Paste · Pin · Delete on the selected row", `feature-implementation.md:337`);
hover covers the mouse user gliding down the list without clicking. When neither,
the cluster is absent and the byte-size sits where it does today, so a resting list
looks exactly like ui-04's. Keep the `trailingMeta` byte-size mounted in both states
so the row width doesn't jump when the cluster appears; the cluster expands inboard
of it.

Do **not** animate aggressively. A `.opacity` transition or none at all is fine; a
sliding insert risks layout jitter in the `LazyVStack`. Recommendation: no
animation in the first pass (matches the rest of the panel), revisit as polish.

### The three controls (SF Symbols + actions)

A trailing `HStack(spacing: 8)` of three borderless buttons, each a fixed small
square so the cluster width is stable:

| Action | SF Symbol | `.help` tooltip | Handler | Closes panel? |
|---|---|---|---|---|
| Paste | `arrow.right.doc.on.clipboard` (fallback `doc.on.clipboard`) | "Paste" | row's `onPaste` closure → `viewModel.pasteRow(id:asPlainText:false)` | **Yes** (the paste path hides it, infra-02) |
| Pin / Unpin | `row.pinned ? "pin.slash" : "pin"` | `row.pinned ? "Unpin" : "Pin"` | row's `onPin` closure → `viewModel.togglePin(rowID:)` | No |
| Delete | `trash` | "Delete" | row's `onDelete` closure → `viewModel.delete(rowID:)` | No |

Each button:

```swift
Button { action() } label: {
    Image(systemName: symbol)
        .font(.system(size: 12))
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())   // the whole 22×22 square is the hit area
}
.buttonStyle(.plain)
.help(tooltip)
```

Notes:

- The pin glyph reflects state (`pin` vs `pin.slash`) so the same control toggles;
  the row already carries `row.pinned`, and after a toggle the panel reloads
  (`refreshPanelIfNeeded`) so the new `HistoryRow.pinned` flows back and the glyph
  flips. No local VM mutation of `rows` is needed.
- Delete uses `trash` (the genre convention) and, per the decision below, deletes
  **instantly** with no per-row confirm dialog.
- Tint: keep the Paste/Pin glyphs `.secondary`/default; the Delete glyph can be
  `.secondary` at rest and is fine left untinted (a red trash on every active row
  reads as alarming). No color is load-bearing here.

The cluster reads no content. It renders three fixed symbols and acts on `row.id`;
it never touches `row.preview`, so a credential row's masked `▓▓▓` is unaffected and
the buttons act on it like any row (pin/delete/paste, paste re-stamping ConcealedType
via infra-02).

### Gesture precedence (the footgun, handled)

The row carries `.contentShape(Rectangle())` and the **list** attaches
`.onTapGesture { viewModel.select(row.id) }` to the whole `HistoryRowView`
(`HistoryPanelView.swift:163`). A naive nested `Button` can still let its tap fall
through to that row-level gesture, so a Pin press would also select (harmless) or, in
paste-on-select mode, also **paste** (not harmless: a Delete press that also pastes,
or a Pin press that also closes the panel, is wrong).

The fix, in order of what the plan relies on:

1. **`Button` with `.buttonStyle(.plain)` and an explicit `.contentShape` on the
   label.** A real `Button` consumes the tap on its own hit area; `.plain` keeps the
   look minimal while staying a true button (not an `.onTapGesture` we'd have to
   de-conflict). The `.contentShape(Rectangle())` on the label makes the entire
   22×22 square claim the hit, so there's no transparent gap that leaks the tap to
   the row body.
2. **Order matters in SwiftUI's tap resolution: child gestures win.** The buttons
   are children of the row; SwiftUI delivers the tap to the innermost view that
   handles it. With concrete `Button`s (not the row's single `.onTapGesture`), a hit
   inside a button is consumed there and does **not** propagate to the row's
   `.onTapGesture`. This is the documented behavior; the `.contentShape` in step 1 is
   what makes "inside a button" cover the whole visible glyph box.
3. **Belt-and-braces: `.simultaneousGesture` is NOT used.** Do not attach the
   select/paste behavior with `.simultaneousGesture` on the row, which by definition
   fires alongside the button. Keep the row body's behavior on `.onTapGesture` (a
   high-priority single-tap that the button children pre-empt within their bounds).

Concretely, the row exposes the inline behavior through plain closures passed from
the list (the buttons call those), and the **list** keeps the single row-body
`.onTapGesture`; the buttons sit inside the row and consume their own hits. The
done-criteria include a live-UI check that a Pin press does not close the panel and a
Delete press does not paste (the two observable proofs that precedence holds).

If, in live testing, a tap still leaks (some SwiftUI versions are fussy with
`.onTapGesture` on a container holding `Button`s), the fallback is to move the
row-body tap from a list-level `.onTapGesture` to a `.contentShape` +
`.onTapGesture` on the `primaryColumn`/background **excluding** the trailing cluster,
i.e. attach the body tap to the left/center region only. Recorded as the contingency
in "Risks / open questions"; the primary approach is the `Button`-consumes-hit one
above.

## The pin / delete wiring design

Mirror `paste` exactly. Three seams: a VM method, a VM callback, an AppDelegate
handler.

### View-model additions (`HistoryPanelViewModel.swift`)

```swift
/// Asks the app to pin/unpin a row. The app owns the store write + panel refresh.
/// No-op default for tests, like onPaste.
private let onPin: (UUID) -> Void
/// Asks the app to delete a row. The app owns the store write + panel refresh.
private let onDelete: (UUID) -> Void
```

added to `init` with `= { _ in }` defaults, set alongside `onPaste`.

```swift
/// Toggle a row's pinned state. We pass the id; the app reads the row's current
/// `pinned` (it owns the store) and writes the negation. Pin/unpin does NOT close
/// the panel, since the user often pins several in a row.
public func togglePin(rowID: UUID) {
    onPin(rowID)
}

/// Delete a row. Instant and irreversible (no undo); the app does the store delete
/// then reloads, which repoints the selection. Does NOT close the panel.
public func delete(rowID: UUID) {
    onDelete(rowID)
}

/// Paste a specific row by id (the inline Paste button). Routes through the same
/// secure onPaste path as ↩ / quick numbers; the app decrypts, places, and hides.
public func pasteRow(id: UUID, asPlainText: Bool) {
    onPaste(id, asPlainText)
}
```

Note the toggle decision sits in the **app**, not the VM: the VM's `rows` carry
`HistoryRow.pinned`, but the store is the source of truth and the app already owns
it, so `onPin(id)` + app-side `setPinned(!current, id:)` keeps one writer. (Reading
`row.pinned` in the VM to pass a Bool would work too, but it splits the read across
two layers; passing just the id and letting the app read-then-negate is the cleaner
single-writer shape and matches how `paste` passes only the id.)

The pure decision helper for paste-on-select:

```swift
public enum RowTapAction: Equatable { case select, paste }

/// What a click on the row BODY should do, given the view settings. Pastes only when
/// paste-on-select is on AND the preview pane is off (a body click can't both paste
/// and drive a master-detail preview). Otherwise it selects (today's behavior).
/// Pure function of `settings`, so it unit-tests without a view. `rowID` is accepted
/// for symmetry / future per-row rules; the v0.1 decision ignores it.
public func tapAction(for rowID: UUID) -> RowTapAction {
    (settings.pasteOnSelect && !settings.previewPaneEnabled) ? .paste : .select
}
```

### AppDelegate handlers (`AppDelegate.swift`)

In `openPanel()`, extend the VM construction:

```swift
let vm = HistoryPanelViewModel(
    query: query,
    settings: settings,
    onClose: { [weak self] in self?.panel?.hide() },
    onSettingsChange: { [weak self] in self?.update(settings: $0) },
    onPaste: { [weak self] id, asPlainText in self?.paste(rowID: id, asPlainText: asPlainText) },
    onPin: { [weak self] id in self?.pin(rowID: id) },
    onDelete: { [weak self] id in self?.delete(rowID: id) }
)
```

The two handlers, beside `paste` (`AppDelegate.swift:169-181`):

```swift
/// Toggle a row's pinned flag, then refresh the open panel so the inline pin glyph
/// and the pinned-DESC ordering update. Reads the row's current state from the query
/// (single writer of truth) so the VM never has to carry the toggle. Does not hide
/// the panel.
private func pin(rowID: UUID) {
    guard let store, let query = historyQuery else { return }
    Task { [weak self] in
        let current = (try? await query.isPinned(rowID)) ?? false
        try? await store.setPinned(!current, id: rowID)
        await self?.refreshPanelIfNeeded()
    }
}

/// Delete a row and its encrypted payload (FK ON DELETE CASCADE), then refresh the
/// open panel. Instant and irreversible (see the plan's delete decision). Does not
/// hide the panel; reload repoints the selection to the next sensible row.
private func delete(rowID: UUID) {
    guard let store else { return }
    Task { [weak self] in
        try? await store.delete(id: rowID)
        await self?.refreshPanelIfNeeded()
    }
}
```

`pin` needs the row's current pinned state. The cleanest source is a tiny read on
`HistoryQuery`. Add:

```swift
// HistoryQuery
/// The pinned flag for one row, for the toggle path. nil if the row is gone.
public func isPinned(_ id: UUID) async throws -> Bool? {
    try await dbQueue.read { db in
        try Bool.fetchOne(db, sql: "SELECT pinned FROM items WHERE id = ?", arguments: [id.uuidString])
    }
}
```

This is a metadata-only read (no payload, no decrypt), so it adds no content surface.
**Alternative considered:** pass `row.pinned` from the VM into `onPin` as a Bool
(`onPin: (UUID, Bool) -> Void`) and skip the query read. That avoids the extra query
method but splits the pinned read between the VM (which has the row) and the app
(which writes) and makes the callback shape diverge from `onPaste`. Recommendation:
**add `isPinned` and keep `onPin: (UUID) -> Void`**: single writer, callback
symmetry, and the read is trivial and decrypt-free. Flagged in "Risks / open
questions" if you'd rather pass the Bool.

`refreshPanelIfNeeded()` already calls `panelVM.reload()` when the panel is visible,
which re-runs `query.recent` and `refilter()`. `refilter()` (`HistoryPanelViewModel.swift:113-132`)
repoints `selectedID` to `working.first?.id` when the previously selected row is gone
(`:129-131`), so **delete naturally moves selection to the first visible row (or nil
on an empty list)** with no extra code. That is the "selection falls to the next
sensible row" behavior; it lands on `.first` (the newest / top-of-list), which is a
reasonable target after a delete. (Landing on the *next* row at the same index is a
nicer feel but needs index bookkeeping the current reload doesn't carry; `.first` is
the honest, already-true behavior and is what the test asserts. Noted as optional
polish.)

## The paste-on-select split (why the toggles stay dormant)

Paste-on-select ships as **logic, wired and tested, with the Settings toggles left
disabled**. The reason is a codebase rule already written into `ViewSettingsControls`:
*"Don't show a switch the user can flip that silently does nothing."*
(`SettingsView.swift:46-48`).

The behavior is `pasteOnSelect && !previewPaneEnabled`. Today `previewPaneEnabled`
defaults to **true** and there is **no UI path to turn it off** (the preview pane
itself doesn't render until ui-05, and its toggle is (and stays) disabled here.
So `!previewPaneEnabled` is never true in a shipping build, which means the
paste-on-select branch is **unreachable at runtime** even if `pasteOnSelect` were on.
Enabling the `Paste on select` toggle now would give the user a switch that provably
does nothing until ui-05, exactly the anti-pattern the rule forbids. Same for the
`Show preview pane` toggle: flipping it has no visible effect until the pane exists.

So the split is:

- **Ship now (ui-03):** `tapAction(for:)` decision in the VM, the body-tap handler in
  the list that consults it, and unit tests over the full two-bool matrix. The wiring
  is real and correct; it's just gated behind a setting combination the UI can't yet
  produce.
- **Defer to ui-05:** flipping `previewPaneEnabled` and `pasteOnSelect` to **enabled**
  in `ViewSettingsControls`, once turning the preview pane off is a reachable state
  and a body click in single-column mode has a defined, testable live behavior. ui-05
  owns making the toggles honest.

This keeps ui-03's surface truthful: **Inline row actions** becomes a live, effective
toggle (its feature ships), while **Paste on select** and **Show preview pane** stay
dimmed because their effect isn't reachable yet. Record this explicitly in the
`ViewSettingsControls` comment so the next session doesn't "fix" the disabled toggles
prematurely.

## The Settings change

In `ViewSettingsControls` (`SettingsView.swift:49-68`), pull **Inline row actions**
out of the `.disabled(true)` `Group` so it's interactive (it now drives a real
render), leaving the other three disabled:

```swift
Picker("Row density", selection: $settings.rowDensity) { … }     // ui-01/ui-04, live
Picker("Type indicator", selection: $settings.typeIndicator) { … } // ui-04, live
Toggle("Inline row actions", isOn: $settings.inlineActions)        // ui-03, NOW live
Group {
    Toggle("Show preview pane", isOn: $settings.previewPaneEnabled)   // ui-05
    Toggle("Quick-strip mode", isOn: $settings.quickStripMode)       // ui-06
    Toggle("Paste on select", isOn: $settings.pasteOnSelect)         // logic in ui-03, toggle in ui-05
}
.disabled(true)
```

Update the comment (`SettingsView.swift:44-48`) to:

> Row density (ui-01), Type indicator (ui-04), and Inline row actions (ui-03) are
> live. The rest stay disabled until their features land: preview pane (ui-05),
> quick-strip (ui-06). Paste-on-select's logic ships in ui-03 but its toggle (and
> the preview-pane toggle) stay disabled until ui-05 makes preview-off reachable;
> flipping them today would do nothing visible, and we don't show a switch that
> silently does nothing.

Live re-render is free, same as ui-04: the row reads `viewModel.settings`,
`viewModel` is `@ObservedObject`, `settings` is `@Published`. Flipping **Inline row
actions** in the popover or the View tab re-renders the open panel with the cluster
shown/hidden, no extra plumbing.

## Security invariants (stated explicitly)

- **No new read/decrypt surface.** Inline Paste reuses infra-02's
  `query.pasteRequest(for:)` → `PasteCoordinator` path verbatim (decrypt happens
  there, in memory, marked ConcealedType for secrets). Pin and Delete are pure
  metadata mutations (`UPDATE items SET pinned`, `DELETE FROM items`); `isPinned`
  reads one boolean column. None of them open a payload or render `row.preview`.
- **Delete removes the encrypted content.** The `payloads` table references `items`
  with `onDelete: .cascade` (`ClipStore.swift:47`) and GRDB runs with
  `PRAGMA foreign_keys = ON`, so `DELETE FROM items WHERE id = ?` cascades and the
  row's encrypted ciphertext rows go with it. v0.1 stores everything inline
  (CaptureCoordinator only emits `.inline`; `blob_path` is unused, `ClipStore.swift:110-123`),
  so no on-disk blob file is orphaned by a delete today. **Forward note:** when
  external `.blob` storage ships (feature-10 / large files), `delete` must also unlink
  the blob file on disk, since the FK cascade only removes the DB row, not the file.
  Out of scope here; flagged so the future implementer doesn't leave plaintext-ish
  blobs behind.
- **Pinning affects retention (low risk, noted).** Pinned rows are exempt from
  `enforceCapacity` (`pinned = 0` filter, `ClipStore.swift:145-155`) and from
  `deleteAll(preservePinned:)` (`ClipStore.swift:170-171`), and `purgeExpired` skips
  them (`ClipStore.swift:161-162`). So pinning a row opts it out of automatic
  cleanup/expiry until unpinned. Intended (pinning is "keep this"), but worth stating
  because a user pinning a credential keeps it past its TTL. No new risk beyond what
  pin already means; ui-03 just exposes the toggle on the row.
- **Inline buttons never surface content.** They render fixed SF Symbols and act on
  `row.id`. A credential row stays masked (`▓▓▓`) in every state; its buttons work
  like any row's (paste re-stamps ConcealedType, pin/delete are id-only). The mask
  gate (`HistoryRowView.content`, `HistoryRowView.swift:117-130`) is untouched.
- **Concurrency stays clean.** The VM is `@MainActor`; `togglePin`/`delete`/`pasteRow`
  just call `Sendable` `(UUID) -> Void` / `(UUID, Bool) -> Void` closures (no captured
  non-Sendable state), mirroring `onPaste`. The actual `async` store writes run in the
  AppDelegate `Task`s off the main actor (the store is an `actor`-safe `ClipStore`
  reached via `Sendable` ops), exactly like `paste`. No new isolation surface.
- **No new entitlement, nothing leaves the device.** Local store mutation + the
  existing paste path only.

## Test plan

XCTest, matching the suite. VM-contract tests go in
`Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` (extends the existing
`makeViewModel` over an in-memory `ClipStore` + `HistoryQuery`, `:26-35`). The
callbacks are plain closures and `tapAction(for:)` is a pure function, so the
contract tests need no view. The genuine store round-trip (delete cascades, selection
repoints) uses the same in-memory store the harness already builds; the
`ClipStoreTestCase` harness in `CopyNestCoreTests` (shared store/query/`insertTextItem`)
is the model for the integration-flavored case, adapted to the VM seam here.

### `HistoryPanelViewModelTests.swift` (added cases)

| # | Test | Intent | Assertions |
|---|---|---|---|
| 1 | `testTogglePinInvokesOnPinWithRowID` | Pin button reaches the app with the right id. | `onPin` fires once; captured id `== rowID`. |
| 2 | `testDeleteInvokesOnDeleteWithRowID` | Delete button reaches the app with the right id. | `onDelete` fires once; captured id `== rowID`. |
| 3 | `testInlinePasteRoutesThroughOnPaste` | Inline Paste uses the secure paste path, not a new one. | `pasteRow(id:asPlainText:false)` → `onPaste` fires with `(id, false)`. |
| 4 | `testTogglePinDoesNotPaste` | Pin/Delete are exceptions: they never paste or close. | calling `togglePin`/`delete` leaves `onPaste` and `onClose` un-fired. |
| 5 | `testTapActionPasteOnlyWhenPasteOnSelectAndPreviewOff` | The decision matrix, paste only in the one corner. | `pasteOnSelect=true, previewPaneEnabled=false` → `.paste`; the other three combinations → `.select`. |
| 6 | `testTapActionDefaultsToSelect` | The shipped defaults (paste-on-select off, preview on) select. | with `.default` settings, `tapAction(for:anyID) == .select`. |
| 7 | `testSelectionRepointsToFirstAfterDelete` | After a real delete + reload, selection lands on a sensible row. | insert 3 rows over the in-memory store via the AppDelegate-style handler (call `store.delete` then `vm.reload()`); the deleted id is gone from `rows`, and `selectedID` is a surviving row's id (`rows.first?.id`). |
| 8 | `testSelectionNilAfterDeletingLastRow` | Deleting the only row clears selection (no dangling id). | insert 1 row, select it, `store.delete` + `vm.reload()`; `rows.isEmpty` and `selectedID == nil`. |
| 9 | `testTogglePinThroughRealStoreFlipsPinned` *(integration)* | The pin handler's read-then-negate actually flips state. | insert a row (`pinned=false`); run the handler shape (`isPinned` → `setPinned(!current)`) then `query.recent`; the row is `pinned=true`; run again → `pinned=false`. |

Tests 1-6 are the required VM-contract set (callbacks fire with the id; the
paste-on-select decision matrix; inline Paste reuses `onPaste`; pin/delete don't
paste/close). 7-8 prove the selection-after-delete behavior the done-criterion names,
using the store the harness already builds. 9 is the optional integration case that
exercises `isPinned` + `setPinned` through a real in-memory store at the handler seam;
if the AppDelegate handler isn't reachable from the UI test target, drop to asserting
the `ClipStore.setPinned` round-trip directly (it's also covered by Core), and keep
1-8 at the callback-contract level, and note that the store mutation itself is covered by
`CopyNestCore` (cascade delete, `setPinned`).

**On the view itself.** The inline cluster's reveal-on-select/hover, the gesture
precedence (a Pin press doesn't close the panel; a Delete press doesn't paste), and
the toggle making the cluster appear/disappear have no headless assertion surface;
they're **live UI** (below), the way ui-04's bar render was. The VM tests cover the
logic the buttons and the body tap call into.

Run with `swift test` (or `make test`). The suite is currently 90 green
(`PROGRESS.md:269`); this adds ~9 tests in the UI target.

## Done-criteria checklist

Restated from `ui-03-inline-actions-paste-on-select.md` "Done when", each with how
it's verified:

- [ ] **Inline buttons act on the row without opening a menu.** Paste/Pin/Delete on
      the selected (and hovered) row call `pasteRow(id:)` / `togglePin(rowID:)` /
      `delete(rowID:)`. *Verify:* unit tests 1-4 (callbacks fire with the id; pin/delete
      don't paste); **live UI**: open the panel, select a row, click Pin (the pin glyph
      flips and the row jumps to the pinned-DESC top, panel stays open), click Delete
      (the row disappears, panel stays open, selection moves), click Paste (it pastes
      and the panel closes).
- [ ] **Pin/Delete are exceptions; only inline Paste (and a paste-on-select body click)
      closes.** *Verify:* unit test 4 (`onClose` un-fired by pin/delete); **live UI**:
      a Pin/Delete press leaves the panel open, a Paste press closes it. This is also
      the gesture-precedence proof (a button press does not trigger the body tap).
- [ ] **With preview off + paste-on-select on, a body click pastes and closes
      (logic).** `tapAction(for:)` returns `.paste` only in that corner; the list's
      body-tap handler routes `.paste` → `pasteRow(id:asPlainText:false)`. *Verify:*
      unit tests 5-6 (the matrix). **Live UI for this is deferred to ui-05** because
      preview-off isn't reachable until the pane ships; ui-03 ships the wired,
      unit-tested logic and the dormant toggles.
- [ ] **Inline row actions toggle is usable and effective.** Pulled out of the
      `.disabled(true)` group; flipping it shows/hides the cluster live. *Verify:* live
      UI: enable/disable in the popover or View tab, confirm the cluster appears/vanishes
      on the open panel.
- [ ] **Paste-on-select + preview-pane toggles stay dormant (and honestly so).** Both
      remain disabled; the comment records why. *Verify:* code review of
      `ViewSettingsControls` (toggles still in the `.disabled(true)` group, comment
      updated); no live no-op switch.
- [ ] **Delete removes the encrypted payload.** Cascade delete + inline-only storage.
      *Verify:* code review of the FK cascade (unchanged) + a Core test that after
      `delete(id:)` the row's `payloads` rows are gone; selection-after-delete unit
      tests 7-8.
- [ ] **No new read/decrypt surface; inline buttons never render content.** *Verify:*
      grep the diff for `pasteRequest`/`crypto.open`/`row.preview` in the new inline
      code; only the reused `onPaste` path touches decrypt; `isPinned` reads one
      boolean column; the cluster renders fixed symbols.
- [ ] **Helpers reachable from `Tests/CopyNestUITests` via `@testable`.**
      `togglePin`/`delete`/`pasteRow`/`tapAction` and `RowTapAction` are `public`/
      `internal`, not `private`. *Verify:* the new tests compile and run.
- [ ] **`swift build` and `swift test` green.**

## Risks / open questions

1. **Delete confirmation (the main product call).** Recommendation: **instant delete,
   no per-row confirm.** Rationale: it matches the genre (Maccy deletes on keypress; a
   modal per row is friction on the high-frequency path), and history is recoverable in
   spirit (the user can re-copy). The honest cost is **there is no undo**: a misclick
   on `trash` is gone. Mitigations considered and **not** taken in this pass: (a) a
   hold-to-confirm / second-click-to-confirm on the trash (adds state + a fiddly
   interaction), (b) a confirm **only for pinned rows** (pinned == "I meant to keep
   this", so deleting one is more likely a mistake; this one is cheap and defensible),
   (c) a brief "Undo" affordance after delete (nicer but needs a soft-delete/tombstone
   the store doesn't have). *My recommendation:* ship **instant delete** now; if you
   want one guard, take (b), a confirm only when `row.pinned`: it's a small branch and
   protects the rows the user explicitly kept. Tell me if you want (b), or a blanket
   confirm, or undo (which becomes its own small plan).

2. **`onPin` shape: pass the id and let the app read state, or pass the Bool.**
   Recommendation: **pass the id** (`onPin: (UUID) -> Void`) and add
   `HistoryQuery.isPinned` so the app is the single writer and the callback matches
   `onPaste`. The alternative (`onPin: (UUID, Bool)` carrying `row.pinned` from the VM)
   skips the tiny query read but splits the pinned read across VM and app. The read is
   one indexed boolean column, no decrypt. Flag if you'd rather avoid the extra query
   method and pass the Bool.

3. **Selection target after delete: `.first` vs same-index "next".** The current
   `reload`/`refilter` repoints a vanished selection to `working.first?.id` (the top of
   the list), which is what ships here and what tests 7-8 assert. A nicer feel is
   selecting the row that took the deleted one's *position* (so repeated Delete walks
   down the list). That needs index bookkeeping `reload` doesn't carry today.
   Recommendation: ship `.first` (already true, zero added code); treat same-index-next
   as optional polish. Flag if you want next-row-at-index mandated.

4. **Hover reveal vs selected-only.** Recommendation: **reveal on selected OR hovered**
   so mouse users see actions without clicking and keyboard users always see them on the
   active row. The lighter alternative is **selected-only** (no `.onHover`), which is
   simpler and avoids any hover-tracking cost in the `LazyVStack`, but mouse users then
   must click (and thus select, or paste in paste-on-select mode) before they can Pin/
   Delete. Awkward. I'd keep hover. Flag if you want selected-only for simplicity.

5. **Gesture-precedence contingency.** Primary approach: concrete `.plain` `Button`s
   with `.contentShape` consume their hits, so they pre-empt the row-body `.onTapGesture`.
   If live testing shows a tap still leaking to the body on some SwiftUI build, the
   fallback is to attach the body tap to the left/center region (the `primaryColumn` +
   background) **excluding** the trailing cluster, rather than the whole row. Recorded so
   the implementer has a known fix; not expected to be needed.

---
*Generated: 2026-06-09*
*Based: docs/plan/ui-03-inline-actions-paste-on-select.md, docs/plan/ui-04-row-density-type-indicator-detailed.md (format model), docs/feature-implementation.md §7 (panel-options table), docs/ui-design.md §11/§12, docs/plan/PROGRESS.md (ui-01/infra-02/ui-02/ui-04), CLAUDE.md §6/§7/§8, Sources/CopyNestUI/Panel/{HistoryPanelViewModel.swift,HistoryPanelView.swift,HistoryRowView.swift}, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestCore/Storage/{ClipStore.swift,HistoryQuery.swift}, Sources/CopyNestCore/Models/Settings.swift, Tests/CopyNestUITests/HistoryPanelViewModelTests.swift, Tests/CopyNestCoreTests/ClipStoreTestCase.swift*
*Prompt: Expand the ui-03 light plan into an implementation-ready plan: full-ship inline Paste·Pin·Delete (new VM methods + onPin/onDelete callbacks + AppDelegate handlers mirroring paste), the gesture-precedence approach that stops a button tap falling through to the row body, paste-on-select logic wired + tested with the toggles kept dormant pending ui-05, the cascade-delete security fact + forward blob note, and a VM-level test plan.*
