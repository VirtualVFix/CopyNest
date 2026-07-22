# Fix 25 · Remove the real-size disclosure (keep size as metadata only)

**Track:** Fix  **Order:** 43.1  **Status:** Done* (2026-07-22; removed end to end, review SHIP; user live pass pending)  **Depends on:** none

## Why

Owner decision after the 2026-07-22 audit: feature-17's "Show real secret
length" was the wrong solution. A secret's length is metadata the app may store
and use internally, but it must never be displayed, on any surface, gated or
not. The fix-25 posture: remove the option and every render path that discloses
a count. The partial-fragment display stays exactly as feature-17's revision
built it (stored `mask_head`/`mask_tail` metadata, zero decrypt at render);
full-content decryption happens only on paste and the auth-gated reveal.

## Steps

1. Remove `AppSettings.showRealSecretSize`: stored property, memberwise init
   parameter, decode line, `default`, and its `changeMessages` entry. The
   field-count tripwire drops 33 to 32. Old settings blobs still decode
   (Codable ignores the stale key); pin that with a test.
2. Remove the display paths: `secretCharCountLine` and the DetailPaneView
   caption, `detailRealCount` on the view model, the `realSize`/`realCount`
   parameters on `maskedDisplay` / `detailDisplay` / `secretMaskSpec`, the
   `showRealSecretSize` field on `MenuBarPopoverModel` and the matching
   `MenuBarController.updateState` parameter, the AppDelegate plumbing (feed +
   popover re-feed condition), and the Settings ▸ Security toggle row.
3. Masked rendering is ALWAYS the constant total: bullets = 
   `SecretMaskDefaults.hiddenCount` (16) minus the visible fragment width, on
   every surface, for every style, locked or recording or not. Demote
   `HistoryQuery.previewCharBudget` back to private (the real-size glyph cap
   was its only external consumer).
4. KEEP `char_count` exactly as written today (capture, dedupe bump, reclassify
   backfill): it feeds `SecretMaskPolicy.renderFragments`' defensive guard and
   stays available as metadata. It is read, never rendered.
5. Tests first: drop/adjust the real-size cases (SecretMaskSpecTests, popover
   parity tests 2d/2e/2g, lock test 20f, view-model tests). Add the pin that
   masked output is INDEPENDENT of `row.charCount`: the same MaskSpec for
   charCount 6, 42, and nil, on both shims.
6. Docs: design.md and feature-implementation.md feature-17 rows, ui-design.md
   §8.2 (drop the toggle from the mockup and fix the drifted sample strings:
   tail renders "456", ends renders "1234" + 8 bullets + "3456" for the
   16-digit literal), and a withdrawal amendment section in
   docs/plan/feature-17-secret-mask-options.md.

## Needs

- No new permissions, no DB migration (`char_count` and the mask columns stay).
- Security notes (CLAUDE.md §6): disclosure only narrows. The lock/recording
  gates on fragments are untouched; the recording constant-16 render is
  untouched; nothing new is logged.

## Find the detail

- docs/plan/feature-17-secret-mask-options.md (R6-R7: the surface being removed)
- `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` (`secretMaskSpec`,
  `secretCharCountLine`, `detailRealCount`, both shims),
  `DetailPaneView.swift`, `MenuBarPopoverContent.swift`,
  `MenuBar/MenuBarController.swift`, `Settings/SettingsView.swift`,
  `Sources/CopyNestApp/AppDelegate.swift`
- `Sources/CopyNestCore/Models/Settings.swift`,
  `Sources/CopyNestCore/Storage/HistoryQuery.swift` (`previewCharBudget`)
- Tests: `SecretMaskSpecTests`, `MenuBarPopoverModelTests`,
  `HistoryPanelLockTests`, `HistoryPanelViewModelTests`,
  `AppSettingsSecretMaskTests`, `AppSettingsChangeMessagesTests`

## Done when

- No UI path, log line, or accessibility string renders a character count for a
  masked row; `grep -r "showRealSecretSize\|secretCharCountLine" Sources/`
  finds nothing.
- Fragments still render from stored columns with zero decrypt; paste and the
  gated reveal are the only full-content decrypts.
- The charCount-independence pin passes; the settings tripwire reads 32;
  `swift build` + `swift test` green.
