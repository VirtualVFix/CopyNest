# UI 03 · Inline actions + paste-on-select

**Track:** UI  **Order:** 3  **Status:** Done (2026-06-09)  **Depends on:** U1 (view settings)

## Goal

Two View-setting behaviors for mouse users: inline row buttons, and click-to-paste
when the preview is off.

## Steps

1. **Inline actions:** reveal Paste · Pin · Delete on the selected/hovered row when
   `inlineActions` is on.
2. **Paste on select:** when `pasteOnSelect` is on and the preview pane is off, a
   click on the row body pastes the item and closes the panel.
3. Keep Pin and Delete inline buttons as exceptions; the inline Paste button also
   pastes and closes. While the preview pane is on, a click only selects.

## Needs

No permission. Reads `inlineActions`, `pasteOnSelect`, `previewPaneEnabled` from U1.

## Find the detail

- `docs/feature-implementation.md` §7 (the panel-options table, Paste on select row)
- `docs/ui/ux-design.html` #2 and #3, `docs/ui-design.md` §11
- code: `Panel/HistoryRowView.swift`, `Panel/HistoryPanelViewModel.swift`,
  paste path via `Security/PasteCoordinator.swift`

## Done when

- Inline buttons act on the row without opening the menu.
- With preview off + paste-on-select on, a body click pastes and closes.
