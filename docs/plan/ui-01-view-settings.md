# UI 01 · View settings foundation

**Track:** UI  **Order:** 1  **Status:** Done* (2026-06-09; user live pass pending; see PROGRESS.md)  **Depends on:** none

## Goal

One source of truth for everything the panel lets the user tune. This is the
enabler for UI 03–06.

## Steps

1. Add the `AppSettings` fields: `previewPaneEnabled`, `rowDensity`
   (compact/comfortable/rich), `typeIndicator` (chip/bar), `inlineActions`,
   `quickStripMode`, `pasteOnSelect` (defaults in the detail link).
2. Add a **View** tab in Settings exposing the five-plus-one controls.
3. Add a light **view popover** pulled from the panel that writes the same state.
4. Make the panel read the state reactively (re-render live, no relaunch).

## Needs

No permission.

## Find the detail

- `docs/feature-implementation.md` §7 (View settings, with the field list)
- `docs/ui/ux-design.html` #0, `docs/ui-design.md` §11
- code: `Models/Settings.swift` (new fields), `Settings/SettingsView.swift` (new tab),
  `Panel/HistoryPanelViewModel.swift`, `Panel/HistoryRowView.swift` (read state)

## Done when

- Changing a control re-renders the open panel immediately.
- The Settings tab and the panel popover stay in sync.
