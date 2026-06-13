# Feature 05 · Lock, Touch ID & panic

**Track:** Feature  **Order:** 5  **Status:** Done* (2026-06-13; user live pass pending, see PROGRESS.md)  **Depends on:** none (pairs with F3)

## Goal

Make the lock real. Today `lockNow` only hides the panel; the Touch ID settings
flags are never read; there is no `LocalAuthentication` anywhere.

## Steps

1. Add an `LAContext` gate helper (`deviceOwnerAuthentication`).
2. **Touch-ID-to-open** (#9): when `requireTouchIDOnOpen` is set, open the panel
   locked and gate it on the helper.
3. **Inline credential reveal** (#8): a per-row reveal that runs the same gate,
   shows the value until the panel closes, then re-masks.
4. **Idle auto-lock + panic** (⌃⌥⌘L): make `lockNow` purge the in-memory plaintext
   LRU and the FTS5 index (F3), and force re-auth on next open. The wipe list must
   include the ui-05 detail state: `HistoryPanelViewModel.detail` and `peekedID`
   (the retained VM holds the last decrypted detail text while the panel is
   closed; `panelDidHide()` deliberately keeps it for the next open, see the
   ui-05 review nit in PROGRESS.md).

## Needs

No entitlement on macOS for `LAContext`. Reads existing settings flags.

## Find the detail

- `docs/feature-implementation.md` §6 (Touch ID, lock, panic)
- `docs/ui-design.md` §9, `docs/ui/ux-design.html` #8 and #9
- `docs/design.md` §6.4 (Auth, lock, in-memory hygiene)
- code: `AppDelegate.swift` (`lockNow`), `Panel/HistoryRowView.swift`,
  `Panel/HistoryPanelViewModel.swift`, `Models/Settings.swift` (flags exist)

## Done when

- Panel opens locked when the flag is on and unlocks with Touch ID.
- A credential row reveals only after Touch ID and re-masks on close.
- The panic hotkey wipes in-memory plaintext and forces re-auth.
