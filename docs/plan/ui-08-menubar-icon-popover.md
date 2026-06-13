# UI 08 · Menu-bar icon states + rich popover

**Track:** UI  **Order:** 8  **Status:** Done* (2026-06-13; user live pass pending, see PROGRESS.md)  **Depends on:** none

## Goal

Make the menu bar show what CopyNest is doing, and replace the plain menu with a
richer popover. Today the icon is a static `doc.on.clipboard` and only the menu
text changes.

## Steps

1. **Icon states** from `updateState`: idle, capturing (~150 ms pulse on commit),
   locked (lock badge), sync busy (rotating arrow), update (sparkle badge). Layered
   SF Symbol images.
2. **Rich popover** replacing `NSMenu`: the last clip with a one-tap Paste, a quick
   row (Pause · Lock · Settings), then the count header, Open history, the iCloud
   status line, What's New, About, Quit.
3. Lock, Pause, Settings live only in the quick row, not repeated below.

## Needs

No permission. NSPopover or a borderless SwiftUI-hosting window.

## Find the detail

- `docs/feature-implementation.md` §9 (Icon states, Rich popover)
- `docs/ui/ux-design.html` #1, `docs/ui-design.md` §5
- code: `MenuBar/MenuBarController.swift`

## Done when

- The icon reflects capturing / locked / sync / update.
- Clicking it opens the popover with the last clip and quick row.
