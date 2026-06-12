# UI 05 · Preview pane + Space peek

**Track:** UI  **Order:** 5  **Status:** Done* (2026-06-13, code + tests + review; user live pass pending, see PROGRESS.md)  **Depends on:** U1 (view settings), F1 (decrypted preview)

## Goal

Show full content and provenance for the selected clip. Master-detail when the
preview pane is on; a Space-triggered peek when it is off.

## Steps

1. **Preview pane:** a detail column that updates as the user arrows through
   history, shown when `previewPaneEnabled` is on (~200pt of width).
2. **Space peek:** when the pane is off, Space on a row expands an in-list preview
   without leaving the list; Space again closes it.
3. Surface content, byte size, UTIs, source app, captured time, and TTL.

## Needs

No permission. Needs F1 so there is real content to show.

## Find the detail

- `docs/feature-implementation.md` §7 (panel-options table, Preview pane / peek)
- `docs/ui/ux-design.html` #2 and #5, `docs/ui-design.md` §6.3
- code: `Panel/HistoryPanelView.swift`, `Panel/HistoryRowView.swift`,
  `Panel/HistoryPanelViewModel.swift`

## Done when

- Arrowing updates the detail pane when it is on.
- Space peeks and closes the preview when the pane is off.
