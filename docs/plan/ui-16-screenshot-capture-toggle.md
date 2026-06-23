# UI 16 · Screenshot auto-capture toggle in the popover

**Track:** UI  **Order:** 16  **Status:** Planned  **Depends on:** U8 (rich popover)

## Goal

Surface the existing `screenshotAutoCaptureEnabled` setting as a switch in the
menu-bar popover, so the user can pause or resume folder-watch screenshot capture
without opening Settings.

## Steps

1. Add a toggle row beneath the quick row (Pause · Lock · Settings) in
   `MenuBarPopoverContent`, styled as one set with the quick buttons (gallery variant
   B: a labeled `switch`).
2. Bind it to `AppSettings.screenshotAutoCaptureEnabled`; flipping writes through the
   same `setSettings` plumbing the quick row uses, so it publishes, persists, and
   reaches `ScreenshotWatcher` live (start/stop).
3. Feed the current value into `MenuBarPopoverModel` so the switch reflects on/off
   state on every popover open, like the quick-row labels.
4. No new capture behavior: this only toggles the already-shipped folder-watch gate.
   Independent of `captureClipboardImages` (the clipboard-image opt-out, ui-12).

## Needs

No permission. Reuses `AppSettings.screenshotAutoCaptureEnabled` and `ScreenshotWatcher`
(both shipped) and the popover plumbing (U8).

## Find the detail

- `docs/ui-design.md` §5.2 (popover), §8.1 (the same toggle in Settings → Capture)
- `docs/ui/ux-design.html` #1 (the switch under the quick row)
- `docs/ui/gallery.html` #affordances (variant B, the chosen design)
- code: `MenuBar/MenuBarPopoverContent.swift`, `MenuBar/MenuBarController.swift`
  (model + `setSettings`), `Capture/ScreenshotWatcher.swift`

## Done when

- The popover shows a screenshot switch beneath the quick row, reflecting the live setting.
- Toggling it starts/stops folder-watch capture and stays in sync with Settings → Capture
  both ways.
