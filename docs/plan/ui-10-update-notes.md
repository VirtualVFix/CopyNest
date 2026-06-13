# UI 10 · Update notes

**Track:** UI  **Order:** 10  **Status:** Done* (2026-06-13; window form A; popover B / banner C deferred; user live pass pending)  **Depends on:** U8 (menu item + icon badge)

## Goal

Tell the user what changed after an update: new features first, then fixes.

## Steps

1. On launch, compare a stored `lastSeenVersion` to `CFBundleShortVersionString`;
   if it advanced and the auto-popup is on, show the notes once, then store the
   new version.
2. Ship notes in the app bundle (small JSON/markdown); new features section above
   fixes.
3. Three forms: window (A, default), popover (B, manual open from the menu), panel
   banner (C).
4. Add `showUpdateNotesOnLaunch` and a "Never show update notes again" checkbox that
   suppresses only the auto-popup. Keep the What's New menu item and the icon badge
   (U8) until the current notes are viewed.

## Needs

No permission (bundled notes, no fetch). A remote changelog would reuse
`network.client`.

## Find the detail

- `docs/feature-implementation.md` §10 (Update notes)
- `docs/ui/ux-design.html` #13, `docs/ui-design.md` §14
- code (new): `Updates/WhatsNewView.swift`, `Updates/ReleaseNotes.swift`;
  `Models/Settings.swift` (`showUpdateNotesOnLaunch`); badge + item in
  `MenuBar/MenuBarController.swift`

## Done when

- A version bump shows the notes once; opting out keeps the menu item and badge.
