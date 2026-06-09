# UI 04 · Row density + type indicator

**Track:** UI  **Order:** 4  **Status:** Done (2026-06-09)  **Depends on:** U1 (view settings)

## Goal

Let the row layout flex. Density has three modes; the type indicator gains a
color-bar option alongside the shipped icon chip.

## Steps

1. **Row density:** three `HistoryRowView` layouts driven by `rowDensity` (compact
   one-line, comfortable two-line default, rich with larger thumbnails).
2. **Type indicator:** keep the icon chip (shipped) and add a leading color-bar
   option driven by `typeIndicator`. Keep the per-`PrimaryType` color map either way.

## Needs

No permission. Reads `rowDensity`, `typeIndicator` from U1.

## Find the detail

- `docs/feature-implementation.md` §7 (panel-options table)
- `docs/ui/ux-design.html` #2, `docs/ui-design.md` §11
- code: `Panel/HistoryRowView.swift`, `Components/CategoryPill.swift` (color map)

## Done when

- Switching density re-lays the rows live.
- The color-bar option renders with the same per-type colors as the chip.
