# UI 19 · Settings ▸ Logs section

**Track:** UI  **Order:** 19  **Status:** Planned  **Depends on:** F16 (the log store), U9 (Settings sidebar nav)

## Goal

Add a Logs section to Settings that lists the important app actions (clipboard
captures/pastes, expiries, security events, behavior-changing settings, startup
with version) and every notice that fired with the action taken on it (or none). A
metadata-only history view backed by `LogStore` (F16), rendered as the approved
**Timeline** layout (`ux-design.html` §16). No clipboard content ever appears here.

## Steps

1. **New section.** Add `SettingsSection.logs` (title "Logs", e.g.
   `list.bullet.rectangle`) to the enum + the `detail(for:)` switch. Append it LAST
   so it doesn't shift the persisted `@AppStorage("settings.selectedSection")`
   (the enum-stability rule the SettingsView comment + test guard).
2. **Logs list (Timeline layout).** A `LogsTab` reads `LogStore` newest-first as
   one unified feed (the picked variant; grouped and console+detail are the
   runner-ups in `gallery.html`). An **app** row is one line: timestamp, a level
   badge (Info / Warning / Error, plus Debug in DEBUG builds), the category, and the
   metadata-only message (`Copied 4 bytes from VS Code · text`,
   `Detected new screenshot image.png in ~/Desktop`, `Purged 12 expired clips`). A
   **notice** row expands inline and stays interactive: its kind, message, a
   lifecycle pill (Active / Snoozed / Closed / Resolved), and the same action buttons
   as the live notification.
3. **Interactive notices, honest about state.** An action the user already took is
   disabled with a check and the chosen action is spelled out ("You stopped
   watching · 11:03", "Snoozed · 11:03", "Closed · 11:05"); actions that no longer
   apply are dimmed; an Active or Snoozed notice's buttons still dispatch through
   `AppDelegate.handleNoticeAction`. Reuses the feature-15 action-as-data model and
   the F16 transition records (the pill is the newest recorded transition for that
   notice id).
4. **Filter + search.** Filter by level (Info / Warning / Error; Debug only in
   DEBUG builds, and the filter can't drop below the build's level floor) and by
   source (notice vs app); a search field over the metadata message. Content is
   never shown, so there is nothing to mask.
5. **Maintenance.** Clear all (confirm, no undo, writes through `LogStore.clear()`)
   and Export… (save panel → `LogStore.export()` metadata JSON/text).
6. **States + style.** Empty and loading states; reuse the existing Settings
   styling (the `NavigationSplitView` detail pane). A footer carries the build chip
   (`DEBUG` / `RELEASE`) and the active retention line ("Keeping last 2,000 entries
   · 90 days · all levels"). Visual target: `ux-design.html` §16.

## Needs

No permission. Reuses the Settings window/sidebar (U9) and `LogStore` (F16).
Security (CLAUDE.md §6): the view displays metadata only — no decrypt, no content
surface; Export writes metadata only. The Logs window holds no clipboard content,
so it needs no screen-capture exclusion (no `.none` change).

## Find the detail

- code: `CopyNestUI/Settings/SettingsView.swift` (`SettingsSection`,
  `detail(for:)`, new `LogsTab`), `CopyNestCore/Logging/LogStore.swift` (F16),
  `CopyNestUI/Notifications/UserNoticeView.swift` (reuse the action buttons; render
  used actions disabled), `AppDelegate.handleNoticeAction` (dispatch)
- `docs/ui/ux-design.html` §16 (the chosen Timeline) + `docs/ui/gallery.html`
  (`#logs`, all three variants), `docs/ui-design.md` §16 (the Logs subsection),
  `docs/feature-implementation.md`

## Done when

- Settings shows a Logs section as a newest-first Timeline: app actions (captures/
  pastes, expiries, security, settings, startup-with-version) as one-line rows and
  notices that expand with their actions, all metadata only.
- A logged notice's already-used action is disabled (with the chosen action shown)
  while an Active notice's buttons still dispatch; the lifecycle pill reads the
  newest transition.
- Filter by level/source and search work; the level filter respects the build floor
  and the footer shows the `DEBUG`/`RELEASE` chip + retention; Clear empties the
  store; Export writes a metadata-only file.
- Adding the section did not reset the persisted Settings selection (the
  enum-stability test stays green).
- `swift build` and `swift test` green; the live pass is handed to the user, or run
  via `copynest-ui-automation` if the user opted in.
