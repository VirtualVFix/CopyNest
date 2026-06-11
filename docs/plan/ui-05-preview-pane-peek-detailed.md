# UI 05 · Preview pane + Space peek: detailed implementation plan

**Track:** UI  **Order:** 8  **Status:** In progress  **Depends on:** ui-01 (view settings), feature-01 (decrypted preview), ui-06 (display-mode + resize seam), ui-03 (paste-on-select logic)
**Companion to:** `docs/plan/ui-05-preview-pane-peek.md` (scope + done-criteria)

This is the implementation-ready plan. It names the exact files, the new query read,
the detail-pane view, the Space-peek state, the arrow-key navigation the pane depends
on, the third window size, and the Settings change that finally turns on the two
dormant toggles. The centerpiece is a genuine **security fork**: the preview surface
can show either the short masked-safe `row.preview` (no new decrypt) or the FULL
decrypted text (a new decrypt-for-display surface). The recommendation, with the
mask-before-decrypt reasoning, is in "THE security decision" below.

One sentence frames the design intent: **the preview pane is a third *layout* of the
same panel window, reading the same masked data path, plus ONE narrowly-scoped, mask-
gated full-content read for non-secret rows.** Everything security-load-bearing (the
`maskedDisplay` gate from ui-06, the `shouldMaskPreview` gate from feature-01, the
decrypt-on-paste path from infra-02) is reused; the new code is a detail view, a peek
state, two pure VM nav methods, a width rule, and (if Option B) a single new query that
runs the mask gate *before* it decrypts.

## Overview

ui-01 added `settings.previewPaneEnabled` (default **true**) and
`settings.pasteOnSelect` (default **false**) to `AppSettings`
(`Sources/CopyNestCore/Models/Settings.swift:31,36`, defaults `:158,163`), persisted and
synced, with both toggles present in `ViewSettingsControls` but inside the
`.disabled(true)` `Group` (`SettingsView.swift:61-65`). **Do not re-add the fields.**

feature-01 made `HistoryRow.preview` a SHORT (≤140 char), single-line, masked-safe
snippet built by `HistoryQuery.previewText(...)` (`HistoryQuery.swift:180-223`). The
central invariant: `shouldMaskPreview(...)` (`:166-175`) runs **before** any SELECT or
decrypt, so a credential / redacted / credential-shaped-label row returns `""` (renders
`▓`) and is never opened for display. The decrypt + single-line normalization in
`previewText` is "the model for a full-content read", which ui-05's Option B extends.

ui-06 gave us the two pieces ui-05 builds directly on:
- **`maskedDisplay(for:isMasked:) -> RowDisplayText`** (the one free-function mask gate
  in `HistoryPanelViewModel.swift:234-239`, called by both `HistoryRowView.content`
  (`:177`) and `StripCell.previewText` (`QuickStripView.swift:116`)). The ledger is
  explicit: "ui-05's preview pane MUST route its preview text through this same helper,
  never render `row.preview` directly." We do.
- **`displayMode: PanelDisplayMode` (`.strip`/`.full`)** + the `$displayMode` resize
  sink in `AppDelegate` (`:207-211`) + `PanelWindow.setContentSize(_:anchoredTopLeft:)`
  (`PanelWindow.swift:73-80`) + `QuickStripView.stripSize/fullSize` constants. The ledger:
  "ui-05 is another layout/size of the SAME window, reuse this resize seam; if it adds a
  third mode, extend `PanelDisplayMode`." The width design below does exactly that, but
  **keeps `displayMode` orthogonal**: the pane is not a mode, it is a width modifier on
  `.full`. (Rationale in "The window-width interaction".)

ui-03 shipped paste-on-select as **logic only**: `tapAction()` (`HistoryPanelViewModel.swift:152-154`)
returns `.paste` iff `pasteOnSelect && !previewPaneEnabled`, and the body-tap handler in
`HistoryPanelView.rowList` (`:187-195`) honors it. The ledger: "ui-05 owns flipping the
`previewPaneEnabled` and `pasteOnSelect` toggles live once preview-off is reachable."
ui-05 is the plan that makes `previewPaneEnabled == false` a real, user-reachable state,
so it un-disables both toggles and confirms the tap-action end to end.

Three things shape this plan:

- **Arrow-key nav does not exist yet and the pane needs it.** The pane "updates as the
  user arrows through history" (light plan step 1). The `installKeyMonitor()` in
  `HistoryPanelView.swift:58-99` handles ↩ / ⌥↩ / ⎋ / ⌘1-9 / bare-1-9 but **no arrow
  keys**; the VM has `select(_:)` but no `selectNext`/`selectPrevious`. ui-05 adds the
  two pure VM methods and wires ↑/↓ in the monitor. (The ledger and ui-06 both note arrow
  nav as a tracked gap ui-05 inherits.)
- **The pane is wider than 520, so the window size now depends on TWO inputs.** Window
  width is a function of `(displayMode, previewPaneEnabled)`, not `displayMode` alone.
  The seam (`setContentSize` + the `$displayMode` sink) is reused, with the size lookup
  reading both inputs and a `previewPaneEnabled` change also triggering a resize.
- **The security fork is real and the orchestrator must decide it.** "Show full content"
  (the light plan) is more than `row.preview` gives. Decrypting the full text for display
  is a NEW decrypt-for-display surface; it can be done safely (mask-before-decrypt), but
  it is a surface that did not exist, and the conservative alternative (show the existing
  snippet) ships zero new decrypt. See the next section.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Storage/HistoryQuery.swift` | **(Option B only)** Add `public func fullPreview(for id: UUID) async throws -> ItemDetail?` (or extend the existing `recent` shape). It runs `shouldMaskPreview(...)` FIRST; for a masked row it decrypts **nothing** and returns a detail with `body: .masked`. For a non-secret row it decrypts the plain-text payload in full (no 140-char cap) into `.text(String)`, exactly mirroring `previewText`'s AAD/normalization but without the truncation. ALWAYS (both branches) reads the metadata: per-payload `uti` + `byte_size` from `payloads` (no decrypt), source app/bundle, captured/expires. Returns `nil` if the row is gone. **No new struct decodes ciphertext into a stored column; in-memory only.** **(Both options)** Add the metadata-only `func itemDetailMetadata(for id:)` if the UTIs/format list isn't already carried (it is a `SELECT uti, byte_size FROM payloads WHERE item_id = ?`, an indexed metadata read). |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | Add `@Published var peekedID: UUID?` (the in-list Space-peek target; nil = no peek). Add pure `selectNext()` / `selectPrevious()` that move `selectedID` by index within `rows`, clamped at the ends. Add `togglePeek()` (flip `peekedID` for the current `selectedID`; nil it if already peeked). **(Option B)** add `@Published var detail: ItemDetail?` + `loadDetail(for:)` that calls `query.fullPreview(for:)` on a `Task`, and a `detailDisplay(for:)` shim that routes the detail body through the SAME mask predicate. Wire `selectNext/Previous` (and `select`) to refresh the detail/peek. Keep `@MainActor`; the published values are `Sendable`-clean. |
| `Sources/CopyNestUI/Panel/DetailPaneView.swift` **(new)** | The master-detail right column (~200pt wide) and the in-list peek body share this view. Renders the content area (full text **through the mask gate**: `▓`/lock for a secret, the text/`(empty)` otherwise) over a metadata block: byte size, the format/UTI list, source app (+ bundle id), captured time, TTL/expiry. Holds the `paneWidth` constant the window-width rule reads. A secret renders a lock + "Hidden (credential)" line + metadata only, **never** content. It reads no content of its own: it takes an `ItemDetail` (Option B) or the `HistoryRow` (Option A) and a mask flag. |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | `fullBody`: when `viewModel.settings.previewPaneEnabled`, wrap `rowList` and a `DetailPaneView` in an `HStack` (list left, ~200pt pane right, a `Divider` between), bound to the selected row's detail. When the pane is OFF, render `rowList` as today, and below the selected row (or as an overlay) show `DetailPaneView` for `peekedID` when set. Wire ↑/↓ and Space in `installKeyMonitor()` → `selectPrevious()`/`selectNext()` and `togglePeek()`. The `.frame(width:)` reads the same width source the window uses. |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Move BOTH **Show preview pane** and **Paste on select** `Toggle`s out of the `.disabled(true)` `Group` so they're interactive (preview-off is now reachable; that makes paste-on-select honest too). Update the comment at `:44-49` to record ui-05 shipped them. |
| `Sources/CopyNestApp/AppDelegate.swift` | Replace the mode→size lookup in `sizeWindow(for:)` with a `panelContentSize()` that reads `(displayMode, settings.previewPaneEnabled)`. Subscribe (alongside `$displayMode`) so a `previewPaneEnabled` change also resizes the open window (the live-snap path). No new decrypt here; the detail decrypt, if any, lives in `HistoryQuery`. |
| `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` | Add VM-contract tests: `selectNext`/`selectPrevious` index math + clamping; Space-peek toggle; the detail/peek routes through the mask predicate. (See Test plan.) |
| `Tests/CopyNestCoreTests/HistoryQueryFullPreviewTests.swift` **(new, Option B only)** | The security tests for the new read, paralleling `HistoryQueryPreviewTests`: a credential / redacted / credential-shaped-label row returns a MASKED detail with NO decrypted content; a plain row returns the FULL (un-capped, multi-line) text; the UTI/byte-size metadata read is correct; decrypt failure degrades safely. Uses the `ClipStoreTestCase` harness. |

## THE security decision (the orchestrator must take this to the user)

The light plan says "Show full content." `row.preview` is a short (≤140), single-line,
masked-safe snippet. A genuinely useful preview pane wants the FULL, multi-line text. So
there is a fork, and it is a security fork.

### Option A: no new decrypt (the pane shows the existing `row.preview` + metadata)

The pane and the peek render `maskedDisplay(for: row, isMasked:)` over the row already in
`viewModel.rows`, plus the metadata already on `HistoryRow` (byteSize, source, capturedAt,
expiresAt) and a metadata-only UTI list read.

- **Pros.** Zero new decrypt-for-display surface. The pane can only ever show what a row
  already shows in the list, so it cannot leak anything the list doesn't. The mask gate is
  the one we already unit-test. Smallest, safest change; no new `HistoryQuery` method that
  opens ciphertext.
- **Cons.** The pane shows the same ≤140-char single-line snippet as the row, not the full
  multi-line content. For a long clip the pane adds metadata and a bigger font but **not**
  more text, which undercuts "read or confirm an item before pasting it" (ux #5) and the
  §6.3 mockup (which shows multi-line body text). Honest but underwhelming.

### Option B: gated full-content decrypt (a new, mask-first read)

Add `HistoryQuery.fullPreview(for id:)` that:
1. runs `shouldMaskPreview(primaryType, redacted, labels)` **first** (the feature-01 gate),
2. for a masked row, decrypts **nothing**, returning a detail whose body is `.masked` plus
   metadata only,
3. for a non-secret row, decrypts the plain-text payload **in full** (same AAD, same
   single-line-or-keep-newlines normalization, but no 140-char cap), in memory,
4. always reads the format/UTI list and per-payload byte sizes as **metadata** (no decrypt).

- **Pros.** Delivers the actual feature: full, multi-line content + provenance, matching
  ux #5 and the §6.3 mockup. Reuses the exact same gate predicate and AAD as the shipped
  preview, so a secret is masked identically; the only new bytes that get decrypted are
  non-secret rows the user explicitly selected.
- **Cons.** It IS a new decrypt-for-display surface. feature-01 deliberately kept the
  preview short and the full decrypt confined to the *paste* path (infra-02's
  `pasteRequest`). Option B adds a second place that opens full plaintext for the *screen*.
  That is acceptable under the spec **iff** the mask-before-decrypt ordering is exact and
  the cleartext is in-memory-only and never logged, but it widens the attack surface (a
  bug in the gate now leaks on selection, not just on paste) and the on-screen content is
  longer-lived (visible while the pane is open) than a paste (transient).

### Analysis against CLAUDE.md §6 and feature-01

- §6 "Encrypt history at rest / plaintext never leaves the device": both options keep
  plaintext in memory only; neither persists or transmits. Option B opens more plaintext,
  but still in memory and still on-device.
- §6 "Concealed-by-default mindset" + feature-01 "mask-before-decrypt is the central
  invariant": Option A trivially satisfies it (it reuses the already-masked `row.preview`).
  Option B satisfies it **only if** `shouldMaskPreview` runs before any `SELECT`/`crypto.open`
  in `fullPreview`, identically to `previewText`. That ordering is a single, testable
  property, and feature-01 already proves the pattern; Option B inherits it verbatim.
- §6.5 screen-capture protection: the pane lives in the same `PanelWindow`, which is
  `sharingType = .none` (release), so the larger on-screen plaintext under Option B is still
  excluded from screen recording. No regression.
- Recording-mask (`isMaskedForRecording`): both options must mask the pane/peek when
  recording is detected, the same way the rows do (the `isMasked` arg into the gate).

### Recommendation: **Option B, with the gate made unmissable.**

The feature's whole point is "read or confirm an item before pasting it" (ux #5); Option A
ships a pane that shows the same snippet the row already shows, which is not the feature.
Option B is safe **because the mask gate is the same one feature-01 and ui-06 already prove
by unit test**, and the spec's mask-before-decrypt invariant becomes a hard property of the
new query, tested directly (a credential / redacted / shaped-label row decrypts nothing).
Adopt B with these exact constraints, all of which are testable:

1. **Mask gate runs before any SELECT/decrypt in `fullPreview`.** Reuse `shouldMaskPreview`
   (the same predicate `previewText` and `pasteRequest.concealed` use). A masked row returns
   a detail with `body == .masked` and the code path **never** reaches `crypto.open`.
2. **Secrets never decrypt-for-display.** A credential pane shows a lock glyph + "Hidden
   (credential)" + metadata (byte size, UTIs, source, time, TTL); it shows **no** content,
   not even `▓` derived from real length beyond the clamped block count.
3. **In-memory only.** No cleartext column, no new persisted field, no logging of content.
   `ItemDetail.body` is a transient value; it is not stored. (Same rule feature-01 set for
   the preview and feature-03 must follow for FTS5.)
4. **Recording-masked mode masks the pane.** `detailDisplay` takes `isMaskedForRecording`
   and masks the body when it's true, exactly as the rows do.
5. **The `concealed`/mask predicate matches `maskedDisplay`/`shouldMaskPreview`.** One
   predicate, three callers (preview, paste-conceal, full-preview); they cannot diverge.
6. **UTIs come from metadata, not payload decrypt.** `SELECT uti, byte_size FROM payloads
   WHERE item_id = ?` is an indexed read on the `(item_id, uti)` primary key
   (`ClipStore.swift:48,56`); the UTI strings and per-format sizes need no `crypto.open`.

If the orchestrator/user prefers the conservative path, **Option A** is a clean fallback:
drop `fullPreview`, render `maskedDisplay(for: row, ...)` in the pane, and keep the metadata
+ UTI read. The pane then shows the snippet, not full text. This is the single biggest open
question and leads the list below.

## The preview-pane design (master-detail, pane on)

Per ux #5, ui-design §6.3, and feature-implementation §7. Layout when
`settings.previewPaneEnabled` is on:

```
┌─────────────────────────────┬───────────────────────────┐
│  [search]            ⌥⌘V X   │                           │
│  pills                       │   Hey team. Pushed the    │  ← full text (Option B)
│ ┌─────────────────────────┐  │   fix for the rate-       │     or the ≤140 snippet
│ │1 ▌[T] Hey team. Pushed… │  │   limiter retry storm.    │     (Option A), through
│ │2  [L] github.com/…/42   │  │   PR is up: …/pull/42     │     the mask gate
│ │3  [C] git rebase -i …   │  │                           │
│ └─────────────────────────┘  │   ─────                   │
│  list (≈520)                 │   324 B · UTF-8 + RTF      │  ← byte size · UTIs
│                              │   Slack (com.tinyspeck…)  │  ← source app + bundle
│                              │   2026-05-16 14:32:08     │  ← captured
│                              │   TTL 7 days              │  ← expiry
└─────────────────────────────┴───────────────────────────┘   pane ≈200pt
```

- **Width.** The detail column is `DetailPaneView.paneWidth = 200`. The list keeps its
  existing width; the window grows by the pane width plus the divider (see the window-width
  design). The `HStack` is `list | Divider() | pane`.
- **What the pane shows (per the security decision).**
  - **Content area:** Option B → the FULL decrypted text (scrollable for long clips) routed
    through `detailDisplay`; Option A → `maskedDisplay(for: selectedRow, ...)` (the snippet).
    A secret → lock + "Hidden (credential)" + metadata, never content.
  - **Metadata block** (always, both options): byte size (`row.byteSize`, the
    `ByteSizeFormat`), the format/UTI list (e.g. "UTF-8 plain text + RTF" from the metadata
    read), source app name + bundle id (`row.sourceAppName`, `row.sourceBundleID`), captured
    time (`row.capturedAt`, absolute), and TTL/expiry (`row.expiresAt`, relative + "default"
    note). Image clips (future) get dimensions + "EXIF stripped"; out of scope here, noted.
- **Live update on selection.** The pane binds to `viewModel.selectedID`; `select`,
  `selectNext`, `selectPrevious` all repoint it, and (Option B) trigger `loadDetail(for:)`.
  The pane re-renders as the user arrows. While the pane is on, a body click only
  **selects** (it never pastes, since `tapAction()` already returns `.select` when
  `previewPaneEnabled` is true), so arrowing/clicking drives the detail without surprise.
- **Pane actions (deferred).** ux #5 lists Paste / Paste as text / Save to file / Transform
  in the pane. ui-05 ships the read-and-confirm surface; the in-pane action buttons are a
  small follow-up (the row's inline Paste and ↩ already paste the selected row). Noted in
  Risks, not built here, to keep the security review focused on the read.

## The Space-peek design (pane off)

When `previewPaneEnabled` is OFF, the list is single-column (today's layout) and **Space**
expands an in-list preview of the selected row without leaving the list; Space again closes
it. ux #5 / §6.3 / the footer hint ("Space peek").

- **State.** A `@Published var peekedID: UUID?` on the VM (nil = nothing peeked). One peek
  at a time; peeking row B while A is peeked moves the peek to B (or we only ever peek the
  *selected* row, so it follows selection; see the toggle below).
- **Toggle.** `togglePeek()` on the VM: if `peekedID == selectedID`, set it to nil (close);
  else set `peekedID = selectedID` (open on the current selection). Space in the key monitor
  calls `togglePeek()`. ⎋ (already wired to `close()`) closes the whole panel; closing just
  the peek is Space again. Arrowing away (`selectNext/Previous`) **clears** `peekedID`
  (or moves it to the new selection; recommendation: clear, so Space is an explicit reveal
  each time, matching "Space peeks and closes").
- **Render.** Below the selected row (an inset block) or as a sheet-like inline expansion,
  render `DetailPaneView` for the `peekedID` row, the SAME view the pane uses, with the SAME
  mask gate. A credential peek shows the lock + metadata, never content.
- **Content source.** Same fork as the pane: Option B → `fullPreview(for: peekedID)`; Option
  A → `maskedDisplay(for: peekedRow, ...)`. The peek and the pane share `DetailPaneView`, so
  they cannot diverge in what they mask.
- **No window resize on peek.** The peek lives inside the existing single-column window
  (it pushes the list or overlays it); it does NOT change the window size. Only the
  pane-on/off setting changes the window width.

## The arrow-key navigation design (prerequisite)

The pane and the peek need the selection to move by keyboard. Today there is none.

```swift
// HistoryPanelViewModel: pure, index-based, clamped, unit-testable.

/// Move the selection to the next row (down). Clamps at the last row; a no-op on an
/// empty list. Pure index math over `rows`, so it unit-tests without a view.
public func selectNext() {
    guard let id = selectedID, let i = rows.firstIndex(where: { $0.id == id }) else {
        selectedID = rows.first?.id   // nothing selected yet -> first row
        return
    }
    let next = min(i + 1, rows.count - 1)
    selectedID = rows[next].id
    peekedID = nil                    // arrowing away clears a peek (explicit reveal each time)
}

/// Move the selection to the previous row (up). Clamps at the first row.
public func selectPrevious() {
    guard let id = selectedID, let i = rows.firstIndex(where: { $0.id == id }) else {
        selectedID = rows.first?.id
        return
    }
    let prev = max(i - 1, 0)
    selectedID = rows[prev].id
    peekedID = nil
}
```

Key wiring in `installKeyMonitor()` (`HistoryPanelView.swift`), alongside the existing keys
(arrow key codes: 125 = down, 126 = up):

```swift
if event.keyCode == 125 { // ↓
    MainActor.assumeIsolated { viewModel.selectNext() }
    return nil
}
if event.keyCode == 126 { // ↑
    MainActor.assumeIsolated { viewModel.selectPrevious() }
    return nil
}
if event.keyCode == 49 {  // Space -> peek (only meaningful when the pane is off)
    MainActor.assumeIsolated { viewModel.togglePeek() }
    return nil
}
```

Note Space must NOT be swallowed while the search field is focused and the user is typing a
space into a query. Guard it: only treat Space as peek when `viewModel.searchText` editing
isn't the first responder, OR (simpler and consistent with the bare-1-9 rule) only when the
search field is empty / not focused. Recommendation: gate Space-peek the same way bare-1-9
is gated (`searchText.isEmpty`-ish), so a space mid-search inserts a space; flagged in Risks.
The monitor stays `PanelWindow`-scoped and lives on the outer `Group` (ui-06), so both modes
share it.

## The window-width interaction

The pane (~200pt) makes a pane-on window wider than the 520 single column. ux #2: "520pt
wide single-column, ~720pt with the preview pane." So window size is now a function of
**two** inputs: `displayMode` (`.strip`/`.full`) AND `settings.previewPaneEnabled`.

### Decision: compute the size from `(displayMode, previewPaneEnabled)`; do NOT add a third mode

Two ways to model it (the ledger flagged both):

- **(chosen) Keep `displayMode` orthogonal and compute width from the pair.** The pane is a
  *width* of `.full`, not a new mode. `displayMode` stays `.strip`/`.full`; the size lookup
  reads `settings.previewPaneEnabled` on top of it. Rationale: the pane interacts with
  selection/peek but not with the strip↔full *toggle* matrix (⌥⌘V cycles strip→full→reshow,
  unchanged); a `.fullWithPreview` case would have to be threaded through every place that
  matches on `displayMode` (the `HistoryPanelView` switch, `requestOpen`, `expandToFull`, the
  toggle matrix in `AppDelegate.showOrToggleStrip`) for a difference that is purely a width.
  Keeping it a width modifier is the smaller, less error-prone change and keeps the strip
  logic untouched. The strip is unaffected by the pane (a 1040×140 glance bar has no detail
  column).
- **(rejected) Extend `PanelDisplayMode` with `.fullWithPreview`.** The ledger explicitly
  allows this ("if it adds a third mode, extend `PanelDisplayMode`"), and it would make the
  switch in `HistoryPanelView` total. But it conflates "which layout" with "a setting that
  can flip live mid-session" and forces the toggle matrix and `requestOpen`/`expandToFull` to
  reason about a third case for no behavioral gain. Rejected as heavier; revisit only if the
  pane ever needs to participate in the ⌥⌘V cycle.

### The size source (single source, read by both SwiftUI and AppKit)

Add the pane width + the combined size to `QuickStripView`'s constants block (the existing
single source the resize already reads), or a small `PanelSize` enum:

```swift
// QuickStripView (the one place the SwiftUI .frame and the window size both read)
static let cellCount = 9
static let stripSize     = CGSize(width: 1040, height: 140)   // ui-06, unchanged
static let fullSize      = CGSize(width: 520,  height: 560)   // single column, unchanged
static let paneWidth: CGFloat = 200                            // detail column
static let fullWithPaneSize = CGSize(width: 520 + 1 + 200, height: 560)  // ≈721 wide
```

`AppDelegate.panelContentSize()` (replacing the body of `sizeWindow(for:)`):

```swift
private func panelContentSize(for mode: PanelDisplayMode) -> CGSize {
    switch mode {
    case .strip: return QuickStripView.stripSize          // pane never applies to the strip
    case .full:  return settings.previewPaneEnabled
        ? QuickStripView.fullWithPaneSize                 // ≈721 × 560
        : QuickStripView.fullSize                         // 520 × 560
    }
}
```

The SwiftUI side reads the same constants: `fullBody.frame(width:)` is `fullWithPaneSize.width`
when the pane is on, `fullSize.width` when off, so the hosting content and the window can't
drift (the single-source discipline ui-06 used).

### The resize trigger (reuse the seam + add a previewPaneEnabled trigger)

ui-06's `$displayMode` sink resizes on a mode flip. A `previewPaneEnabled` flip must ALSO
resize the open window (turning the pane on/off live should grow/shrink the window the way
the quick-strip `didSet` snaps the mode). Two clean ways:

- **(recommended) Drive the resize off a merged signal.** In `openPanel()`, subscribe to
  both `vm.$displayMode` and a published settings change, mapping each to
  `panelContentSize(for: vm.displayMode)` and calling `setContentSize`. Concretely, observe
  `vm.$settings.map(\.previewPaneEnabled).removeDuplicates()` merged with `vm.$displayMode`,
  and on either, resize to the computed pair size. `removeDuplicates()` + `dropFirst()` keep
  it from thrashing or racing the initial show, exactly like the existing sink.
- **(alternative) Have the VM republish.** The VM already live-snaps `displayMode` in
  `settings.didSet` for the quick-strip flip; it could also nudge a resize signal when
  `previewPaneEnabled` changes. But the app owns the window, so the app reading
  `settings.previewPaneEnabled` is the cleaner layering (VM/View stay window-free, the ui-06
  rule). Recommendation: keep the resize decision in `AppDelegate`.

Anchoring stays **top-left** (`setContentSize(_, anchoredTopLeft: true)`), so turning the
pane on grows the window to the right/down from the same top-left and clamps onto the active
screen (`PanelWindow.clampOntoActiveScreen()`), multi-monitor safe and already shipped. No
new window code; only the size lookup and one extra trigger.

## The Settings change

In `ViewSettingsControls` (`SettingsView.swift:50-69`), pull BOTH **Show preview pane** and
**Paste on select** out of the `.disabled(true)` `Group` so they're interactive. ui-05 makes
`previewPaneEnabled == false` reachable, which is exactly the precondition ui-03 named for
un-disabling paste-on-select (its branch `pasteOnSelect && !previewPaneEnabled` can now be
true):

```swift
Picker("Row density", selection: $settings.rowDensity) { … }        // ui-01/ui-04, live
Picker("Type indicator", selection: $settings.typeIndicator) { … }  // ui-04, live
Toggle("Inline row actions", isOn: $settings.inlineActions)         // ui-03, live
Toggle("Quick-strip mode", isOn: $settings.quickStripMode)          // ui-06, live
Toggle("Show preview pane", isOn: $settings.previewPaneEnabled)     // ui-05, NOW live
Toggle("Paste on select", isOn: $settings.pasteOnSelect)            // logic ui-03, toggle NOW live (ui-05)
Text("Dimmed options turn on as their features ship.")
```

The `.disabled(true)` `Group` is now empty, so remove it (the "Dimmed options…" caption can
go too, or stay if any future toggle lands disabled). Update the comment at `:44-49` to record
that all six view controls ship as of ui-05.

**Confirm the tap-action end to end (ui-03's dormant logic activates).** With the pane OFF and
paste-on-select ON, `tapAction()` returns `.paste`, and the body-tap handler in `rowList`
(`HistoryPanelView.swift:192-194`) pastes-and-closes. With the pane ON, `tapAction()` returns
`.select` (`previewPaneEnabled == true`), so a click selects to drive the detail. Both paths
already exist; ui-05 only makes the settings reachable. The live-UI pass must verify: pane-off
+ paste-on-select → click pastes and closes; pane-on → click selects and the detail updates.

**Live snap.** Flipping **Show preview pane** in the popover or the View tab must re-render the
open panel (show/hide the detail column) AND resize the window. The re-render is free (the row
reads `viewModel.settings`, `@Published`); the resize is the new `previewPaneEnabled` trigger
above. Mirror the comment ui-06 added for the quick-strip live snap.

## Security invariants (stated explicitly)

- **Mask-before-decrypt for the pane and the peek (the central invariant).** Under Option B,
  `HistoryQuery.fullPreview(for:)` runs `shouldMaskPreview(...)` BEFORE any `SELECT
  ciphertext`/`crypto.open`; a credential / redacted / credential-shaped-label row decrypts
  **nothing** and returns `body == .masked`. This is the same ordering feature-01's
  `previewText` proves (`HistoryQuery.swift:188-189`) and is tested directly here. Under
  Option A there is no new decrypt at all.
- **The chosen content source.** (Option B, recommended) the pane/peek body is the FULL plain
  text for non-secret rows only, in memory, never persisted, never logged. (Option A) the body
  is the already-masked `row.preview`. Either way the body is rendered through one mask path so
  a secret is `▓`/lock, never content.
- **A credential pane shows metadata only.** Lock glyph + "Hidden (credential)" + byte size,
  UTIs, source, captured time, TTL. No content, no real-length leak (block count clamped
  [8,28] as `maskedDisplay` already does).
- **Recording-masked mode masks the pane.** `detailDisplay` takes `isMaskedForRecording`; when
  true, the body masks regardless of type, exactly as the rows do.
- **One predicate, no divergence.** `shouldMaskPreview` (Core) and `maskedDisplay` (UI) use the
  same condition (`credential || redacted || isCredentialShape` / `+ isMasked`). The pane, the
  peek, the row, the strip cell, and the paste-conceal flag all read it; none gets its own `if`.
- **UTIs are metadata, not decrypt.** The format list is `SELECT uti, byte_size FROM payloads`
  on the `(item_id, uti)` index; no payload is opened to list its UTIs or sizes.
- **Screen-capture protection holds.** Same `PanelWindow`, `sharingType` untouched, no second
  window; the wider pane-on window and any longer on-screen plaintext are still excluded from
  screen recording (release `.none`).
- **No new entitlement, nothing leaves the device.** A layout/width change + an in-memory,
  mask-gated read. Arrow nav and peek are pure VM/selection state.
- **Concurrency stays clean.** New VM state is `@Published` value types; `selectNext/Previous`/
  `togglePeek` are `@MainActor`; `fullPreview` runs on the `HistoryQuery` actor and returns a
  `Sendable` `ItemDetail`; `loadDetail` hops back to the main actor to publish. The key monitor
  reads `Sendable` primitives off the `NSEvent` before isolation, as today.

## Test plan

XCTest, matching the suite. VM-contract tests extend
`Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` (the `makeViewModel` /
`makeViewModelWithStore` + `insertTextItem` harness, `:26-90`). The new query's security
tests go in a new `Tests/CopyNestCoreTests/HistoryQueryFullPreviewTests.swift` over the shared
`ClipStoreTestCase` harness, paralleling `HistoryQueryPreviewTests`. Arrow nav, peek toggle,
and the mask routing are pure VM/query logic and need no view; the detail render, the window
width, and the live tap-action are **live UI** (below).

### `HistoryPanelViewModelTests.swift` (added cases)

| # | Test | Intent | Assertions |
|---|---|---|---|
| 1 | `testSelectNextMovesDownByIndex` | ↓ moves selection to the next row. | rows `[a,b,c]`, select `a`; `selectNext()` → `selectedID == b`; again → `c`. |
| 2 | `testSelectNextClampsAtLastRow` | ↓ at the bottom is a no-op (no wrap). | select `c` (last); `selectNext()` → still `c`. |
| 3 | `testSelectPreviousMovesUpByIndex` | ↑ moves selection up. | select `c`; `selectPrevious()` → `b`; again → `a`. |
| 4 | `testSelectPreviousClampsAtFirstRow` | ↑ at the top is a no-op. | select `a`; `selectPrevious()` → still `a`. |
| 5 | `testSelectNextWithNoSelectionPicksFirst` | Arrow with nothing selected lands on the first row. | `selectedID = nil`, rows non-empty; `selectNext()` → `rows.first?.id`. |
| 6 | `testArrowNavOnEmptyListIsNoOp` | Arrowing an empty list doesn't crash or set a phantom id. | `rows = []`; `selectNext()`/`selectPrevious()` → `selectedID == nil`. |
| 7 | `testTogglePeekOpensThenClosesOnSelected` | Space peeks the selected row, Space again closes. | select `b`; `togglePeek()` → `peekedID == b`; `togglePeek()` → `peekedID == nil`. |
| 8 | `testArrowNavClearsPeek` | Arrowing away closes an open peek. | select `b`, `togglePeek()` (peek open); `selectNext()` → `peekedID == nil`. |
| 9 | `testTapActionPanePastesOnlyWhenPaneOff` | (re-affirm ui-03 with reachable toggles) | `pasteOnSelect=true, previewPaneEnabled=false` → `.paste`; `…=true,true` → `.select`. |
| 10 | `testDetailDisplayMasksCredential` *(Option B)* | The VM's detail shim masks a credential. | a `.credential` detail/row → `detailDisplay(..)` is `.masked`, never the text. |
| 11 | `testDetailDisplayMasksWhenRecording` *(Option B)* | Recording masks the pane body. | a plain row with `isMaskedForRecording = true` → `.masked`. |

### `HistoryQueryFullPreviewTests.swift` (new, Option B only: the security tests)

| # | Test | Intent | Assertions |
|---|---|---|---|
| 1 | `testPlainRowFullPreviewReturnsFullText` | A non-secret row decrypts to the FULL (un-capped) text. | insert a >140-char multi-line clip; `fullPreview(for:).body == .text(full)`; length > 140 (proves no cap). |
| 2 | `testCredentialRowFullPreviewMasksNoDecrypt` | A credential decrypts **nothing**. | insert `ghp_…` as `.credential`; `fullPreview.body == .masked`; the content is absent (mirror `testCredentialRowYieldsEmptyPreview`). |
| 3 | `testRedactedRowFullPreviewMasks` | The `redacted` flag masks independent of type. | `.text` + `redacted: true` → `.masked`. |
| 4 | `testCredentialShapedLabelFullPreviewMasks` | A mis-promoted secret (label gate) masks. | `.text` + `[.githubPAT]` → `.masked` (mirror the preview test). |
| 5 | `testFullPreviewListsUTIsFromMetadata` | The format list is a metadata read, no decrypt. | insert a multi-UTI item (plain + rtf); `fullPreview.formats` lists both UTIs + byte sizes; works even for a masked row (metadata still available). |
| 6 | `testFullPreviewDecryptFailureDegrades` | A tampered ciphertext degrades safely, doesn't throw. | tamper the ciphertext (as `testDecryptFailureYieldsEmptyNotCrash` does); `fullPreview` returns a detail with empty/`.text("")` body, no throw. |
| 7 | `testFullPreviewMissingRowReturnsNil` | A gone row yields nil. | `fullPreview(for: UUID())` → `nil`. |

Cases VM-1..8 are the arrow-nav + peek contract (the required nav/peek set). VM-9 re-affirms
the tap action now that the toggles are reachable. VM-10..11 and Query-1..7 are the security
core of Option B: the mask gate runs before decrypt, secrets never decrypt, recording masks,
and the UTI list is metadata. If the orchestrator picks Option A, drop the Query file and
VM-10..11's reliance on `fullPreview`, and assert the pane renders `maskedDisplay(for: row,…)`
(the credential-masks property is already covered by ui-06's `maskedDisplay` tests).

**On the view and the window.** The `DetailPaneView` render (full text vs lock+metadata, the
UTI line), the Space-peek inline expansion, the **window width** (520 ↔ ≈721 on the pane
toggle, top-left anchored, on the active screen), and the live tap-action (pane-off click
pastes, pane-on click selects) have no headless assertion surface; they're **live UI**, driven
by `copynest-ui-automation`. The VM/query tests cover the logic they call into.

Run with `swift test` (or `make test`). The suite is currently 115 green (`PROGRESS.md`); this
adds ~11 VM + ~7 query (Option B) tests.

## Done-criteria checklist

Restated from `ui-05-preview-pane-peek.md` "Done when", each with how it's verified (unit vs
live-UI):

- [ ] **Arrowing updates the detail pane when it is on.** ↑/↓ move `selectedID`; the pane
      re-binds (and Option B reloads `fullPreview`). *Verify:* unit tests 1-6 (nav math +
      clamps); **live UI**: pane on, ↑/↓, confirm the detail follows the highlighted row.
- [ ] **Space peeks and closes the preview when the pane is off.** `togglePeek()` flips
      `peekedID`; the peek renders `DetailPaneView` for it. *Verify:* unit tests 7-8;
      **live UI**: pane off, Space on a row → in-list preview expands; Space again → closes.
- [ ] **The pane/peek shows content + provenance.** Byte size, UTIs, source app, captured
      time, TTL; content per the security decision. *Verify:* **live UI** + (Option B) query
      test 5 (UTI metadata). Content fullness: query test 1 (full text).
- [ ] **A credential pane/peek shows the lock + metadata, never content.** Mask-before-decrypt.
      *Verify:* unit test 10 + query tests 2-4 (Option B) / ui-06 `maskedDisplay` tests
      (Option A); **live UI**: select a credential row, confirm `▓`/lock + metadata, no secret.
- [ ] **Recording-masked mode masks the pane.** *Verify:* unit test 11 (Option B) / the
      `isMasked` arg into the gate; code review of `detailDisplay`.
- [ ] **No new persisted/logged plaintext; mask gate runs first.** *Verify:* code review of
      `fullPreview` (gate before any `crypto.open`; no new column; no content log) + query
      tests 2-4; grep the diff for a cleartext column or content logging: none.
- [ ] **The window widens for the pane and shrinks without it, anchored + on-screen.** 520 ↔
      ≈721 on the `previewPaneEnabled` toggle, top-left anchored, screen-clamped. *Verify:*
      code review of `panelContentSize` + the resize trigger; **live UI**: toggle the pane,
      confirm the window grows/shrinks and stays on-screen near a screen edge.
- [ ] **Both toggles are usable and effective.** **Show preview pane** and **Paste on select**
      out of the `.disabled(true)` group; flipping the pane re-renders + resizes live; with the
      pane off + paste-on-select on, a body click pastes and closes. *Verify:* code review +
      **live UI**: the tap-action end-to-end check (pane-off click pastes; pane-on click
      selects).
- [ ] **Helpers reachable from the test targets via `@testable`.** `selectNext`/`selectPrevious`/
      `togglePeek`/`peekedID`/`detailDisplay` and (Option B) `fullPreview`/`ItemDetail` are
      `public`/`internal`, not `private`. *Verify:* the new tests compile and run.
- [ ] **`swift build` and `swift test` green.**

## Risks / open questions

1. **Content source: Option A (no new decrypt) vs Option B (gated full decrypt), the main
   security call.** Recommendation: **Option B**, with the mask gate run before any decrypt in
   `fullPreview` (a credential / redacted / shaped-label row decrypts nothing), in-memory only,
   recording-masked, one shared predicate, UTIs from metadata. Reasons: Option A ships a pane
   that shows the same ≤140 snippet the row already shows, which isn't the "read/confirm before
   pasting" feature; Option B delivers full content and is safe because the mask-before-decrypt
   invariant (feature-01) is reused verbatim and tested directly. The honest cost: Option B adds
   a second decrypt-for-display surface (beyond the paste path), so a gate bug would now leak on
   selection, and on-screen plaintext is longer-lived. If the user wants the most conservative
   path, take Option A (drop `fullPreview`, render `row.preview` through the gate). **This is the
   decision to take to the user first.**

2. **Window width via `(displayMode, previewPaneEnabled)` vs a third `PanelDisplayMode` case.**
   Recommendation: **compute width from the pair; keep `displayMode` orthogonal** (the pane is a
   width of `.full`, not a mode). A `.fullWithPreview` case would thread through the switch,
   `requestOpen`, `expandToFull`, and the ⌥⌘V matrix for a purely-width difference. Flag if you
   want the third mode (e.g. if the pane should ever join the ⌥⌘V cycle).

3. **Space-peek vs the search field.** Space must insert a space when the user is typing a
   query, not peek. Recommendation: gate Space-peek like bare-1-9 (only when the search field
   isn't actively taking the space, e.g. `searchText.isEmpty` or search not first-responder),
   so mid-search spaces work. Flag if you'd rather always peek (and require ⌘F to return to
   search) or bind peek to a different key.

4. **Pane actions (Paste / Paste as text / Save to file / Transform) in the pane.** ux #5 lists
   them; ui-05 ships the read-and-confirm surface and leaves the in-pane action buttons to a
   small follow-up (the row's inline Paste, ↩, and ⌘1-9 already paste the selected row; Save-to-
   file and Transform are their own plans, e.g. feature-06). Recommendation: defer, keep this plan's
   security review focused on the read. Flag if you want at least Paste/Paste-as-text buttons in
   the pane now.

5. **Peek-on-arrow: clear vs follow.** Recommendation: arrowing **clears** the peek (Space is an
   explicit reveal each time), which matches "Space peeks and closes." The alternative (the peek
   follows the selection as you arrow) turns the peek into a sticky inline detail; reasonable but
   different feel. Flag your preference.

6. **Image previews (thumbnail + dimensions + "EXIF stripped").** ux #5 specs an image variant.
   v0.1 is inline-text-only for preview; image thumbnails need a blob/image decode path (ui-04
   deferred row thumbnails for the same reason). Recommendation: **text preview only in ui-05**;
   image preview is a follow-up alongside the blob storage work. Out of scope here; flagged so
   it isn't read as missing.

---
*Generated: 2026-06-09*
*Based: docs/plan/ui-05-preview-pane-peek.md, docs/plan/ui-06-quick-strip-mode-detailed.md + ui-03-inline-actions-paste-on-select-detailed.md (format model), docs/feature-implementation.md §7 (Preview pane / Preview peek rows), docs/ui-design.md §6.3/§11, docs/ui/ux-design.html #2/#5, docs/plan/PROGRESS.md (feature-01 mask-before-decrypt, ui-01, ui-03 paste-on-select split, ui-06 maskedDisplay + displayMode/resize seam), CLAUDE.md §5/§6/§7, Sources/CopyNestUI/Panel/{HistoryPanelView.swift,HistoryPanelViewModel.swift,HistoryRowView.swift,QuickStripView.swift,PanelWindow.swift,RowAppearance.swift}, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestCore/Storage/{HistoryQuery.swift,ClipStore.swift}, Sources/CopyNestCore/Models/{Settings.swift,ClipItem.swift,PasteboardMarkers.swift}, Sources/CopyNestCore/Security/PasteCoordinator.swift, Tests/CopyNestUITests/HistoryPanelViewModelTests.swift, Tests/CopyNestCoreTests/{HistoryQueryPreviewTests.swift,ClipStoreTestCase.swift}*
*Prompt: Expand the ui-05 light plan into an implementation-ready plan: the preview pane (master-detail, ~200pt) + Space peek, arrow-key nav as a prerequisite (selectNext/selectPrevious on the VM + ↑/↓ in the key monitor), the window-width interaction over (displayMode, previewPaneEnabled) reusing the ui-06 resize seam, enabling the previewPaneEnabled + pasteOnSelect toggles (activating ui-03's dormant logic), and centrally the security fork — Option A (no new decrypt, show row.preview) vs Option B (a mask-gated full-content fullPreview that runs shouldMaskPreview before any decrypt) — with a recommendation (B) and the exact mask-before-decrypt / in-memory / recording-mask / UTIs-from-metadata constraints.*
