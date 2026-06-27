# Feature 02 · Global hotkey + LaunchAgent

**Track:** Feature  **Order:** 2  **Status:** Done (2026-06-09, see PROGRESS.md)  **Depends on:** none

## Goal

Make ⌥⌘V open the panel from anywhere. Today it is only an `NSMenu`
key-equivalent, so it fires only while the menu is frontmost.

## Steps

1. Wire the already-declared `KeyboardShortcuts` dependency to register ⌥⌘V
   system-wide; route it to the existing panel-open action.
2. Register the background lifecycle as a login item via `SMAppService`
   (`LSUIElement` is already set).
3. Make the shortcut user-rebindable later (ties into the Keyboard settings tab).

## Needs

No entitlement. `KeyboardShortcuts` / Carbon `RegisterEventHotKey` is sandbox-safe;
`SMAppService` needs no entitlement.

## Find the detail

- `docs/feature-implementation.md` §7 (Global hotkey + LaunchAgent)
- `docs/design.md` §7.4 (Hotkeys & global capture)
- code: `AppDelegate.swift`, `MenuBar/MenuBarController.swift`, `Package.swift`
  (dependency is present)

## Done when

- ⌥⌘V opens the panel while any app is frontmost.
- The app relaunches at login through `SMAppService`.
