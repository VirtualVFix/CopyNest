# UI 05 · Preview pane + Space peek: detailed implementation plan

**Track:** UI  **Order:** 8  **Status:** Done* (2026-06-13; user live pass pending)  **Depends on:** ui-01 (view settings), feature-01 (decrypted preview), ui-06 (display-mode + resize seam), ui-03 (paste-on-select logic), fix-01 (arrow navigation, shipped), fix-02 (the `notExpiredCondition` invariant), fix-03 (injected clock + `onHide` + scheduled expiry reload)
**Companion to:** `docs/plan/ui-05-preview-pane-peek.md` (scope + done-criteria)

This is the implementation-ready plan, revised 2026-06-13 against HEAD (cb339d2) after
fix-01/02/03 changed the surfaces it builds on. It names the exact files, the new query
read, the detail-pane view, the Space-peek state, the third window size, and the Settings
change that finally turns on the two dormant toggles. The security decision is **resolved:
the pane/peek shows the FULL decrypted text for non-secret rows** via a new mask-gated
`HistoryQuery.fullPreview(for:now:)` (the option formerly called "Option B"). The
conservative alternative (render only the existing ≤140-char `row.preview`) was considered
and rejected: it ships a pane that shows the same snippet the row already shows, which is
not the "read or confirm an item before pasting it" feature (ux #5, ui-design §6.3). The
full-content read is acceptable because the mask-before-decrypt ordering feature-01 proved
for `previewText` is inherited verbatim and tested directly, and fix-02's expiry gate is
applied the same way `pasteRequest` applies it.

One sentence frames the design intent: **the preview pane is a third *layout* of the
same panel window, reading the same masked data path, plus ONE narrowly-scoped, mask-
gated, expiry-gated full-content read for non-secret rows.** Everything security-load-
bearing (the `maskedDisplay` gate from ui-06, the `shouldMaskPreview` gate from
feature-01, the decrypt-on-paste path from infra-02, the `notExpiredCondition` gate from
fix-02) is reused; the new code is a detail view, a peek state, a selection-change seam,
a width rule, and a single new query that runs the mask gate *before* it decrypts.

## Overview

ui-01 added `settings.previewPaneEnabled` (default **true**) and
`settings.pasteOnSelect` (default **false**) to `AppSettings`
(`Sources/CopyNestCore/Models/Settings.swift:31,36`, defaults `:158,163`), persisted and
synced, with both toggles present in `ViewSettingsControls` but inside the
`.disabled(true)` `Group` (`SettingsView.swift:61-65`). **Do not re-add the fields.**

feature-01 made `HistoryRow.preview` a SHORT (≤140 char), single-line, masked-safe
snippet built by `HistoryQuery.previewText(...)` (`HistoryQuery.swift:196-239`). The
central invariant: `shouldMaskPreview(...)` (`:182-191`) runs **before** any SELECT or
decrypt, so a credential / redacted / credential-shaped-label row returns `""` (renders
`▓`) and is never opened for display. The decrypt + single-line normalization in
`previewText` is "the model for a full-content read", which ui-05's `fullPreview` extends
(same gate, same AAD, no whitespace collapse, no cap).

ui-06 gave us the two pieces ui-05 builds directly on:
- **`maskedDisplay(for:isMasked:) -> RowDisplayText`** (the one free-function mask gate
  in `HistoryPanelViewModel.swift:348-353`, called by both `HistoryRowView.content`
  (`:169`) and `StripCell.previewText` (`QuickStripView.swift:116`)). The ledger is
  explicit: "ui-05's preview pane MUST route its preview text through this same helper,
  never render `row.preview` directly." The pane body routes through a sibling
  `detailDisplay` shim with the same predicate family (see "Mask routing").
- **`displayMode: PanelDisplayMode` (`.strip`/`.full`)** + the `$displayMode` resize
  sink in `AppDelegate` (`:235-239`) + `PanelWindow.setContentSize(_:anchoredTopLeft:)`
  (`PanelWindow.swift:124-131`) + `QuickStripView.stripSize/fullSize` constants
  (`QuickStripView.swift:22,27`). The ledger: "ui-05 is another layout/size of the SAME
  window, reuse this resize seam; if it adds a third mode, extend `PanelDisplayMode`."
  The width design below reuses the seam but **keeps `displayMode` orthogonal**: the pane
  is not a mode, it is a width modifier on `.full` (decided; rationale in "The
  window-width interaction").

ui-03 shipped paste-on-select as **logic only**: `tapAction()` (`HistoryPanelViewModel.swift:186-188`)
returns `.paste` iff `pasteOnSelect && !previewPaneEnabled`, and the body-tap handler in
`HistoryPanelView.rowList` (`:200-208`) honors it. The ledger: "ui-05 owns flipping the
`previewPaneEnabled` and `pasteOnSelect` toggles live once preview-off is reachable."
ui-05 is the plan that makes `previewPaneEnabled == false` a real, user-reachable state,
so it un-disables both toggles and confirms the tap-action end to end.

### What changed since this plan was first written (fix-01/02/03 ground truth)

- **Arrow-key navigation already shipped (fix-01).** The original plan treated arrow nav
  as a prerequisite it had to build (`selectNext`/`selectPrevious`, key codes 125/126 in
  the monitor). That section is gone: `HistoryPanelViewModel.moveSelection(by:)`
  (`HistoryPanelViewModel.swift:215-224`; clamped, no wrap, lands on first when nothing
  selected) plus the pure `ArrowNavigation.selectionOffset(keyCode:mode:)`
  (`PanelShowPolicy.swift:40-50`; ↑/↓ in `.full`, ←/→ in `.strip`) are wired in the key
  monitor (`HistoryPanelView.swift:77-85`) and unit-tested
  (`HistoryPanelViewModelTests.swift:220-279`). The full list is wrapped in a
  `ScrollViewReader` (`HistoryPanelView.swift:181-220`) so the moved selection stays on
  screen. ui-05 adds **no navigation methods**; the only new behavior on selection
  movement is that it clears `peekedID` and re-targets the detail load (see "Selection,
  peek, and detail state").
- **TTL is enforced and `notExpiredCondition` is THE expiry predicate (fix-02).**
  `HistoryQuery.notExpiredCondition` (`HistoryQuery.swift:49`) is shared by `recent(now:)`
  and `pasteRequest(for:now:)`; the ledger rule is binding: *any new content-returning
  query against `items` must include it and bind `now`.* `fullPreview(for:now:)` therefore
  refuses (returns nil, no metadata, no decrypt) for an expired unpinned row, exactly as
  `pasteRequest` does (`HistoryQuery.swift:127-134`), and the test plan adds the matching
  security pair (expired unpinned → nil; expired PINNED → full text).
- **The VM has an injected clock and a scheduled expiry reload (fix-03).** The init
  gained `now: @MainActor () -> Date` and `scheduleReload: ExpiryReloadScheduler`
  (defaulted, after `settings:`; `HistoryPanelViewModel.swift:82-110`); `reload()` threads
  `now()` into `recent(now:)` and ends with `scheduleExpiryReload()` (`:240-267`);
  `PanelWindow.onHide` (`PanelWindow.swift:74`) cancels the schedule via
  `panelDidHide()`. Consequences for ui-05: `loadDetail` threads the SAME injected
  `now()` into `fullPreview(for:now:)` (one clock for gate and schedule), the
  detail-load tests follow `HistoryPanelExpiryReloadTests`' determinism style (injected
  clock + scheduler spy + an awaitable task handle, zero sleeps), and a scheduled expiry
  fire while the pane is open must clear a detail whose row just expired (covered by the
  selection seam; see below). The VM needs **no new init parameters** for ui-05: the
  existing `query`/`now` seams suffice.
- **The suite baseline is 166 green** (`PROGRESS.md`, fix-03 entry), not the 115 this
  plan originally cited.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Storage/HistoryQuery.swift` | Add `public struct ItemDetail` (Sendable, Equatable; see shape below) and `public func fullPreview(for id: UUID, now: Date = Date()) async throws -> ItemDetail?`. Order inside the one `dbQueue.read`: (1) fetch the `items` row WITH `notExpiredCondition` bound to `now` (fix-02 rule; expired unpinned → nil before anything else), (2) read the format list as metadata (`SELECT uti, byte_size FROM payloads WHERE item_id = ?`, no ciphertext columns, both branches), (3) run `shouldMaskPreview(...)`; masked → `body == .masked`, **never** reaching a ciphertext SELECT or `crypto.open`, (4) non-secret → decrypt the plain-text payload in full (same AAD as `previewText`, newlines preserved, no 140-char cap, decrypt failure degrades to `.text("")`). **No new struct decodes ciphertext into a stored column; in-memory only.** |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | Add `@Published var peekedID: UUID?`, `@Published var detail: ItemDetail?`, an internal `detailTask: Task<Void, Never>?` (internal so tests can `await detailTask?.value`), `togglePeek()`, `loadDetail(for:)`, and a `didSet` on `selectedID` (the one peek-clear / detail-retarget seam; exact code below). Extend the `settings` `didSet` (`:35-45`) with a `previewPaneEnabled` branch. Add the free function `detailDisplay(for:isMasked:) -> RowDisplayText` next to `maskedDisplay`. No init change. |
| `Sources/CopyNestUI/Panel/DetailPaneView.swift` **(new)** | The master-detail right column and the in-list peek body share this view. Takes `detail: ItemDetail?` + `isMaskedForRecording: Bool` and renders the body **only** through `detailDisplay` (text/`(empty)` for a non-secret, lock + "Hidden (credential)" + fixed `▓` blocks for a masked body), over a metadata block: byte size, the format/UTI list, source app (+ bundle id), captured time, TTL/expiry. nil detail → a "No selection" placeholder. It reads no content of its own and runs no query. Width comes from `QuickStripView.paneWidth`. |
| `Sources/CopyNestUI/Panel/QuickStripView.swift` | Add to the constants block (`:20-27`): `paneWidth: CGFloat = 200` and `fullWithPaneSize = CGSize(width: 721, height: 560)` (520 + 1pt divider + 200). The SwiftUI frame and the AppKit window size both read these, the ui-06 single-source discipline. |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | `fullBody` (`:37-52`): replace the hard-coded `.frame(width: 520, ...)` with a width computed from `viewModel.settings.previewPaneEnabled`; when the pane is on, wrap `rowList` and `DetailPaneView` in an `HStack(spacing: 0)` with a `Divider` between. When the pane is off, render `rowList` as today and, inside `rowList`'s `ForEach`, render the peek body (the same `DetailPaneView`) below the row whose `id == viewModel.peekedID`. Wire Space (keyCode 49) in `installKeyMonitor()` (`:58-109`), gated like bare-1-9 (`searchText.isEmpty`, `:97`) and only in `.full` mode. |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Move BOTH **Show preview pane** and **Paste on select** `Toggle`s out of the `.disabled(true)` `Group` (`:61-65`) so they're interactive. The Group is then empty; remove it and the "Dimmed options…" caption. Update the comment at `:44-49` to record ui-05 shipped them. |
| `Sources/CopyNestApp/AppDelegate.swift` | Extend `sizeWindow(for:)` (`:182-186`) to `sizeWindow(for:previewPaneEnabled:)` reading the pair; `sizeWindowToMode()` (`:188-190`) reads `panelVM?.settings.previewPaneEnabled`. Replace the `$displayMode` sink (`:235-239`) with the combineLatest subscription below so a live pane flip also resizes the open window. No new decrypt here; the detail decrypt lives in `HistoryQuery`. |
| `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` | Add the peek/detail VM-contract cases (peek toggle, selection clears peek, detail re-target, stale discard, settings-flip clear, `detailDisplay` masking). (See Test plan.) |
| `Tests/CopyNestUITests/HistoryPanelExpiryReloadTests.swift` | Add one case on the existing injected-clock harness: a scheduled expiry fire while the pane is open clears the detail of the row that just expired. |
| `Tests/CopyNestCoreTests/HistoryQueryFullPreviewTests.swift` **(new)** | The security tests for the new read over the `ClipStoreTestCase` harness, paralleling `HistoryQueryPreviewTests` and the `HistoryQueryExpiryTests` paste pair: mask cases, full un-capped text, metadata formats, degrade, missing row, and the two expiry-gate cases. |

## The security decision (resolved: full-content read, mask-gated)

The light plan says "Show full content." `row.preview` is a short (≤140), single-line,
masked-safe snippet. A genuinely useful preview pane wants the FULL, multi-line text, and
that is what ships: `HistoryQuery.fullPreview(for:now:)`, a new decrypt-for-display
surface that is safe because every guard it relies on is one the suite already proves.

**The rejected alternative, for the record.** Rendering only the existing
`maskedDisplay(for: row, ...)` snippet in the pane would have added zero new decrypt
surface, but the pane would show the same ≤140-char single-line text the row already
shows: metadata and a bigger font, not more content. That undercuts "read or confirm an
item before pasting it" (ux #5) and the §6.3 mockup (multi-line body text). The
orchestrator and user chose the full-content read; the snippet option is no longer on
the table and the rest of this plan assumes `fullPreview` exists.

### Why the full-content read is acceptable (against CLAUDE.md §6 and feature-01)

- §6 "Encrypt history at rest / plaintext never leaves the device": the full text is
  decrypted in memory only, never persisted, never logged, never transmitted.
- §6 "Concealed-by-default mindset" + feature-01 "mask-before-decrypt is the central
  invariant": `fullPreview` satisfies it **only if** `shouldMaskPreview` runs before any
  ciphertext SELECT / `crypto.open`, identically to `previewText`
  (`HistoryQuery.swift:204-206`). That ordering is a single, testable property;
  feature-01 already proves the pattern and `fullPreview` inherits it verbatim.
- **fix-02 expiry rule (new since the first draft):** `notExpiredCondition` is the one
  expiry predicate, and any content-returning query binds `now`. `fullPreview` gates the
  `items` fetch on it exactly as `pasteRequest` does, so an expired unpinned row is not
  previewable for the same reason it is not pasteable: the nil comes back **before** any
  decrypt. An expired pinned row still previews (pinning is the explicit keep, the
  ui-03/fix-02 rule).
- §6.5 screen-capture protection: the pane lives in the same `PanelWindow`, which is
  `sharingType = .none` in release (`PanelWindow.swift:46`), so the larger on-screen
  plaintext is still excluded from screen recording. No regression.
- Recording-mask (`isMaskedForRecording`): the pane/peek mask when recording is
  detected, the same way the rows do (the `isMasked` arg into `detailDisplay`). The
  decrypt itself still runs during a recording, matching the row path (`recent()`
  decrypts previews regardless; the recording mask is a display guard against
  shoulder-surfing and streaming overlays, while capture exclusion is the window-level
  guard).

The honest cost, unchanged from the first draft: this is a second decrypt-for-display
surface (beyond the paste path), so a bug in the gate would leak on selection, not just
on paste, and the on-screen plaintext is longer-lived than a paste. That is why the gate
constraints below are each a direct unit test, not a convention.

### The constraints (all testable, all enforced)

1. **Expiry gate first.** The `items` fetch includes `\(Self.notExpiredCondition)` and
   binds `now.timeIntervalSince1970` (fix-02 ledger rule). Expired unpinned → nil, no
   metadata, no decrypt. Mirrors `pasteRequest` (`HistoryQuery.swift:127-134`).
2. **Mask gate runs before any ciphertext SELECT/decrypt.** Reuse `shouldMaskPreview`
   (the same predicate `previewText` and `pasteRequest.concealed` use,
   `HistoryQuery.swift:182-191`). A masked row returns a detail with `body == .masked`
   and the code path **never** reaches `crypto.open`.
3. **Secrets never decrypt-for-display.** A credential pane shows a lock glyph + "Hidden
   (credential)" + metadata (byte size, UTIs, source, time, TTL); it shows **no** content
   and **no length signal**: the masked block count in `detailDisplay` is a constant
   (12), stricter than the row's `[8,28]` clamp, because the detail body carries no
   snippet to clamp on.
4. **In-memory only.** No cleartext column, no new persisted field, no logging of
   content. `ItemDetail.body` is a transient value; it is not stored. (Same rule
   feature-01 set for the preview and feature-03 must follow for FTS5.)
5. **Recording-masked mode masks the pane.** `detailDisplay` takes `isMasked`; when
   true, the body masks regardless of type, exactly as the rows do.
6. **One predicate family, no divergence.** `shouldMaskPreview` (Core) and
   `maskedDisplay`/`detailDisplay` (UI) use the same condition (`credential || redacted
   || isCredentialShape` / `+ isMasked`). The pane, the peek, the row, the strip cell,
   and the paste-conceal flag all read it; none gets its own `if`.
7. **UTIs come from metadata, not payload decrypt.** `SELECT uti, byte_size FROM
   payloads WHERE item_id = ?` is an indexed read on the `(item_id, uti)` primary key
   (`ClipStore.swift:46-57`, PK at `:56`); the SELECT names no ciphertext column.

### `ItemDetail` (Sendable, returned by the actor)

```swift
/// The pane/peek's read model. Value-type Sendable so it crosses the HistoryQuery
/// actor -> MainActor boundary; Equatable so tests compare directly. Deliberately
/// carries NO pinned flag: every field is immutable for a row's lifetime, so a
/// reload that keeps the selection never needs to re-fetch the detail.
public struct ItemDetail: Equatable, Sendable {
    public enum Body: Equatable, Sendable {
        /// The mask gate fired before any decrypt; the detail carries no content.
        case masked
        /// The full decrypted plain text (newlines preserved, no length cap).
        /// In memory only; never persisted, never logged.
        case text(String)
    }
    public struct Format: Equatable, Sendable {
        public let uti: String
        public let byteSize: Int
    }
    public let id: UUID
    public let body: Body
    public let formats: [Format]      // metadata read; no decrypt
    public let sourceAppName: String?
    public let sourceBundleID: String?
    public let capturedAt: Date
    public let expiresAt: Date?
    public let byteSize: Int
}
```

The full-text decrypt is a private static `fullText(db:itemID:crypto:)` mirroring
`previewText` (`HistoryQuery.swift:196-239`) minus the gate (the caller ran it), minus
the whitespace collapse, minus the cap: fetch the `utf8PlainText` payload, open with the
same `id + uti` AAD, return the string as-is; any fetch/decrypt/decode failure degrades
to `""` and never throws out of `fullPreview`.

## The preview-pane design (master-detail, pane on)

Per ux #5, ui-design §6.3, and feature-implementation §7. Layout when
`settings.previewPaneEnabled` is on:

```
┌─────────────────────────────┬───────────────────────────┐
│  [search]            ⌥⌘V X   │                           │
│  pills                       │   Hey team. Pushed the    │  ← full decrypted text,
│ ┌─────────────────────────┐  │   fix for the rate-       │     through detailDisplay
│ │1 ▌[T] Hey team. Pushed… │  │   limiter retry storm.    │     (mask gate + recording
│ │2  [L] github.com/…/42   │  │   PR is up: …/pull/42     │     mask)
│ │3  [C] git rebase -i …   │  │                           │
│ └─────────────────────────┘  │   ─────                   │
│  list (≈520)                 │   324 B · UTF-8 + RTF      │  ← byte size · UTIs
│                              │   Slack (com.tinyspeck…)  │  ← source app + bundle
│                              │   2026-05-16 14:32:08     │  ← captured
│                              │   TTL 7 days              │  ← expiry
└─────────────────────────────┴───────────────────────────┘   pane ≈200pt
```

- **Width.** The detail column is `QuickStripView.paneWidth = 200`. The list keeps its
  existing width; the window grows by the pane width plus the divider (see the
  window-width design). The `HStack(spacing: 0)` is `rowList | Divider() | pane`.
- **What the pane shows.**
  - **Content area:** the FULL decrypted text (scrollable for long clips) routed through
    `detailDisplay`. A secret → lock + "Hidden (credential)" + a fixed `▓` block row +
    metadata, never content. An empty body renders "(empty)" (the shim handles it, same
    marker as the row).
  - **Metadata block** (always, both body kinds): byte size (`detail.byteSize`, the
    `ByteSizeFormat` formatters), the format/UTI list (e.g. "UTF-8 plain text + RTF"
    from `detail.formats`), source app name + bundle id, captured time (absolute), and
    TTL/expiry (`RelativeTimeFormat.remaining(until:)`, as the row does). Image clips
    (future) get dimensions + "EXIF stripped"; out of scope here, noted in the deferred
    list.
- **Live update on selection.** The pane binds to `viewModel.detail`. Every selection
  writer (`moveSelection(by:)` from arrows, `select(_:)` from clicks, and `refilter`'s
  fallback re-point when the selected row is filtered out or expires away) funnels
  through the `selectedID` `didSet`, which re-targets `loadDetail(for:)`. The pane
  re-renders as the user arrows. While the pane is on, a body click only **selects**
  (`tapAction()` already returns `.select` when `previewPaneEnabled` is true,
  `HistoryPanelViewModel.swift:186-188`), so arrowing/clicking drives the detail without
  surprise.
- **Pane actions (deferred, decided).** ux #5 lists Paste / Paste as text / Save to file
  / Transform in the pane. ui-05 ships the read-only read-and-confirm surface; the
  in-pane action buttons are a follow-up (the row's inline Paste, ↩, and ⌘1-9 already
  paste the selected row; Save-to-file and Transform are their own plans, e.g.
  feature-06). This keeps the security review focused on the read.

## The Space-peek design (pane off)

When `previewPaneEnabled` is OFF, the list is single-column (today's layout) and **Space**
expands an in-list preview of the selected row without leaving the list; Space again closes
it. ux #5 / §6.3 / the Keyboard tab's "Space · Show preview" row (`SettingsView.swift:273`).

- **State.** `@Published var peekedID: UUID?` on the VM (nil = nothing peeked). Invariant:
  `peekedID` is always nil or equal to `selectedID` (only the selected row peeks; the
  `selectedID` `didSet` clears it on any real selection change, and `togglePeek` only
  ever sets it to the current selection). `peekedID` can never be non-nil while the pane
  is on (`togglePeek` guards on the setting; the settings `didSet` clears it on a flip).
- **Toggle (decided: arrowing away clears; Space is an explicit reveal each time).**

  ```swift
  /// Space. Peek is the pane-off surface: with the pane on, the detail is already
  /// visible, so this is a no-op. Opening loads the detail; closing drops it (no
  /// plaintext lingers in the published value behind a closed peek).
  public func togglePeek() {
      guard !settings.previewPaneEnabled else { return }
      if let id = peekedID, id == selectedID {
          peekedID = nil
          detail = nil
          detailTask?.cancel()
          return
      }
      guard let id = selectedID else { return }   // empty list -> no-op
      peekedID = id
      loadDetail(for: id)
  }
  ```

  ⎋ (already wired to `close()`) closes the whole panel; closing just the peek is Space
  again. Arrowing or clicking to another row **clears** `peekedID` via the `selectedID`
  `didSet`, matching "Space peeks and closes" (the follow-the-selection alternative was
  considered and rejected by the user: it turns the peek into a sticky inline detail).
- **Key wiring (decided: gated like bare-1-9).** In `installKeyMonitor()`
  (`HistoryPanelView.swift:58-109`), after the arrow block and before the digit block:

  ```swift
  if event.keyCode == 49 { // Space -> peek; never steals a space mid-search
      let handled = MainActor.assumeIsolated { () -> Bool in
          guard viewModel.displayMode == .full, viewModel.searchText.isEmpty
          else { return false }                  // typing a query: Space types a space
          viewModel.togglePeek()                 // no-ops when the pane is on
          return true
      }
      if handled { return nil }
  }
  ```

  This is the exact gate bare-1-9 uses (`searchText.isEmpty`, `:97`): a space mid-search
  inserts a space; with an empty search, Space is the preview key (swallowed even when
  the pane-on guard makes it a no-op, so an empty query never gains a stray leading
  space). The strip has no peek (←/→ only); the monitor stays `PanelWindow`-scoped on
  the outer `Group`, as fix-01 left it.
- **Render.** Inside `rowList`'s `ForEach` (`HistoryPanelView.swift:181-220`), below the
  row whose `id == viewModel.peekedID`, render `DetailPaneView` as an inset block (the
  §6.3 mockup), the SAME view the pane uses, with the SAME mask routing. Belt and
  braces: render only when `viewModel.detail?.id == row.id`, so a stale detail can never
  appear under the wrong row even if a publish slipped through.
- **No window resize on peek.** The peek lives inside the existing single-column window
  (it pushes the list down inside the scroll view); it does NOT change the window size.
  Only the pane-on/off setting changes the window width.

## Selection, peek, and detail state (the VM seams)

fix-01 already shipped the navigation; ui-05 adds the state that reacts to it. The design
question "where does the peek-clear live" is decided: **a `didSet` on `selectedID`**, not
inside `moveSelection`. Reason, from the current code: `selectedID` has three writers,
`moveSelection(by:)` (`HistoryPanelViewModel.swift:215-224`), `select(_:)` (`:206-208`,
the click path), and `refilter`'s fallback re-point (`:318-320`, which fires when the
selected row is filtered out, deleted, or expires away on a reload, including fix-03's
scheduled expiry fire). Putting the clear in `moveSelection` would cover one writer out
of three; the property observer covers all of them and any future writer for free.

```swift
@Published public var selectedID: UUID? {
    didSet {
        // Skip no-op re-assignments (refilter re-affirming the same selection, a
        // click on the already-selected row) so they don't close an open peek or
        // restart an in-flight detail load.
        guard oldValue != selectedID else { return }
        // Arrowing or clicking away closes a peek: Space is an explicit reveal
        // each time (the decided UX). One seam covers every selection writer.
        peekedID = nil
        refreshDetailForSelection()
    }
}

/// Pane on: (re)load the detail for the current selection. Pane off (and no peek,
/// which the callers guarantee): drop it, so no decrypted text sits in a published
/// property nothing renders.
private func refreshDetailForSelection() {
    detailTask?.cancel()
    guard settings.previewPaneEnabled, let id = selectedID else {
        detail = nil
        return
    }
    loadDetail(for: id)
}
```

The `settings` `didSet` (`:35-45`) gains a second real-change branch, mirroring the
quick-strip one (and like it, guarded so the `update(settings:)` push AppDelegate does on
every settings write, `AppDelegate.swift:67`, is a no-op unless the flag actually
flipped):

```swift
if settings.previewPaneEnabled != oldValue.previewPaneEnabled {
    peekedID = nil                 // the pane replaces (or removes) the peek surface
    refreshDetailForSelection()    // on: load for the current selection; off: clear
}
```

**The detail load and the stale-result discard.** The VM is `@MainActor`; `HistoryQuery`
is an actor. `loadDetail` runs one `Task` (MainActor-inherited; the only suspension is
the actor hop), and a result is published only if it still matches the selection:

```swift
/// In-flight detail load. Internal, not private, so tests `await detailTask?.value`
/// for determinism instead of sleeping (the fix-03 rule: no sleeps, no timeouts).
var detailTask: Task<Void, Never>?

func loadDetail(for id: UUID) {
    detailTask?.cancel()
    detailTask = Task { [weak self] in
        guard let self else { return }
        // Same injected clock as reload() -> recent(now:), so the expiry gate and
        // the schedule derivation can never disagree about "now" (fix-03 rule).
        let loaded = try? await self.query.fullPreview(for: id, now: self.now())
        // Discard a stale result: the selection may have moved while the actor
        // read ran. Without this, a slow load for row A could land after the user
        // arrowed to row B and show A's content under B's highlight.
        guard !Task.isCancelled, self.selectedID == id else { return }
        self.detail = loaded
    }
}
```

`cancel()` doesn't abort the GRDB read mid-flight; the post-await `isCancelled` +
`selectedID == id` pair is what guarantees a stale result is dropped rather than
published. `ItemDetail` is Sendable (value types only), so the actor-to-MainActor return
is clean under strict concurrency. A nil result (row gone, or expired per the gate)
publishes `detail = nil`, which renders the placeholder.

**Detail refresh triggers, exhaustively:**

| Trigger | Path | What happens |
|---|---|---|
| Arrow keys | `moveSelection` → `selectedID` didSet | peek clears; pane on → re-target load |
| Row click | `select(_:)` → didSet | same |
| Peek open | `togglePeek()` | `loadDetail(for: selectedID)` |
| Peek close | `togglePeek()` | `detail = nil`, task cancelled |
| Reload, selection survives | `refilter` assigns nothing | detail kept; correct, every `ItemDetail` field is immutable for a row's lifetime (it deliberately carries no pinned flag, the one mutable bit) |
| Reload, selected row gone (deleted / filtered / **expired via fix-03's scheduled fire**) | `refilter` re-points → didSet | peek clears; detail re-targets to the new selection or nil; the expired row's plaintext does not linger |
| Settings flip pane on/off | `settings` didSet | peek clears; on → load, off → clear |
| Panel hide | `panelDidHide()` (unchanged) | expiry schedule cancelled (fix-03); the retained VM keeps `detail`, and the next open's `onAppear → reload` re-points or re-affirms it before anything renders |

The expired-row case deserves the emphasis: fix-03 made an open panel drop expired rows
live (`scheduleExpiryReload`, `HistoryPanelViewModel.swift:257-267`). When that fire
removes the selected row, `refilter` re-points `selectedID`, the didSet fires, and the
pane's detail follows. The detail for a row that just expired must clear, not linger;
that is a test case, on the existing injected-clock harness.

## Mask routing (the pane body never bypasses the gate)

The row and strip cell render through `maskedDisplay(for:isMasked:)`
(`HistoryPanelViewModel.swift:348-353`). The detail body has no `HistoryRow`, so it gets
a sibling shim over the same `RowDisplayText` type (`:339-342`), placed next to
`maskedDisplay` so the predicate family stays in one file:

```swift
/// The detail counterpart of `maskedDisplay`: one routing for the pane and the peek,
/// so neither can leak with its own `if`. A masked body (the Core gate fired before
/// decrypt, so there is no content here at all) or recording-masked mode renders
/// blocks. The count is a CONSTANT: the detail must not leak any length signal for
/// a secret (the row clamps on its snippet; the detail has none to clamp on).
public func detailDisplay(for detail: ItemDetail, isMasked: Bool) -> RowDisplayText {
    if isMasked { return .masked(count: 12) }
    switch detail.body {
    case .masked: return .masked(count: 12)
    case .text(let text): return .text(text.isEmpty ? "(empty)" : text)
    }
}
```

Note the layering: a credential's `ItemDetail` **never contains content** (the
`shouldMaskPreview` gate ran in Core before any decrypt; `body == .masked` carries
nothing), so `detailDisplay`'s masked branch is defense in depth plus the recording
mask, not the primary guard. `DetailPaneView` renders whatever `RowDisplayText` the shim
returns and adds the lock + "Hidden (credential)" caption for the masked case; it never
touches `detail.body` directly.

## The window-width interaction

The pane (200pt + 1pt divider) makes a pane-on window wider than the 520 single column.
ux #2: "520pt wide single-column, ~720pt with the preview pane." So window size is now a
function of **two** inputs: `displayMode` (`.strip`/`.full`) AND
`settings.previewPaneEnabled`.

### Decided: compute the size from `(displayMode, previewPaneEnabled)`; no third mode

This was an open question; the orchestrator and user locked it: the pane is a *width* of
`.full`, not a new `PanelDisplayMode` case. `displayMode` stays `.strip`/`.full`; the
size lookup reads `settings.previewPaneEnabled` on top of it. Rationale: the pane
interacts with selection/peek but not with the strip↔full *toggle* matrix (⌥⌘V cycles
strip → full → re-raise via `PanelShowPolicy.steps`, `PanelShowPolicy.swift:27-33`,
unchanged); a `.fullWithPreview` case would have to be threaded through every place that
matches on `displayMode` (the `HistoryPanelView` switch, `requestOpen`, `expandToFull`,
`ArrowNavigation.selectionOffset`, the `PanelShowPolicy` matrix and its tests) for a
difference that is purely a width. The strip is unaffected by the pane (a 1040×140
glance bar has no detail column).

### The size source (single source, read by both SwiftUI and AppKit)

Extend `QuickStripView`'s constants block (`QuickStripView.swift:20-27`, the existing
single source the resize already reads):

```swift
// QuickStripView (the one place the SwiftUI .frame and the window size both read)
public static let cellCount = 9
public static let fullSize  = CGSize(width: 520,  height: 560)   // unchanged
public static let stripSize = CGSize(width: 1040, height: 140)   // unchanged
public static let paneWidth: CGFloat = 200                        // detail column (new)
public static let fullWithPaneSize = CGSize(width: 721, height: 560) // 520 + 1 divider + 200 (new)
```

`AppDelegate.sizeWindow` grows the second input (replacing `:182-186` and `:188-190`):

```swift
private func sizeWindow(for mode: PanelDisplayMode, previewPaneEnabled: Bool) {
    let size: CGSize
    switch mode {
    case .strip: size = QuickStripView.stripSize       // the pane never applies to the strip
    case .full:  size = previewPaneEnabled ? QuickStripView.fullWithPaneSize
                                           : QuickStripView.fullSize
    }
    panel?.setContentSize(size, anchoredTopLeft: true)
}

private func sizeWindowToMode() {
    sizeWindow(for: panelVM?.displayMode ?? .full,
               previewPaneEnabled: panelVM?.settings.previewPaneEnabled
                   ?? settings.previewPaneEnabled)
}
```

The SwiftUI side reads the same constants: `fullBody`'s `.frame(width:)`
(`HistoryPanelView.swift:50`, today hard-coded 520) becomes
`fullWithPaneSize.width` when `viewModel.settings.previewPaneEnabled` is on,
`fullSize.width` when off, so the hosted content and the window can't drift (the
single-source discipline ui-06 used).

### The resize trigger (final form, verified against the post-fix-01/03 sink)

The current sink (`AppDelegate.swift:235-239`) is `vm.$displayMode.dropFirst()
.removeDuplicates().receive(on: RunLoop.main).sink { sizeWindow(for: $0) }`. A
`previewPaneEnabled` flip must ALSO resize the open window. The replacement, in
`openPanel()` where the current sink is built:

```swift
// Resize whenever the (mode, pane) pair changes: strip <-> full flips (ui-06) and
// live preview-pane toggles (ui-05). combineLatest, not merge: the size is a
// function of the PAIR, and reading the other half off self inside the sink would
// hit @Published's willSet staleness (the same trap the VM's CombineLatest init
// comment documents). The inner removeDuplicates keep the unrelated settings
// writes update(settings:) pushes on every edit from re-emitting; dropFirst()
// skips the subscription-time pair (the initial size is set synchronously by
// sizeWindowToMode() before show(), exactly as today).
displayModeObserver = vm.$displayMode.removeDuplicates()
    .combineLatest(vm.$settings.map(\.previewPaneEnabled).removeDuplicates())
    .dropFirst()
    .removeDuplicates(by: ==)
    .receive(on: RunLoop.main)
    .sink { [weak self] mode, paneOn in
        self?.sizeWindow(for: mode, previewPaneEnabled: paneOn)
    }
```

The app owns the window, so the resize decision stays in `AppDelegate` (the ui-06
layering rule: VM/View stay window-free). Anchoring stays **top-left**
(`setContentSize(_, anchoredTopLeft: true)`), so turning the pane on grows the window to
the right/down from the same top-left and clamps onto the active screen
(`PanelWindow.clampOntoActiveScreen()`, `PanelWindow.swift:133-139`), multi-monitor safe
and already shipped. No new window code; only the size lookup and the widened trigger.

## The Settings change

In `ViewSettingsControls` (`SettingsView.swift:41-70`), pull BOTH **Show preview pane**
and **Paste on select** out of the `.disabled(true)` `Group` (`:61-65`) so they're
interactive. ui-05 makes `previewPaneEnabled == false` reachable, which is exactly the
precondition ui-03 named for un-disabling paste-on-select (its branch `pasteOnSelect &&
!previewPaneEnabled` can now be true):

```swift
Picker("Row density", selection: $settings.rowDensity) { … }        // ui-01/ui-04, live
Picker("Type indicator", selection: $settings.typeIndicator) { … }  // ui-04, live
Toggle("Inline row actions", isOn: $settings.inlineActions)         // ui-03, live
Toggle("Quick-strip mode", isOn: $settings.quickStripMode)          // ui-06, live
Toggle("Show preview pane", isOn: $settings.previewPaneEnabled)     // ui-05, NOW live
Toggle("Paste on select", isOn: $settings.pasteOnSelect)            // logic ui-03, toggle NOW live (ui-05)
```

The `.disabled(true)` `Group` is then empty: remove it and the "Dimmed options…" caption
(no remaining control lands disabled). Update the comment at `:44-49` to record that all
six view controls ship as of ui-05.

**Confirm the tap-action end to end (ui-03's dormant logic activates).** With the pane
OFF and paste-on-select ON, `tapAction()` returns `.paste`, and the body-tap handler in
`rowList` (`HistoryPanelView.swift:200-208`) pastes. With the pane ON, `tapAction()`
returns `.select`, so a click selects to drive the detail. Both paths already exist and
the four-way matrix is already unit-locked
(`testTapActionPastesOnlyWhenPasteOnSelectAndPreviewOff`,
`HistoryPanelViewModelTests.swift:335-347`); ui-05 only makes the settings reachable, so
no new tap-action test is needed, just the user's live check.

**Live snap.** Flipping **Show preview pane** in the popover or the View tab must
re-render the open panel (show/hide the detail column) AND resize the window. The
re-render is free (`fullBody` reads `viewModel.settings`, `@Published`); the resize is
the combineLatest trigger above; the detail load/clear is the `settings` didSet branch.
Mirror the comment ui-06 left for the quick-strip live snap.

## Security invariants (stated explicitly)

- **Expiry-gate-before-everything (fix-02).** `fullPreview` includes
  `notExpiredCondition` in its `items` fetch and binds `now`; an expired unpinned row
  returns nil before any metadata read or decrypt, exactly like `pasteRequest`. An
  expired pinned row still works (pin is the explicit keep). One predicate, three
  content queries (`recent`, `pasteRequest`, `fullPreview`); they cannot drift.
- **Mask-before-decrypt for the pane and the peek (the central invariant).**
  `fullPreview` runs `shouldMaskPreview(...)` BEFORE any ciphertext SELECT /
  `crypto.open`; a credential / redacted / credential-shaped-label row decrypts
  **nothing** and returns `body == .masked`. Same ordering `previewText` proves
  (`HistoryQuery.swift:204-206`), tested directly here.
- **The content source.** The pane/peek body is the FULL plain text for non-secret,
  non-expired rows only, in memory, never persisted, never logged. The body renders
  through one mask path (`detailDisplay`) so a secret is the lock + blocks, never
  content.
- **A credential pane shows metadata only.** Lock glyph + "Hidden (credential)" + byte
  size, UTIs, source, captured time, TTL. No content, and no length signal at all: the
  masked block count is the constant 12 (the row's `[8,28]` clamp doesn't apply; there
  is no snippet to clamp on).
- **Recording-masked mode masks the pane.** `detailDisplay` takes `isMasked`; when true,
  the body masks regardless of type, exactly as the rows do. (The decrypt still runs,
  matching the row path; the window-level capture exclusion is the recording-time
  guarantee, the mask is the on-glass one.)
- **One predicate family, no divergence.** `shouldMaskPreview` (Core) and
  `maskedDisplay`/`detailDisplay` (UI): the pane, the peek, the row, the strip cell, and
  the paste-conceal flag all read it; none gets its own `if`.
- **UTIs are metadata, not decrypt.** The format list SELECT names only `uti, byte_size`
  on the `(item_id, uti)` primary key (`ClipStore.swift:56`); no payload is opened to
  list its formats or sizes.
- **No plaintext lingers behind a closed surface.** Closing the peek, flipping the pane
  off, and losing the selected row (delete / filter / TTL fire) all nil the published
  `detail` and cancel the in-flight task; a stale load result is discarded by the
  `selectedID == id` check before publish.
- **Screen-capture protection holds.** Same `PanelWindow`, `sharingType` untouched
  (`PanelWindow.swift:46`), no second window; the wider pane-on window and any longer
  on-screen plaintext are still excluded from screen recording (release `.none`).
- **No new entitlement, nothing leaves the device.** A layout/width change + an
  in-memory, mask-gated, expiry-gated read. Peek is pure VM/selection state.
- **Concurrency stays clean.** New VM state is `@Published` value types; `togglePeek` /
  the didSet seams are `@MainActor`; `fullPreview` runs on the `HistoryQuery` actor and
  returns a Sendable `ItemDetail`; `loadDetail`'s task publishes back on the MainActor
  with the stale-discard guard. The key monitor reads Sendable primitives off the
  `NSEvent` before isolation, as today.

## Test plan

XCTest, matching the suite. VM-contract tests extend
`Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` (the `makeViewModel` /
`makeViewModelWithStore` + `insertTextItem` harness, `:26-108`). The expired-detail case
goes on the fix-03 injected-clock harness in
`Tests/CopyNestUITests/HistoryPanelExpiryReloadTests.swift` (`MutableClock` `:32-37`,
`ExpirySchedulerSpy` `:41-70`, `makeVM` `:76-91`): **no sleeps, no timeout
expectations**; async detail loads are awaited via the internal `detailTask?.value`
handle, the same determinism style. The new query's security tests go in a new
`Tests/CopyNestCoreTests/HistoryQueryFullPreviewTests.swift` over the shared
`ClipStoreTestCase` harness, paralleling `HistoryQueryPreviewTests` and the
`pasteRequest` expiry pair in `HistoryQueryExpiryTests.swift:67-77`. Peek toggle, the
selection seam, and the mask routing are pure VM/query logic and need no view; the
detail render, the window width, and the live tap-action are **manual checks for the
user** (below).

### `HistoryPanelViewModelTests.swift` (added cases)

| # | Test | Intent | Assertions |
|---|---|---|---|
| 1 | `testTogglePeekOpensThenClosesOnSelected` | Space peeks the selected row, Space again closes. | pane off; select `b`; `togglePeek()` → `peekedID == b`; `togglePeek()` → `peekedID == nil` and `detail == nil`. |
| 2 | `testTogglePeekIsNoOpWithoutSelection` | Space on an empty list does nothing. | `rows = []`, `selectedID == nil`; `togglePeek()` → `peekedID == nil`. |
| 3 | `testTogglePeekIsNoOpWhenPaneIsOn` | Peek is the pane-off surface. | pane on; select `b`; `togglePeek()` → `peekedID == nil`. |
| 4 | `testMoveSelectionClearsPeek` | Arrowing away closes an open peek (explicit-reveal UX). | pane off; peek `b`; `moveSelection(by: 1)` → `peekedID == nil`. |
| 5 | `testSelectDifferentRowClearsPeek` | The click path clears too (the didSet seam covers every writer). | pane off; peek `b`; `select(c)` → `peekedID == nil`. |
| 6 | `testReselectingSameRowKeepsPeek` | The `oldValue != selectedID` guard: a no-op re-assignment doesn't close the peek. | pane off; peek `b`; `select(b)` → `peekedID == b`. |
| 7 | `testSelectionChangeLoadsDetailForNewSelection` | Pane on: the detail re-targets on selection change. | store-backed; pane on; reload; `select(row)`; `await detailTask?.value` → `detail?.id == row`. |
| 8 | `testStaleDetailResultIsDiscarded` | A slow load for A never publishes under B. | store-backed; pane on; `select(a)` then immediately `select(b)`; await both tasks → `detail?.id == b`, never `a`. |
| 9 | `testPaneFlipOffClearsDetailAndPeek` | Settings flip: off clears, on reloads. | detail loaded; push settings with pane off → `detail == nil`, `peekedID == nil`; push pane on; `await detailTask?.value` → `detail?.id == selectedID`. |
| 10 | `testDetailDisplayMasksCredentialDetail` | The shim masks a masked body. | `body == .masked` → `detailDisplay(..., isMasked: false) == .masked(count: 12)`, never text. |
| 11 | `testDetailDisplayMasksWhenRecording` | Recording masks the pane body. | `body == .text("plain")` + `isMasked: true` → `.masked(count: 12)`. |
| 12 | `testDetailDisplayShowsTextOtherwise` | No over-masking; the empty marker. | `.text("a\nb")` → `.text("a\nb")` (newlines kept); `.text("")` → `.text("(empty)")`. |

### `HistoryPanelExpiryReloadTests.swift` (added case)

| # | Test | Intent | Assertions |
|---|---|---|---|
| 13 | `testExpiryFireClearsDetailOfExpiredRow` | fix-03's scheduled fire must not leave a dead row's plaintext in the pane. | pane on; TTL row selected, detail loaded (`await detailTask?.value`); advance `clock` past the boundary; `await spy.fire()`; await the re-targeted task → `detail` is nil or a surviving row's, never the expired row's id/content. |

### `HistoryQueryFullPreviewTests.swift` (new: the security tests)

| # | Test | Intent | Assertions |
|---|---|---|---|
| 1 | `testPlainRowFullPreviewReturnsFullUncappedText` | A non-secret row decrypts to the FULL text. | insert a >140-char multi-line clip; `body == .text(full)`; length > 140 (no cap) and `\n` preserved (no collapse, unlike `previewText`). |
| 2 | `testCredentialRowFullPreviewMasksNoDecrypt` | A credential decrypts **nothing**. | insert `ghp_…` as `.credential`; `body == .masked`; the token string appears nowhere in the detail (mirror `testCredentialRowYieldsEmptyPreview`). |
| 3 | `testRedactedRowFullPreviewMasks` | The `redacted` flag masks independent of type. | `.text` + `redacted: true` → `.masked`. |
| 4 | `testCredentialShapedLabelFullPreviewMasks` | A mis-promoted secret (label gate) masks. | `.text` + `[.githubPAT]` → `.masked` (mirror the preview test). |
| 5 | `testFullPreviewListsFormatsFromMetadata` | The format list is a metadata read, no decrypt. | insert a multi-UTI item (plain + rtf); `formats` lists both UTIs + byte sizes; ALSO present on a masked row (metadata survives the mask). |
| 6 | `testFullPreviewDecryptFailureDegrades` | Tampered ciphertext degrades safely, doesn't throw. | tamper the ciphertext (as `testDecryptFailureYieldsEmptyNotCrash` does); `body == .text("")`, no throw. |
| 7 | `testFullPreviewMissingRowReturnsNil` | A gone row yields nil. | `fullPreview(for: UUID(), now:)` → nil. |
| 8 | `testFullPreviewReturnsNilForExpiredUnpinnedRow` | **The fix-02 gate: expired means unreadable, before decrypt.** | insert with `expiresAt: now - 60`; `fullPreview(for: id, now: now)` → nil (mirror `testPasteRequestReturnsNilForExpiredUnpinnedRow`; fixed `now`, no clock dependence). |
| 9 | `testFullPreviewStillWorksForExpiredPinnedRow` | Pin is the explicit keep, everywhere. | insert pinned with `expiresAt: now - 60`; `body == .text("pinned past TTL")` (mirror `testPasteRequestStillWorksForExpiredPinnedRow`). |

Cases VM-1..6 are the peek + selection-seam contract. VM-7..9 and Expiry-13 are the
detail lifecycle (re-target, stale discard, settings flip, TTL fire). VM-10..12 and
Query-1..9 are the security core: the expiry gate refuses before decrypt, the mask gate
runs before decrypt, secrets never decrypt, recording masks, and the format list is
metadata. The tap-action matrix is already covered
(`testTapActionPastesOnlyWhenPasteOnSelectAndPreviewOff`); ui-05 adds no duplicate.

**On the view and the window.** The `DetailPaneView` render (full text vs lock+metadata,
the UTI line), the in-list peek expansion, the **window width** (520 ↔ 721 on the pane
toggle, top-left anchored, on the active screen), and the live tap-action (pane-off
click pastes, pane-on click selects) have no headless assertion surface; they are live
checks **handed to the user** (this loop runs no live automation; see the
done-criteria). The VM/query tests cover the logic they call into.

Run with `swift test` (or `make test`). The suite is currently **166 green**
(`PROGRESS.md`, fix-03); this adds 13 VM/UI + 9 query tests, so expect **≈188**.

## Done-criteria checklist

Restated from `ui-05-preview-pane-peek.md` "Done when", each with how it's verified.
Live-UI items are **handed to the user to check manually**; this plan-loop pass runs no
live automation.

- [ ] **Arrowing updates the detail pane when it is on.** ↑/↓ move `selectedID` (fix-01's
      `moveSelection`, already tested); the didSet re-targets `loadDetail`. *Verify:* VM
      tests 7-8; **user check**: pane on, ↑/↓, the detail follows the highlighted row.
- [ ] **Space peeks and closes the preview when the pane is off.** `togglePeek()` flips
      `peekedID`; the peek renders `DetailPaneView` inline. *Verify:* VM tests 1-6;
      **user check**: pane off, Space → in-list preview expands; Space again → closes;
      Space while typing a search query → inserts a space, no peek.
- [ ] **The pane/peek shows content + provenance.** Byte size, UTIs, source app, captured
      time, TTL; full multi-line text for non-secret rows. *Verify:* query tests 1, 5;
      **user check** for the render.
- [ ] **An expired row is not previewable.** `fullPreview` refuses expired unpinned rows
      before any decrypt; a TTL fire clears an open detail. *Verify:* query tests 8-9 +
      expiry-harness test 13.
- [ ] **A credential pane/peek shows the lock + metadata, never content.**
      Mask-before-decrypt. *Verify:* VM test 10 + query tests 2-4; **user check**: select
      a credential row, confirm lock + metadata, no secret.
- [ ] **Recording-masked mode masks the pane.** *Verify:* VM test 11; code review of
      `detailDisplay`.
- [ ] **No new persisted/logged plaintext; gates run first.** *Verify:* code review of
      `fullPreview` (expiry condition in the WHERE; mask gate before any ciphertext
      SELECT; no new column; no content log) + query tests 2-4, 8; grep the diff for a
      cleartext column or content logging: none.
- [ ] **The window widens for the pane and shrinks without it, anchored + on-screen.**
      520 ↔ 721 on the `previewPaneEnabled` toggle, top-left anchored, screen-clamped.
      *Verify:* code review of `sizeWindow(for:previewPaneEnabled:)` + the combineLatest
      trigger; **user check**: toggle the pane, the window grows/shrinks and stays
      on-screen near a screen edge.
- [ ] **Both toggles are usable and effective.** **Show preview pane** and **Paste on
      select** out of the `.disabled(true)` group; flipping the pane re-renders +
      resizes live; with the pane off + paste-on-select on, a body click pastes and
      closes. *Verify:* code review + the existing tap-action matrix test; **user
      check** end to end.
- [ ] **Helpers reachable from the test targets via `@testable`.** `togglePeek` /
      `peekedID` / `detail` / `detailTask` / `detailDisplay` / `fullPreview` /
      `ItemDetail` are `public`/`internal`, not `private`. *Verify:* the new tests
      compile and run.
- [ ] **`swift build` and `swift test` green (≈188).**

## Resolved decisions and deferred scope

The six questions the first draft flagged are decided; none remains open. The
implementer makes no further calls.

1. **Content source: full decrypted text via `fullPreview` (decided).** The snippet-only
   alternative is rejected (see "The security decision"). Constraints 1-7 there are
   binding and each is a direct test.
2. **Window width from `(displayMode, previewPaneEnabled)`; no third
   `PanelDisplayMode` case (decided).** The pane is a width of `.full`, not a mode; it
   never joins the ⌥⌘V cycle.
3. **Space-peek gated like bare-1-9 (decided).** Space peeks only when
   `searchText.isEmpty` (and `.full` mode); a space mid-search inserts a space.
4. **Pane action buttons deferred (decided).** Read-only surface this plan; Paste /
   Paste as text / Save / Transform come later (↩, inline Paste, and ⌘1-9 already paste
   the selected row).
5. **Arrowing away clears the peek (decided).** Space is an explicit reveal each time;
   the selection seam enforces it for every selection writer.
6. **Text preview only (decided).** No image thumbnails, no blob/decode path yet; the
   image variant (dimensions + "EXIF stripped") lands with the blob storage work.
   `DetailPaneView` renders an image-only clip as metadata + "(no text content)" via the
   empty-body marker.

Residual risks, watched but accepted:
- `fullPreview` is a second decrypt-for-display surface; a future edit that reorders the
  gate would leak on selection. Mitigation: query tests 2-4 fail on any reorder (the
  same mutation-proof style fix-02 used for the marker skips is worth re-running by
  hand: move the gate below the payload SELECT and watch them fail).
- The published `detail` holds full plaintext while the pane shows it. Mitigation: every
  close/flip/expiry path nils it (tested); the window is capture-excluded; feature-05's
  lock/panic path should add `detail`/`peekedID` to its wipe list (note for that plan).

---
*Generated: 2026-06-09*
*Based: docs/plan/ui-05-preview-pane-peek.md, docs/plan/ui-06-quick-strip-mode-detailed.md + ui-03-inline-actions-paste-on-select-detailed.md (format model), docs/feature-implementation.md §7 (Preview pane / Preview peek rows), docs/ui-design.md §6.3/§11, docs/ui/ux-design.html #2/#5, docs/plan/PROGRESS.md (feature-01 mask-before-decrypt, ui-01, ui-03 paste-on-select split, ui-06 maskedDisplay + displayMode/resize seam), CLAUDE.md §5/§6/§7, Sources/CopyNestUI/Panel/{HistoryPanelView.swift,HistoryPanelViewModel.swift,HistoryRowView.swift,QuickStripView.swift,PanelWindow.swift,RowAppearance.swift}, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestCore/Storage/{HistoryQuery.swift,ClipStore.swift}, Sources/CopyNestCore/Models/{Settings.swift,ClipItem.swift,PasteboardMarkers.swift}, Sources/CopyNestCore/Security/PasteCoordinator.swift, Tests/CopyNestUITests/HistoryPanelViewModelTests.swift, Tests/CopyNestCoreTests/{HistoryQueryPreviewTests.swift,ClipStoreTestCase.swift}*
*Prompt: Expand the ui-05 light plan into an implementation-ready plan: the preview pane (master-detail, ~200pt) + Space peek, arrow-key nav as a prerequisite (selectNext/selectPrevious on the VM + ↑/↓ in the key monitor), the window-width interaction over (displayMode, previewPaneEnabled) reusing the ui-06 resize seam, enabling the previewPaneEnabled + pasteOnSelect toggles (activating ui-03's dormant logic), and centrally the security fork — Option A (no new decrypt, show row.preview) vs Option B (a mask-gated full-content fullPreview that runs shouldMaskPreview before any decrypt) — with a recommendation (B) and the exact mask-before-decrypt / in-memory / recording-mask / UTIs-from-metadata constraints.*

*Updated: 2026-06-13 01:40:00*
*Based: docs/plan/PROGRESS.md (fix-01 arrow nav + show policy, fix-02 notExpiredCondition invariant + recording mask, fix-03 injected clock + scheduleExpiryReload + PanelWindow.onHide), current source at HEAD cb339d2: Sources/CopyNestUI/Panel/{HistoryPanelViewModel.swift,HistoryPanelView.swift,QuickStripView.swift,PanelWindow.swift,PanelShowPolicy.swift,HistoryRowView.swift}, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestCore/Storage/{HistoryQuery.swift,ClipStore.swift}, Sources/CopyNestCore/Security/PasteCoordinator.swift, Tests/CopyNestUITests/{HistoryPanelViewModelTests.swift,HistoryPanelExpiryReloadTests.swift}, Tests/CopyNestCoreTests/{HistoryQueryPreviewTests.swift,HistoryQueryExpiryTests.swift,ClipStoreTestCase.swift}, docs/ui-design.md §6.3, CLAUDE.md §5/§6/§7*
*Prompt: Revise the ui-05 detailed plan in place to be implementation-ready against post-fix-01/02/03 reality: lock the decided choices (full-content fullPreview, Option-B-only; width from (displayMode, previewPaneEnabled); Space gated like bare-1-9; read-only pane; arrowing clears the peek; text-only preview), replace the obsolete arrow-nav prerequisite with the shipped moveSelection/ArrowNavigation and a selectedID-didSet peek-clear/detail-retarget seam, add the fix-02 expiry gate to fullPreview(for:now:) with the matching test pair, thread the fix-03 injected now() into the detail load, specify the stale-result discard and the combineLatest resize subscription, re-derive all file:line citations, and update the test plan to the 166-test baseline (expected ≈188).*
