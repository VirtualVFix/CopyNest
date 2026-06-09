# UI 06 · Quick-strip mode: detailed implementation plan

**Track:** UI  **Order:** 6  **Status:** Done* (2026-06-09; live UI screenshot pass deferred)  **Depends on:** ui-01 (view settings), ui-02 (quick numbers), infra-02 (panel paste wiring)
**Companion to:** `docs/plan/ui-06-quick-strip-mode.md` (scope + done-criteria)

This is the implementation-ready plan. It names the exact files, the new view, the
`displayMode` state, the precise ⌥⌘V matrix, the size constants, and the
window-resize mechanism that is the one real AppKit risk in this task. The strip
shows up to the nine most-recent clips in a wide-short bar; open, glance, click; ⌥⌘V
again expands to the full panel. No new reads, no decrypt surface, no entitlement:
the strip is a second **layout** over the **same** `HistoryPanelViewModel`, the same
`rows`, the same masked `preview`, and the same secure `pasteRow(at:)` path the list
already uses.

One sentence frames the whole design: **the strip is a view swap, not a data path.**
Everything security-load-bearing (the mask gate, the decrypt-on-paste path, the
quick-number key monitor) is reused verbatim; the only genuinely new code is a
compact cell view, a `@Published displayMode` enum, the hotkey toggle, and a window
`setContentSize` call.

## Overview

ui-01 added `settings.quickStripMode` to `AppSettings`
(`Sources/CopyNestCore/Models/Settings.swift:35`, default `false` at `:162`),
persisted and synced, with the toggle present in `ViewSettingsControls` but inside
the `.disabled(true)` group (`SettingsView.swift:62`). **Do not re-add the field.**

ui-02 gave the panel its quick numbers: `HistoryRowView` draws a 1-9 badge on the
first nine rows, and the `PanelWindow`-scoped local key monitor in
`HistoryPanelView.installKeyMonitor()` (`HistoryPanelView.swift:43-79`) binds ⌘1-9
(always) and bare 1-9 (when search is empty) to `viewModel.pasteRow(at:)`, plus ↩ /
⌥↩ to `pasteSelected`. The monitor gates on `event.window is PanelWindow`
(`:46`), **not** on which SwiftUI view is mounted, so it keeps firing for the strip
view with no change as long as the strip lives in the same `PanelWindow`.

infra-02 gave the panel its secure paste path: the VM's `onPaste: (UUID, Bool)`
callback (`HistoryPanelViewModel.swift:31`), `pasteRow(at:asPlainText:)` (`:86-89`)
and `pasteRow(id:asPlainText:)` (`:93-95`), wired in `AppDelegate.openPanel()`
(`AppDelegate.swift:155`) to `paste(rowID:asPlainText:)` which decrypts, places, and
hides the panel (`:171-183`). The strip's click and quick-number paste route through
the identical methods; nothing new touches decrypt.

`PanelWindow` (`PanelWindow.swift`) is the constraint that shapes this plan. It is a
**fixed** 520×560 `NSPanel` built with a literal `contentRect`
(`PanelWindow.swift:19`); the `NSHostingView` is pinned edge-to-edge to a container
view by Auto Layout (`:41-51`), so **the window does not resize to its SwiftUI
content.** A SwiftUI `.frame(width:height:)` inside the hosting view only clips or
letterboxes; the *window* stays 520×560 until something calls `setContentSize` /
`setFrame` on it. `show(near:)` either `setFrameTopLeftPoint` or `center()`s, then
`makeKeyAndOrderFront`; `hide()` is `orderOut` (`:54-65`). `hidesOnDeactivate = true`
(`:26`) means a click outside closes the panel (today's only close paths are the X
button → `viewModel.close()`, click-away, and the menu). There is **no ⌥⌘V toggle and
no ⎋ handler** today; `openPanel()` builds the panel once and a second call just
re-shows it (`AppDelegate.swift:143-148`).

ui-06 does five things, across `CopyNestUI` and `CopyNestApp`:

1. **VM:** add a `@Published displayMode: PanelDisplayMode` (`.strip` / `.full`), the
   pure helper `openModeForCurrentSettings()`, the strip-mode toggle entry point
   `requestOpen()` and `expandToFull()`, and `resetForClose()`. Add a derived
   `stripRows` (first ≤ N rows) so the cell count logic is testable. None of these
   read content; they decide layout and pick the first ≤ N existing `rows`.
2. **New `QuickStripView`:** a wide-short horizontal bar of up to N cells over the
   **same** VM, each cell reusing `PrimaryType.indicatorColor` / `iconName`
   (RowAppearance), the quick-number badge idea (ui-02), the masked `preview`, and an
   `onTapGesture` → `viewModel.pasteRow(at:)`.
3. **A switch in `HistoryPanelView`:** the existing body becomes a thin branch on
   `viewModel.displayMode` between `QuickStripView` and today's full content, with
   the frame size driven by the mode. The key monitor and `onAppear`/`onDisappear`
   stay at this top level so both modes share them.
4. **`PanelWindow`:** add a `setContentSize(_:anchoredTopLeft:)` resize helper (and a
   `displaySize` for each mode), so the window can switch between the strip and full
   `NSSize` while staying anchored sensibly on the active screen.
5. **`AppDelegate`:** `openPanel()` sets `vm.displayMode` from settings before
   showing and sizes the window to match; the ⌥⌘V handler becomes
   `showOrToggleStrip()` implementing the matrix (closed → open; strip → expand;
   full → re-show), observing `vm.$displayMode` to resize the window when the mode
   flips. `SettingsView` un-disables the **Quick-strip mode** toggle.

Two facts shape the design, the same way they shaped ui-03/ui-04:

- **The window resize is the real footgun, and it lives in AppKit, not SwiftUI.**
  A SwiftUI `.frame` will not move the `NSPanel`. The plan puts the resize in
  `AppDelegate` (which owns the window) driven by a Combine subscription to
  `vm.$displayMode`, so the view declares *what* mode it is and the app makes the
  window *fit* it. See "The window-resize mechanism".
- **Testability lives in the VM, not the view body.** The mode decision
  (`openModeForCurrentSettings`), the toggle transitions (`requestOpen` /
  `expandToFull` / `resetForClose`), and the strip row selection (`stripRows`) are
  pure-ish VM logic reachable via `@testable import CopyNestUI`. The cell view and the
  window resize are **live UI** (below), like ui-04's bar render. The mask-in-cell
  decision is factored into a tiny shared helper so it *is* unit-tested (see Security).

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | Add `@Published var displayMode: PanelDisplayMode = .full`. Add `openModeForCurrentSettings() -> PanelDisplayMode` (`.strip` iff `settings.quickStripMode`). Add `requestOpen()` (sets `displayMode = openModeForCurrentSettings()`; the open-from-closed entry), `expandToFull()` (sets `.full`), `resetForClose()` (called on hide so next open starts at the open-default). Add `var stripRows: [HistoryRow] { Array(rows.prefix(QuickStripView.cellCount)) }` (or a free `stripCellCount` constant to avoid a view dependency in the VM, see note). Add the shared `maskedDisplay(for:isMasked:)` helper used by both the row and the strip cell. Keep `@MainActor`; the new published value is `Sendable`-clean. |
| `Sources/CopyNestUI/Panel/QuickStripView.swift` **(new)** | The compact horizontal strip: a `ScrollView(.horizontal)` of up to `cellCount` `StripCell`s over `viewModel.stripRows`, each with its quick-number badge, type color/icon from `RowAppearance`, a 2-line truncated **masked** preview, and `source · time` meta. Tap → `viewModel.pasteRow(at: index, asPlainText: false)`. A header line ("Recent clips · ⌥⌘V again for the full list"). Holds the `static let cellCount = 9` and `static let stripSize`/`fullSize` constants the resize reads. No content read beyond the same `row.preview` the list uses. |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | Branch `body` on `viewModel.displayMode`: `.strip` renders `QuickStripView(viewModel:)` at the strip frame; `.full` renders today's `VStack` content at `.frame(width: 520, height: 560)`. Keep `installKeyMonitor()` / `removeKeyMonitor()` and `onAppear`/`onDisappear` at the top level so both modes share the key monitor and the reload. The frame size per mode mirrors the window `displaySize` so the hosting content matches the window. |
| `Sources/CopyNestUI/Panel/PanelWindow.swift` | Add `func setContentSize(_ size: NSSize, anchoredTopLeft: Bool = true)` that resizes the panel in place, keeping the top-left corner fixed (so the strip appears where the panel's top would be) and re-clamping onto the active `NSScreen.visibleFrame` (multi-monitor safe, mirroring `center()`/`show(near:)`). Optionally take the initial `contentRect` from a passed size so the first show can be strip-sized. |
| `Sources/CopyNestApp/AppDelegate.swift` | In `openPanel()`: set `vm.displayMode = vm.openModeForCurrentSettings()` and size the window to the mode **before** `window.show()`. Subscribe to `vm.$displayMode` (a stored `AnyCancellable`) to call `panel?.setContentSize(...)` whenever the mode flips. Replace the hotkey/menu's bare `openPanel()` for the ⌥⌘V path with `showOrToggleStrip()` implementing the matrix; on `hide()` call `panelVM?.resetForClose()`. |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Move the **Quick-strip mode** `Toggle` out of the `.disabled(true)` group in `ViewSettingsControls` so it's interactive (it now drives a real open mode). Update the comment at `:44-49` to record that quick-strip ships in ui-06; leave preview-pane + paste-on-select disabled (ui-05). |
| `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` | Add the VM-contract tests: `openModeForCurrentSettings` strip-iff-quickStrip; the `requestOpen` / `expandToFull` / `resetForClose` matrix; `stripRows` picks the first ≤ N rows; strip-mode quick-number paste still routes through `onPaste`; `maskedDisplay` masks a credential/redacted row. (See Test plan.) |

**Why a new `QuickStripView.swift` and not a branch inside `HistoryPanelView.body`.**
The panel body's type-check budget is already tight: ui-01/ui-04 split the inline
cluster into a separate `@ViewBuilder` for exactly this reason
(`HistoryRowView.swift:66-67` notes "kept as a separate `@ViewBuilder` so `body` stays
inside the type-checker budget"). A full second layout inline in `body` would push it
over. A separate `QuickStripView` over the **same** `@ObservedObject` view model keeps
each body small, lets SwiftUI swap the whole subtree when `displayMode` flips, and
gives the strip cell its own file the way `HistoryRowView` is the list's row file.

## The strip layout design

### What a strip cell shows (reusing ui-02/ui-04, not reinventing)

Per the ux-design.html #2 strip mockup (`ux-design.html:1151-1160`) and the
`.strip-card` CSS (`:863-876`), each cell is a small fixed-width card stacking, top to
bottom:

```
┌──────────────┐
│ [T]        1 │  ← type icon (chip color) + quick-number badge (top-right)
│ Hey team.    │  ← masked preview, 2-line clamp, ~11.5pt
│ Pushed the…  │
│ Slack · 2 m  │  ← source · relative time, ~10pt secondary
└──────────────┘
```

| Element | Source (reused) | Notes |
|---|---|---|
| Quick-number badge `1`-`9` | ui-02 idea (`HistoryRowView.quickNumberBadge`, `:127-139`) | Cell index + 1; top-right of the card (mockup `.qkey`). Only the first ≤ 9 cells exist, so every cell has one. |
| Type icon | `row.primaryType.iconName` + `.indicatorColor` (`RowAppearance.swift:40-66`) | A small colored chip (mockup `.tchip`, 22×22). Reuse the chip glyph; the strip is too small for the bar variant, so the cell **always** uses the icon-chip form regardless of `settings.typeIndicator` (decision below). |
| Preview text | `row.preview`, through the **shared mask gate** | 2-line `.lineLimit(2)`, `.truncationMode(.tail)`, ~11.5pt. A masked row renders `▓` blocks, never preview (the central invariant). |
| Meta | `row.sourceAppName` + `row.capturedAt` (`style: .relative`) | One line, ~10pt secondary, mirrors `compactMetadata` (`HistoryRowView.swift:219-234`). |
| Selection | `viewModel.selectedID == row.id` | Accent-soft background + border (mockup `.strip-card.sel`), so the keyboard-selected cell reads as selected (↩ pastes it). |

Cell sizing from the mock: width **124 pt** (`.strip-card { width: 124px }`,
`:864`), inter-cell gap **8 pt**, card padding **9 pt**. The strip is a horizontal
`ScrollView` so more cells than fit can scroll, but the size constants below are
chosen so all 9 fit without scrolling at the strip width.

### N = 9 cells (aligned with quick numbers)

**Recommendation: N = 9**, matching the 1-9 quick-number keys exactly. The strip shows
`rows.prefix(9)`; cell *i* carries quick-number `i+1`; ⌘1-9, bare 1-9, and a click all
paste cell *i* via `pasteRow(at: i)`. Tying N to the quick-number range means every
visible cell has a working number key and there's no cell the keyboard can't reach.
The mock shows four cells (`:1155-1158`) but that's illustrative; nine is the honest
cap given the key range. If the orchestrator prefers a tighter strip (e.g. N = 5 or
N = 7 for a narrower window), it's a one-constant change (`QuickStripView.cellCount`)
and the size constants below scale with it; flagged in "Risks / open questions".

### Size constants (strip vs full)

```swift
// QuickStripView (the single source for both the SwiftUI frame and the window size)
static let cellCount = 9
static let fullSize  = CGSize(width: 520, height: 560)   // today's panel, unchanged
static let stripSize = CGSize(width: 560, height: 96)     // wide + short
```

`stripSize` width **560** holds nine 124-pt cells is *not* the goal (that would need
~1.2 kpt); the strip is a horizontal **scroll** view, so 560 pt shows ~4 cells (the
mock's count) and the rest scroll, while ⌘5-9 still paste the off-screen ones. Height
**96** fits: header line (~18) + card (type row ~22 + 2-line preview ~30 + meta ~14) +
vertical padding. These are starting numbers; the implementer tunes ±a few points live
so nothing clips, the way ui-04 tuned density numbers in the live pass. The constants
live on `QuickStripView` so the SwiftUI `.frame` and the AppKit window size read the
**same** value and can't drift (the same single-source discipline ui-04 used for
`indicatorColor`).

### The mask gate in the strip cell (central security invariant)

A strip cell shows a truncated preview, so a credential / redacted / recording-masked
clip **must** render `▓` (or the lock icon), never its preview text. This is the same
gate the list uses (`HistoryRowView.content`, `:177-190`):
`isMasked || row.redacted || row.primaryType == .credential`. To guarantee the strip
cell and the row can't diverge, factor the decision into one shared helper and have
**both** call it:

```swift
// HistoryPanelViewModel.swift (or RowAppearance.swift; internal, view-free, testable)
/// The on-screen text for a row's preview, applying the one mask gate. A credential,
/// a redacted row, or recording-masked mode yields `▓` blocks; otherwise the (already
/// length-capped) preview, or "(empty)". Shared by the list row and the strip cell so
/// neither can leak a masked secret. Pure → unit-testable.
static func maskedDisplay(for row: HistoryRow, isMasked: Bool) -> RowDisplayText {
    if isMasked || row.redacted || row.primaryType == .credential {
        return .masked(count: min(28, max(8, row.preview.count)))
    }
    return .text(row.preview.isEmpty ? "(empty)" : row.preview)
}
```

`HistoryRowView.content` is refactored to call this (no behavior change: it produces
the same `▓`/text it does today), and `QuickStripView`'s `StripCell` calls it too. The
strip never has its own `if`; it asks the shared helper. That makes the
"credential masks in the strip" claim a **unit test**, not just a live check (see Test
plan), which is stronger than ui-04's bar (verified live only). The strip cell, like
the row, acts on a row **id/index** for paste; it never decides anything from
`row.preview`.

### Type-indicator in the strip: always chip

`settings.typeIndicator` (chip vs bar) is a list-row setting. The strip card is too
small for a full-height bar and the mock draws a chip (`.tchip`), so the strip cell
**always** uses the chip form (`iconName` + `indicatorColor`) regardless of the
setting. This is a deliberate divergence: the bar variant is a per-row leading stripe
that has no meaning in a card. Both forms still read the one `indicatorColor` accessor,
so color stays consistent. Noted in "Risks / open questions" if the orchestrator wants
the strip to honor `bar` (e.g. a top color stripe on the card).

## The `displayMode` + ⌥⌘V toggle design

### Where the state lives

`displayMode` is a `@Published` on the **VM**, so the view (which subtree to render),
the window-resize subscription in `AppDelegate`, and the hotkey handler all read one
value:

```swift
public enum PanelDisplayMode: String, Equatable, Sendable { case strip, full }

// HistoryPanelViewModel
@Published public var displayMode: PanelDisplayMode = .full
```

Default `.full` so a VM built without quick-strip (every test, and the non-quick-strip
user) behaves exactly as today. The open path sets it from settings.

### The transition methods (pure, testable)

```swift
/// The mode a fresh open (from CLOSED) should start in: strip iff quick-strip is on.
public func openModeForCurrentSettings() -> PanelDisplayMode {
    settings.quickStripMode ? .strip : .full
}

/// Open-from-closed: pick the mode from settings. AppDelegate calls this before show.
public func requestOpen() {
    displayMode = openModeForCurrentSettings()
}

/// Strip → full expansion (the second ⌥⌘V while the strip is showing). Idempotent: a
/// second call on an already-full panel is a no-op (stays .full).
public func expandToFull() {
    displayMode = .full
}

/// Reset on hide so the NEXT open starts from the settings default again (so a panel
/// that was expanded to full this session re-opens as a strip next time, if quick-strip
/// is still on).
public func resetForClose() {
    displayMode = openModeForCurrentSettings()
}
```

`resetForClose()` is what makes the "hiding resets to the open-default for next time"
behavior (orchestrator lean #2) concrete: after a click-away or an X close, the next
⌥⌘V re-derives the mode from settings rather than remembering "we were full".

### The exact ⌥⌘V matrix

Driven by `AppDelegate.showOrToggleStrip()` (the new hotkey/menu entry), reading
`panel?.isVisible` and `panelVM?.displayMode`:

| `quickStripMode` | Panel state on ⌥⌘V | Action | Resulting window |
|---|---|---|---|
| **ON** | closed | build/show; `vm.requestOpen()` → `.strip` | strip (560×96) |
| **ON** | visible, `.strip` | `vm.expandToFull()` → `.full`; resize | full (520×560) |
| **ON** | visible, `.full` | **re-show** (raise/focus); no further expand | full (unchanged) |
| **OFF** | closed | build/show; `vm.requestOpen()` → `.full` | full (520×560) |
| **OFF** | visible, `.full` | **re-show** (raise/focus) | full (unchanged) |

Close stays on the existing paths: the X button (`viewModel.close()`), `hidesOnDeactivate`
click-away, and the menu. ⌥⌘V on a full panel does **not** close it (see the open
question below for the alternative).

```swift
// AppDelegate
private func showOrToggleStrip() {
    if panel?.isVisible == true, let vm = panelVM {
        if vm.displayMode == .strip {
            vm.expandToFull()          // strip → full; the $displayMode sub resizes the window
        } else {
            panel?.show()              // full already: just raise/focus (re-show)
        }
        return
    }
    openPanel()                        // closed: build/show; openPanel sets the mode from settings
}
```

`GlobalHotkey.registerShowHistory { [weak self] in self?.showOrToggleStrip() }` and
the menu's `.openHistory` case both call `showOrToggleStrip()`, so the hotkey and the
menu item behave identically (today both call `openPanel()`; this routes them through
the toggle). `openPanel()` keeps its build-once shape but now sets the mode and sizes
the window:

```swift
private func openPanel() {
    if let panel {
        panelVM?.requestOpen()         // closed→re-open default (full or strip per settings)
        sizeWindowToMode()             // match the window to the (re)chosen mode
        panel.show()
        panelVM?.onAppear()
        return
    }
    // …build vm + window as today…
    vm.displayMode = vm.openModeForCurrentSettings()   // before first show, no resize flash
    // …install the $displayMode resize subscription (below)…
    sizeWindowToMode()
    window.show()
}
```

**Recommendation on "full + ⌥⌘V":** keep it a **re-show** (raise/focus), not a close.
Rationale: ⌥⌘V is the "show me my clipboard" verb, not a toggle-visibility verb; making
it close-when-full overloads it and surprises a user who hit it to bring the panel
forward. Closing already has three discoverable affordances (X, click-away, menu). The
honest gap is that ⎋ is advertised in the footer/Keyboard reference
(`SettingsView.swift:279`) but **unwired** today; if the orchestrator wants a keyboard
close, the right fix is to wire ⎋ in the key monitor (a separate, small change, noted
as out of scope here), not to overload ⌥⌘V. Flagged as the main open question.

## The window-resize mechanism

This is the AppKit risk the task calls out, worked out concretely.

### Why SwiftUI alone can't do it

`PanelWindow` builds with a literal 520×560 `contentRect` and pins the `NSHostingView`
to the container with four edge constraints (`PanelWindow.swift:41-51`). The hosting
view fills the window; the window never asks the hosting view how big it wants to be.
So a SwiftUI `.frame(width: 560, height: 96)` on `QuickStripView` does **not** shrink
the window: the 96-pt content sits inside a still-560-pt-tall window (letterboxed by
the material background). The window's `NSSize` only changes when AppKit code calls
`setContentSize` / `setFrame`. This is the established fact the whole mechanism turns
on.

### Chosen mechanism: AppDelegate observes `vm.$displayMode` and resizes the window (option a)

**Pick: the AppDelegate (which owns the `panel`) subscribes to `vm.$displayMode` and
calls a `PanelWindow.setContentSize` for the mode's size.** Justification against the
alternatives:

- **(a) AppDelegate observes `$displayMode` and resizes (chosen).** The window is an
  AppKit object the AppDelegate already retains and drives (`show`, `hide`, build). The
  VM already publishes its state and the AppDelegate already pushes settings into the
  VM and reads its callbacks. Adding one `AnyCancellable` that maps a mode to an
  `NSSize` and calls `setContentSize` keeps the single owner of the window (the app) in
  charge of window geometry, and keeps the VM/View free of any window reference. It's
  the smallest change that respects the existing layering (View → VM → app, app → AppKit).
- **(b) SwiftUI reports desired size and a coordinator resizes.** Threading a
  `GeometryReader` / preference up to a coordinator that holds the window is more moving
  parts (a preference key, a coordinator, a window weak-ref) for the same result, and it
  couples the SwiftUI layer to window sizing. Rejected as heavier with no payoff: the two
  sizes are fixed constants, not content-derived, so there's nothing to *measure*.
- **(c) Make the hosting window size-to-fit (auto-resize to content).** Would mean
  dropping the fixed `contentRect` and letting the `NSHostingView`'s fitting size drive
  the window (e.g. `contentView` intrinsic size + remove the height constraint). That
  changes the panel's whole sizing model (today's 520×560 is deliberate and shipped),
  risks layout jitter as content changes, and is a bigger blast radius than this task
  warrants. Rejected: too invasive for a two-size switch.

### The resize helper on `PanelWindow`

```swift
// PanelWindow.swift
/// Resize the panel in place to `size`, keeping the TOP-LEFT corner fixed so the panel
/// grows/shrinks downward (the strip and the full panel share a top edge), then clamp
/// onto the active screen's visibleFrame so a grown panel never spills off-screen.
/// Multi-monitor safe: clamps against the screen the panel is currently on, mirroring
/// how `center()` / `show(near:)` already follow the active screen.
public func setContentSize(_ size: NSSize, anchoredTopLeft: Bool = true) {
    let topLeft = NSPoint(x: frame.minX, y: frame.maxY)   // remember the top-left
    super.setContentSize(size)                            // resizes from bottom-left by default
    if anchoredTopLeft {
        setFrameTopLeftPoint(topLeft)                     // re-pin the top-left
    }
    clampOntoActiveScreen()
}

private func clampOntoActiveScreen() {
    guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
    var f = frame
    f.origin.x = min(max(f.minX, visible.minX), visible.maxX - f.width)
    f.origin.y = min(max(f.minY, visible.minY), visible.maxY - f.height)
    setFrame(f, display: true)
}
```

Anchoring **top-left** is the right feel: the strip opens centered-ish near the top of
where the panel would be, and expanding to full grows the window **downward** from that
same top edge, so the rows the user is already looking at don't jump. (Anchoring the
*center* would shift the top edge up on expand, which reads as the panel "jumping".)
Multi-monitor: `clampOntoActiveScreen()` uses the panel's current `screen` (the one it's
on), the same active-screen discipline `show(near:)`/`center()` follow, so an expand on
a side monitor stays on that monitor.

### Where the subscription lives

```swift
// AppDelegate: stored alongside the other panel state
private var displayModeObserver: AnyCancellable?

// in openPanel(), after building vm + window, before first show:
displayModeObserver = vm.$displayMode
    .removeDuplicates()
    .receive(on: RunLoop.main)            // resize on the main actor (window mutation)
    .sink { [weak self] mode in self?.sizeWindow(for: mode) }

private func sizeWindow(for mode: PanelDisplayMode) {
    let size = mode == .strip ? QuickStripView.stripSize : QuickStripView.fullSize
    panel?.setContentSize(size)            // NSSize via CGSize
}

private func sizeWindowToMode() {
    sizeWindow(for: panelVM?.displayMode ?? .full)
}
```

`removeDuplicates()` avoids a redundant resize when the mode is set to the same value
(e.g. `expandToFull()` on an already-full panel, or `resetForClose()` to the same
default). `.receive(on: RunLoop.main)` keeps the window mutation on the main actor (the
VM is already `@MainActor`, but the explicit hop documents that the `setContentSize`
runs where AppKit requires). The subscription is built once in the build-once branch of
`openPanel()` and torn down implicitly when the AppDelegate dies.

Initial show: because `vm.displayMode` is set to the open-mode **before** the first
`window.show()` and `sizeWindowToMode()` runs before show, the panel appears already at
the right size with no resize flash. The window is initially built at the full
`contentRect` (`PanelWindow.swift:19`); if quick-strip is on, `sizeWindowToMode()`
shrinks it to the strip size before it's ordered front, so the user never sees a 560-tall
flash collapse to 96. (Alternative: pass the start size into the `PanelWindow` init so it
builds at strip size directly (cleaner, one extra init param); noted as optional.)

## The key-monitor / quick-number carry

The strip must keep ↩, ⌥↩, ⌘1-9, and bare 1-9 working. It does, **with no change to the
monitor**, because:

- `installKeyMonitor()` gates on `event.window is PanelWindow`
  (`HistoryPanelView.swift:46`), not on which SwiftUI subtree is mounted. The strip
  lives in the same `PanelWindow`, so the monitor fires identically.
- `installKeyMonitor()`/`removeKeyMonitor()` and `onAppear`/`onDisappear` stay at the
  **top level** of `HistoryPanelView.body`, outside the `displayMode` branch, so they're
  installed once for the panel's lifetime regardless of mode. (If the branch were a full
  `if/else` returning two different roots, keep the `.onAppear`/`.onDisappear` modifiers
  on the outer container so they don't re-run on a mode flip.)
- The monitor's actions are VM calls that are mode-agnostic: ↩ → `pasteSelected`
  (the strip sets `selectedID` to the keyboard-focused cell), ⌘1-9 / bare 1-9 →
  `pasteRow(at:)` (the strip's cells are `rows[0..<9]`, the same indices the keys map
  to). So a strip cell and a list row at index *i* paste the **same** clip for ⌘*(i+1)*.

One small addition: arrow-key navigation in the strip would be **horizontal** (← →)
vs the list's vertical, but arrow-nav isn't wired in either mode today (it's a tracked
gap), so ui-06 inherits the same "no arrow nav yet" state and doesn't add it. Selection
in the strip is set by click (and defaults to the first cell via `refilter()`'s
fall-back to `working.first?.id`, `HistoryPanelViewModel.swift:166-168`), so ↩ has a
target. Noted, not in scope.

## The Settings change

In `ViewSettingsControls` (`SettingsView.swift:50-66`), pull **Quick-strip mode** out
of the `.disabled(true)` `Group` so it's interactive (it now drives a real open mode),
leaving preview-pane and paste-on-select disabled (their effects need ui-05):

```swift
Picker("Row density", selection: $settings.rowDensity) { … }        // ui-01/ui-04, live
Picker("Type indicator", selection: $settings.typeIndicator) { … }  // ui-04, live
Toggle("Inline row actions", isOn: $settings.inlineActions)         // ui-03, live
Toggle("Quick-strip mode", isOn: $settings.quickStripMode)          // ui-06, NOW live
Group {
    Toggle("Show preview pane", isOn: $settings.previewPaneEnabled)   // ui-05
    Toggle("Paste on select", isOn: $settings.pasteOnSelect)         // logic ui-03, toggle ui-05
}
.disabled(true)
```

Update the comment (`SettingsView.swift:44-49`) to record that quick-strip ships
(ui-06) and drop it from the not-yet-shipped list; preview-pane + paste-on-select stay
disabled until ui-05.

**A subtlety to call out.** Flipping **Quick-strip mode** affects the **next open**,
not the currently-open panel mid-session: `requestOpen()` reads the flag when the panel
opens (or `resetForClose()` re-reads it on hide). If the user flips it in the panel's own
view-options popover **while the panel is open**, the live panel does **not** snap into a
strip under their cursor (that would be jarring); it takes effect on the next ⌥⌘V. This
is unlike density/indicator (which re-render live) and is the right call for a mode that
also resizes the window. State this in the comment and the done-criteria so it isn't read
as a bug. (If the orchestrator wants the live panel to switch immediately when the toggle
flips, that's a small addition: have the AppDelegate's settings push also call
`vm.requestOpen()` when `quickStripMode` changes; flagged as an open question.)

## Security invariants (stated explicitly)

- **The mask gate applies in strip cells (the central invariant).** Both the list row
  and the strip cell render their preview through the **one** `maskedDisplay(for:isMasked:)`
  helper, which masks on `isMasked || row.redacted || row.primaryType == .credential`
  exactly as `HistoryRowView.content` does today (`:177-190`). A credential / redacted /
  recording-masked clip shows `▓` blocks (or the lock chip), never preview text, in the
  strip just as in the list. There is no second, divergent gate; the strip has no
  preview-rendering `if` of its own. This is unit-tested (Test plan case for
  `maskedDisplay`), which is *stronger* than ui-04's live-only bar check.
- **No new read/decrypt surface.** The strip reads the same `HistoryRow.preview` the
  list reads (already length-capped and masked-for-secrets by `HistoryQuery.previewText`,
  `HistoryQuery.swift:180-198`). Paste reuses `pasteRow(at:)` → `onPaste` → the
  infra-02 `query.pasteRequest(for:)` → `PasteCoordinator` path, where the one decrypt
  happens and a secret is re-stamped ConcealedType. The strip opens no payload, calls no
  `crypto.open`, and adds no entitlement. It is a second **layout**, not a second data
  path.
- **Reuse, don't duplicate.** Strip cells reuse `PrimaryType.indicatorColor` /
  `iconName` (RowAppearance), the quick-number badge idea (ui-02), and the secure paste
  path. The window resize touches no content; it maps a mode enum to a fixed `NSSize`.
- **Concurrency stays clean.** The VM is `@MainActor`; `displayMode` is a `@Published`
  value type. The `$displayMode` subscription `.receive(on: RunLoop.main)` and runs the
  `setContentSize` on the main actor, where AppKit window mutation is required. No
  non-`Sendable` state crosses an isolation boundary; the published `PanelDisplayMode`
  is `Sendable`. The key monitor reads `Sendable` primitives off the `NSEvent` before
  hopping isolation exactly as today (`HistoryPanelView.swift:48-50`); the strip adds
  nothing there.
- **No new entitlement, nothing leaves the device.** A view swap + a window resize +
  the existing paste path.

## Test plan

XCTest, matching the suite. VM-contract tests go in
`Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` (extends the existing
`makeViewModel` / `makeViewModelWithStore` over an in-memory `ClipStore` +
`HistoryQuery`, `:26-68`, and the `insertTextItem` helper at `:74-90`). The mode
decision and transitions are pure VM logic, `stripRows` is a pure slice, and
`maskedDisplay` is a pure function, so the contract tests need no view and no window.
The strip cell's render, the window resize, and the ⌥⌘V wiring through the real
`PanelWindow`/`AppDelegate` are **live UI** (below), the way ui-04's bar and ui-03's
gesture precedence were.

### `HistoryPanelViewModelTests.swift` (added cases)

| # | Test | Intent | Assertions |
|---|---|---|---|
| 1 | `testOpenModeIsStripWhenQuickStripOn` | The open-mode decision reads the flag. | `quickStripMode = true` → `openModeForCurrentSettings() == .strip`. |
| 2 | `testOpenModeIsFullWhenQuickStripOff` | Default opens full. | `.default` settings → `openModeForCurrentSettings() == .full`. |
| 3 | `testRequestOpenSetsModeFromSettings` | Open-from-closed picks the mode. | quick-strip on → after `requestOpen()`, `displayMode == .strip`; off → `.full`. |
| 4 | `testExpandToFullSetsFull` | Strip → full expansion. | `displayMode = .strip`; `expandToFull()`; `displayMode == .full`. |
| 5 | `testExpandToFullIdempotentOnFull` | Second ⌥⌘V on full doesn't thrash. | `displayMode = .full`; `expandToFull()`; still `.full` (no toggle to strip). |
| 6 | `testResetForCloseReappliesSettingsDefault` | Hiding resets to the open-default. | quick-strip on, `displayMode = .full` (expanded), `resetForClose()` → `.strip`; quick-strip off → `.full`. |
| 7 | `testDefaultDisplayModeIsFull` | A VM built without quick-strip behaves as today. | fresh VM, `.default` settings → `displayMode == .full` (the published initial value). |
| 8 | `testStripRowsTakesFirstNRows` | The strip shows the first ≤ N rows in order. | insert/seed 12 rows; `stripRows.count == 9`; `stripRows.map(\.id) == rows.prefix(9).map(\.id)`. |
| 9 | `testStripRowsFewerThanN` | Fewer than N rows → all of them, no padding. | seed 3 rows; `stripRows.count == 3`. |
| 10 | `testStripQuickNumberPasteRoutesThroughOnPaste` | A strip cell click/⌘N reuses the secure path. | seed rows; `pasteRow(at: 2, asPlainText: false)` → `onPaste` fires with `rows[2].id, false`. (Same method the list uses; this asserts the strip changes no path.) |
| 11 | `testMaskedDisplayMasksCredentialRow` | The shared mask gate masks a credential in any surface. | a `.credential` row → `maskedDisplay(for:isMasked:false)` is `.masked`. |
| 12 | `testMaskedDisplayMasksRedactedAndRecordingRows` | Redacted and recording-masked also mask. | a `redacted` row → `.masked`; a non-secret row with `isMasked: true` → `.masked`. |
| 13 | `testMaskedDisplayShowsPreviewForPlainRow` | A plain row shows its preview (no over-masking). | a `.text` row, `isMasked: false`, non-redacted → `.text(row.preview)`. |

Cases 1-7 are the mode/transition matrix (the orchestrator's required set: closed/strip/
full × quick-strip on/off → resulting mode). 8-10 cover the strip's last-N selection and
that quick-number paste still routes through `onPaste`. 11-13 make the
"credential masks in the strip" claim a real unit test via the shared helper, which is
the strongest single guard in this plan.

**On the view and the window.** The `QuickStripView` cell render (the masked `▓`, the
quick-number badge, the color chip), the **window resize** (strip 560×96 ↔ full
520×560, top-left anchored, on the active screen), and the ⌥⌘V matrix through the real
`PanelWindow`/`AppDelegate` have no headless assertion surface; they're **live UI**
(below), driven by the `copynest-ui-automation` skill. The VM tests cover the logic the
view and the resize subscription call into.

Run with `swift test` (or `make test`). The suite is currently 90 green
(`PROGRESS.md:269`); this adds ~13 tests in the UI target.

## Done-criteria checklist

Restated from `ui-06-quick-strip-mode.md` "Done when", each with how it's verified
(unit vs live-UI):

- [ ] **The panel opens as a compact strip when quick-strip is on.** `openPanel()` sets
      `vm.displayMode = openModeForCurrentSettings()` and `sizeWindowToMode()` sizes the
      window to `stripSize` before show. *Verify:* unit tests 1-3, 7 (mode decision);
      **live UI**: enable Quick-strip mode, ⌥⌘V, confirm a wide-short bar of recent
      clips appears (not the full panel).
- [ ] **⌥⌘V again expands the strip into the full panel.** `showOrToggleStrip()` →
      `expandToFull()` flips the mode; the `$displayMode` subscription resizes the window
      to `fullSize`, anchored top-left. *Verify:* unit tests 4-5 (`expandToFull`
      idempotent); **live UI**: from the strip, ⌥⌘V, confirm the window grows downward
      into the 520×560 list with the same clips. A third ⌥⌘V re-shows (doesn't shrink).
- [ ] **Quick-strip OFF is unchanged.** Open is full, ⌥⌘V re-shows. *Verify:* unit
      tests 2, 7; **live UI**: with quick-strip off, ⌥⌘V opens the full panel exactly
      as today.
- [ ] **Quick numbers + ↩ work in the strip.** The `PanelWindow`-scoped key monitor
      fires in strip mode unchanged; ⌘1-9 / bare 1-9 / ↩ paste the right cell. *Verify:*
      unit test 10 (paste routes through `onPaste` at the right index); **live UI**:
      in the strip, press ⌘2, confirm the 2nd cell's clip pastes and the panel closes.
- [ ] **The strip masks secrets.** A credential / redacted / recording-masked clip shows
      `▓` (or the lock chip) in its cell, never preview text, via the one shared
      `maskedDisplay` helper. *Verify:* unit tests 11-13 (the shared gate masks
      credential/redacted/recording and shows plain previews); **live UI** if a
      credential clip is present, its strip cell shows `▓`, never the secret.
- [ ] **No new read/decrypt surface.** Strip reuses `row.preview` and `pasteRow(at:)`.
      *Verify:* grep the diff for `pasteRequest`/`crypto.open`/`NSImage`/blob reads in
      `QuickStripView`: none; the only decrypt is the reused `onPaste` path.
- [ ] **Window resize is anchored and on-screen.** Strip↔full keeps the top-left fixed
      and clamps onto the active screen's `visibleFrame` (multi-monitor). *Verify:*
      code review of `setContentSize`; **live UI**: expand near a screen edge and on a
      second monitor, confirm the grown panel stays fully visible on the same screen.
- [ ] **Quick-strip toggle is usable in Settings + popover.** Pulled out of the
      `.disabled(true)` group; the comment records it ships in ui-06 and that it takes
      effect on the next open, not mid-session. *Verify:* code review + live UI.
- [ ] **Helpers reachable from `Tests/CopyNestUITests` via `@testable`.**
      `PanelDisplayMode`, `openModeForCurrentSettings`, `requestOpen`/`expandToFull`/
      `resetForClose`, `stripRows`, `maskedDisplay`, `RowDisplayText` are `public`/
      `internal`, not `private`. *Verify:* the new tests compile and run.
- [ ] **`swift build` and `swift test` green.**

## Risks / open questions

1. **Full panel + ⌥⌘V: re-show vs close (the main product call).** Recommendation:
   **re-show (raise/focus), do not close.** ⌥⌘V is "show me my clipboard," and close
   already has the X, click-away, and the menu. Overloading ⌥⌘V to close-when-full
   surprises a user who pressed it to bring the panel forward. The honest gap is that
   ⎋ is advertised (`SettingsView.swift:279`) but unwired; the right keyboard-close fix
   is to wire ⎋ in the key monitor (small, separate change, **out of scope here**), not
   to overload ⌥⌘V. Tell me if you want ⌥⌘V-on-full to close instead, or want ⎋ wired
   as part of this plan.

2. **Live toggle vs next-open.** Recommendation: flipping **Quick-strip mode** while the
   panel is open takes effect on the **next** open (via `requestOpen`/`resetForClose`),
   not mid-session, since switching modes (and resizing the window) under the user's cursor is
   jarring. If you'd rather the open panel snap into the strip immediately when the toggle
   flips, it's a one-line addition (the settings push calls `vm.requestOpen()` on a
   `quickStripMode` change). Flag if you want the live switch.

3. **N = 9 strip cells.** Recommendation: **N = 9**, aligned to the 1-9 quick-number
   keys so every cell is reachable by key. The mock draws four cells but nine is the
   honest cap. If you want a narrower strip, drop `cellCount` (e.g. 5 or 7) and the
   `stripSize` width scales with it (one-constant change). Flag your preferred N.

4. **Window-resize mechanism: AppDelegate-observes-`$displayMode` (option a).**
   Recommendation: **option a**: the app owns the window, so the app maps the mode to an
   `NSSize` and calls `setContentSize`; the VM/View stay window-free. Rejected: (b) a
   SwiftUI preference→coordinator (more parts for two fixed sizes, nothing to measure)
   and (c) size-to-fit hosting (rewrites the panel's whole 520×560 sizing model, too
   invasive). The size constants (`stripSize` 560×96, `fullSize` 520×560) and the
   top-left anchor are starting values to tune live. Flag if you'd rather the panel
   grow from its **center** (top edge jumps on expand) or measure content size.

5. **Type-indicator in the strip: always chip.** Recommendation: the strip card always
   uses the icon **chip** form regardless of `settings.typeIndicator`; a full-height bar
   has no meaning in a small card, and the mock draws a chip. Both forms read the one
   `indicatorColor` accessor, so color stays consistent. Flag if you want the strip to
   honor `bar` (e.g. a top color stripe on the card).

6. **Initial-show flash.** The `PanelWindow` builds at the full 520×560 `contentRect`;
   `sizeWindowToMode()` shrinks it to strip size **before** the first `show()`, so there's
   no visible flash. If a flash is observed live (order-front racing the resize), the
   fallback is to pass the start size into the `PanelWindow` init so it builds at strip
   size directly (one extra init param). Noted so the implementer has a known fix; not
   expected to be needed.

---
*Generated: 2026-06-09*
*Based: docs/plan/ui-06-quick-strip-mode.md, docs/plan/ui-03-inline-actions-paste-on-select-detailed.md + ui-04-row-density-type-indicator-detailed.md (format model), docs/feature-implementation.md §7 (panel-options table, Quick strip row), docs/ui-design.md §6/§12, docs/ui/ux-design.html #2/#3 (strip mockup + .strip-card CSS), docs/plan/PROGRESS.md (ui-01/ui-02/infra-02/ui-04/ui-03), CLAUDE.md §5/§6/§7, Sources/CopyNestUI/Panel/{PanelWindow.swift,HistoryPanelView.swift,HistoryPanelViewModel.swift,HistoryRowView.swift,RowAppearance.swift}, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestUI/Hotkey/GlobalHotkey.swift, Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestCore/Models/Settings.swift, Sources/CopyNestCore/Storage/HistoryQuery.swift, Tests/CopyNestUITests/HistoryPanelViewModelTests.swift*
*Prompt: Expand the ui-06 light plan into an implementation-ready plan: a separate QuickStripView over the shared HistoryPanelViewModel, a @Published displayMode enum on the VM, the precise ⌥⌘V matrix, the concrete window-resize mechanism (AppDelegate observes $displayMode → PanelWindow.setContentSize, top-left anchored, multi-monitor clamped) with strip/full size constants, the shared mask gate reused in strip cells, the key-monitor carry, the Settings enable, and a VM-level test plan.*
