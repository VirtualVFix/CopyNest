# UI 09 · Settings sidebar nav

**Track:** UI  **Order:** 9  **Status:** Done* (2026-06-13; user live pass pending)  **Depends on:** U1 (adds the View tab)

## Goal

Move the Settings window from a top `TabView` to a sidebar layout (variant B), with
the View tab from U1 in the list.

## Steps

1. Restructure the Settings shell to a sidebar + content pane.
2. List the sections: General, View (U1), Capture, Security, Sync, Keyboard.
3. Keep the existing tab content; this is a shell change, not new content.

## Needs

No permission.

## Find the detail

- `docs/feature-implementation.md` §9 (Settings: View tab + sidebar nav)
- `docs/ui/ux-design.html` #11, `docs/ui-design.md` §8
- code: `Settings/SettingsView.swift`

## Done when

- Settings opens with a sidebar; every existing tab still works.
