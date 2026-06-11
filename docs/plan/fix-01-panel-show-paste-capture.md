# Fix 01 · Panel show, hotkey, paste targeting, capture observability

**Track:** Fix  **Order:** 7.6 (inserted after ui-06)  **Status:** Implemented (2026-06-11; user live pass pending)  **Depends on:** ui-06 (quick-strip), infra-02 (panel paste wiring)

## Why

Three user-reported regressions after the ui-03..ui-06 panel work:

1. The history panel doesn't appear when invoked, sometimes needs several ⌥⌘V
   presses, and sometimes shows up only alongside the Settings window.
2. The ⌥⌘V hotkey appears dead.
3. The copy-to-history / paste-from-history loop doesn't work.

## Root causes

- **Panel ghosting (1, and most of 2).** `PanelWindow.hidesOnDeactivate` was `true`.
  CopyNest is an `.accessory` app showing a `.nonactivatingPanel`, so it's almost
  always "inactive". Once anything activates the app (Settings/About set `.regular` +
  `NSApp.activate`) and it deactivates, AppKit drops the visible panel into its
  hide-on-deactivate set; `makeKeyAndOrderFront` while inactive no longer surfaces it,
  and it re-appears on the next activation, i.e. exactly when Settings opens.
- **"Needs several calls".** Leftover user defaults from the ui-06 automation session
  (`{"quickStripMode":true}`) made ⌥⌘V open the 1040×140 strip; a second press expanded
  to full. Cleaned from defaults, off by default again.
- **Paste lands in the wrong app (3).** `rememberActiveApp()` ran only on the panel's
  first creation, so every later paste re-activated a stale app before synthesizing ⌘V.
- **Paste silently no-ops (3).** `AutoPasteResult` was discarded, so a missing
  Accessibility grant (`.notPermitted`, common with dev-build TCC churn) gave no feedback.
- **Capture had no observability (3).** `onSkip` was nil and `store.insert` errors were
  swallowed in an empty catch, so a skipped or failed capture was invisible.

## Changes

- `PanelWindow`: `hidesOnDeactivate = false`; `resignKey()` closes the panel on
  click-away, gated by `keyWindowBelongsToPanel` (its `ancestryContains` core keeps the
  view-options popover, a child window, from dismissing the panel).
- `PanelShowPolicy` (new, pure): the ⌥⌘V / menu matrix. Every invocation re-targets the
  paste; every visible invocation re-raises the window. `showOrToggleStrip` interprets it.
- `openPanel` re-show branch refreshes the Accessibility hint each open.
- `PasteCoordinator.rememberActiveApp`: injectable `frontmost`; ignores our own process so
  CopyNest-frontmost (Settings up) doesn't clobber the real target.
- `HistoryPanelViewModel.notePasteResult` + `AppDelegate.paste`: surface the result —
  `.notPermitted` keeps the panel open with the hint and prompts for Accessibility once per
  session; otherwise hide as before.
- Capture observability: privacy-safe `onSkip` logging (reason + UTI types only) and an
  error-type log in the previously empty catch. Never clipboard content.
- Self-recapture skip: `PasteCoordinator` reports the changeCount of its own write to
  `PasteboardPoller.skipChangeCount`, so a pasted older clip isn't re-captured as a
  duplicate top row.
- Arrow-key selection (found in live testing): the panel key monitor now navigates the
  selection, with the axis matched to the layout — ↑/↓ in the full list, ←/→ in the quick
  strip (pure `ArrowNavigation.selectionOffset(keyCode:mode:)`). `moveSelection(by:)` clamps
  to the navigable set (all rows in full, the visible cells in strip, so it can't run off
  the strip), no wrap. The full list is wrapped in a `ScrollViewReader` so the selection
  stays on screen. The ui-design spec called for "move with arrows"; it was never wired in.

## Done when

- `swift build` + `swift test` green (133 tests).
- ⌥⌘V from another app shows the full panel immediately and the previous app keeps focus.
- Opening then closing Settings and pressing ⌥⌘V shows the panel alone (no ghosting).
- Click-away closes the panel; the view-options popover does not.
- A copy appears at the top of history; a paste lands in the app that was frontmost,
  including after closing and reopening the panel from a different app.
- A missing Accessibility grant surfaces the hint and one system prompt.
- ↑/↓ move the selected row through the full list (scrolled into view); ←/→ move it
  through the quick strip, clamped to the visible cells.

## Find the detail

- code: `Panel/PanelWindow.swift`, `Panel/PanelShowPolicy.swift`, `AppDelegate.swift`,
  `Security/PasteCoordinator.swift`, `Capture/{PasteboardPoller,CaptureCoordinator}.swift`
- `CLAUDE.md` §5 (pasteboard privacy / activation), §6 (telemetry: no clipboard content)
