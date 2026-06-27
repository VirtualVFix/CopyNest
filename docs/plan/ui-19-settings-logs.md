# UI 19 · Settings ▸ Logs section

**Track:** UI  **Order:** 19  **Status:** Planned  **Depends on:** F16 (the log store), U9 (Settings sidebar nav)

## Goal

Add a Logs section to Settings that lists every notice that fired, the action taken
on it (or none), plus selected app log messages and errors (rebuild req 5). A
metadata-only audit / history view backed by `LogStore` (F16). No clipboard content
ever appears here.

## Steps

1. **New section.** Add `SettingsSection.logs` (title "Logs", e.g.
   `list.bullet.rectangle`) to the enum + the `detail(for:)` switch. Append it LAST
   so it doesn't shift the persisted `@AppStorage("settings.selectedSection")`
   (the enum-stability rule the SettingsView comment + test guard).
2. **Logs list.** A `LogsTab` reads `LogStore` newest-first: each row shows the
   timestamp, a level badge (Info / Warning / Error), the category, and the
   metadata-only message. Notice rows also show the kind and the action taken.
3. **Filter + search.** Filter by level and by source (notice vs app); a search
   field over the metadata message. Content is never shown, so there is nothing to
   mask.
4. **Maintenance.** Clear log (confirm, no undo, writes through `LogStore.clear()`)
   and Export… (save panel → `LogStore.export()` metadata JSON/text).
5. **States + style.** Empty and loading states; reuse the existing Settings tab
   styling (the `NavigationSplitView` detail pane).

## Needs

No permission. Reuses the Settings window/sidebar (U9) and `LogStore` (F16).
Security (CLAUDE.md §6): the view displays metadata only — no decrypt, no content
surface; Export writes metadata only. The Logs window holds no clipboard content,
so it needs no screen-capture exclusion (no `.none` change).

## Find the detail

- code: `CopyNestUI/Settings/SettingsView.swift` (`SettingsSection`,
  `detail(for:)`, new `LogsTab`), `CopyNestCore/Logging/LogStore.swift` (F16)
- `docs/ui-design.md` §16 (the Logs subsection), `docs/feature-implementation.md`

## Done when

- Settings shows a Logs section listing notices (kind + action taken) and selected
  app log/errors, newest first, metadata only.
- Filter by level/source and search work; Clear empties the store; Export writes a
  metadata-only file.
- Adding the section did not reset the persisted Settings selection (the
  enum-stability test stays green).
- `swift build` and `swift test` green; the live pass is handed to the user, or run
  via `copynest-ui-automation` if the user opted in.
