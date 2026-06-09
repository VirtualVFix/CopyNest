# UI 06 · Quick-strip mode

**Track:** UI  **Order:** 6  **Status:** Done* (2026-06-09; live UI screenshot pass deferred)  **Depends on:** U1 (view settings)

## Goal

An ultra-compact open mode: a horizontal bar of the last few clips. Open, glance,
click. ⌥⌘V again expands to the full panel.

## Steps

1. Add a compact horizontal strip layout of the last N clips, shown when
   `quickStripMode` is on.
2. Wire ⌥⌘V to expand the strip into the full panel.
3. Carry quick-number paste (U2) into the strip.

## Needs

No permission. Reads `quickStripMode` from U1.

## Find the detail

- `docs/feature-implementation.md` §7 (panel-options table, Quick strip)
- `docs/ui/ux-design.html` #2 and #3, `docs/ui-design.md` §12
- code: `Panel/HistoryPanelView.swift`, `Panel/PanelWindow.swift` (sizing)

## Done when

- The panel opens as a compact strip; ⌥⌘V again expands it.
