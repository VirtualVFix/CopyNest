# UI 11 · Custom About + Acknowledgements

**Track:** UI  **Order:** 11  **Status:** Done* (2026-06-14; placeholder Website/Source URLs are TODO(ship); user live pass pending; see PROGRESS.md)  **Depends on:** U8 (About menu item), U10 (What's New)

## Goal

Replace the standard `orderFrontStandardAboutPanel` with a SwiftUI About panel tuned
to the security story, plus an Acknowledgements sheet for GPL compliance.

## Steps

1. Build an About panel: icon, name, version + build (`CFBundleShortVersionString` /
   `CFBundleVersion`), tagline, the CopyNest acronym line, a one-line security
   statement, copyright + GPL v3.
2. Buttons: Website, Source, License, What's New (opens U10), Check for Updates,
   Acknowledgements.
3. Acknowledgements sheet: list the SPM dependencies (GRDB, KeyboardShortcuts) with
   licenses; bundle the full texts for GPL compliance.

## Needs

No permission.

## Find the detail

- `docs/feature-implementation.md` §10 (About window, Acknowledgements)
- `docs/ui/ux-design.html` #14, `docs/ui-design.md` §15
- code (new): `About/AboutView.swift`, `About/Acknowledgements.swift`; opened from
  `MenuBar/MenuBarController.swift` (replaces `AppDelegate.showAbout`)

## Done when

- About CopyNest opens the custom panel; Acknowledgements lists the bundled licenses.
