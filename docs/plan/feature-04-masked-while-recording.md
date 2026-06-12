# Feature 04 · Masked-while-recording wiring

**Track:** Feature  **Order:** 4  **Status:** Done* (2026-06-13, audit + detector seam tests; user live pass pending, see PROGRESS.md)  **Depends on:** none

## Goal

Hide clip content in the panel while a screen recording is active. The detector
and the banner UI both exist; they are just not connected.

## Steps

1. Bind `ScreenRecordingDetector.isRecording` to
   `HistoryPanelViewModel.isMaskedForRecording` (today hardcoded `false`).
2. Confirm the existing `MaskedRecordingBanner` and row masking engage on the flag.
3. Keep the detector on `CGWindowList` owner names only (no Screen Recording prompt).

## Needs

No new permission. Avoid `SCStream` and window titles, which would trip the
Screen Recording TCC prompt.

## Find the detail

- `docs/feature-implementation.md` §6 (Masked-while-recording), §3 permissions note
- `docs/design.md` §6.5 (Screen-capture protection)
- code: `Security/ScreenRecordingDetector.swift`, `Panel/HistoryPanelViewModel.swift`,
  `AppDelegate.swift` (where the detector starts)

## Done when

- Starting a recording masks rows; stopping it restores them.
- No new permission prompt appears.
