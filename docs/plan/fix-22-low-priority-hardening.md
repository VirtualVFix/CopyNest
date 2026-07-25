# Fix 22 · Low-priority hardening grab-bag

**Track:** Fix  **Order:** 52  **Status:** Done (2026-07-25; the four audit items: LIKE ESCAPE, os_log count+allowlist, watcher attribute-size gate + disable recheck, ScreenCaptureExclusion routing; review SHIP; the proposed-candidates section below stays unbuilt, owner decides)  **Depends on:** none

## Why

2026-07-04 audit, low-severity items worth one focused pass (storage 8, capture
11-12, UI F6). None is exploitable alone; together they tighten real edges:

1. **LIKE wildcards unescaped.** The metadata needle goes into `LIKE ?` as
   `%needle%` with no `ESCAPE` (`HistoryQuery.swift:171-174`); a `%`/`_` in the
   search acts as a wildcard against source-app columns. (FTS5 MATCH injection is
   already blocked, `SearchIndex.swift:159-165`.)
2. **os_log lines include the raw UTI list.** Skip/failure lines log every
   pasteboard type with `privacy: .public` (`CaptureCoordinator.swift:382, 396`);
   third-party apps control custom type strings, which can embed identifying
   values. The app-log path already omits types; align os_log (log count +
   known-UTI allowlist only).
3. **Watcher reads the file before the size check, and ignores disable
   mid-flight.** `Data(contentsOf:)` loads a potentially multi-GB file before
   comparing to the cap (`ScreenshotWatcher.swift:229-235`; the attributes read in
   `awaitStableSize` already has the size); a file mid-stabilization when the user
   disables capture is still ingested (`:204-213`; shared recheck with fix-15).
4. **One-frame capture-exclusion gap on popover show.** `sharingType` is applied
   in `popoverDidShow` (`MenuBarController.swift:202-209`), after the window is on
   screen. Apply it as early as the window exists (or document why one frame is
   the AppKit floor if it cannot move earlier).

## Steps

1. Add `ESCAPE '\'` and escape `%`/`_` in the metadata needle.
2. Replace the UTI-list os_log interpolation with count + allowlisted well-known
   UTIs.
3. Size-gate the watcher from file attributes before any content read; re-check
   enabled/paused state at ingest commit (one recheck shared with fix-15).
4. Move the popover `sharingType` application to the earliest point the window
   exists; verify with the existing `windowNumbers` probe pattern.

## Proposed triage candidates (accumulated by later fixes; owner decides at triage)

Not part of the audit's four items above. Each was deliberately deferred by an
earlier fix and parked here so the decision is not lost; none is silently in scope
until the owner says so at this plan's triage step:

- **Re-fire the fragment reconcile from `update(settings:)`'s purgeFailed branch**
  (fix-26 reviewer MINOR): an immediate in-session retry instead of waiting for the
  next launch sweep.
- **Escalate-on-bump reclassify** (fix-16 S1, decided accept-and-document by
  fix-18): make `insertOrBump` escalate a bumped row when the incoming capture's
  classification is strictly more protective than the stored one (see findings.md
  2026-07-24).
- **Pre-existing `SettingsView` Sendable-capture warnings** (categoryToggleBinding,
  ~L534/536): quiet them while in the area.
- **Deep-link `openSettings(to:)` for the Raise-limit notice action** (fix-19
  reviewer suggestion): `openSettings()` opens on the last-selected section, so
  both oversized advisories land the user somewhere that may not show the cap
  picker. Deep-linking to Settings > Capture would fix it for the image and text
  kinds at once.

## Needs

- No new permissions. Items 2-4 touch CLAUDE.md §6 surfaces (logs, capture,
  screen-capture protection); each gets its test first, but all four ship as one
  commit given their size.

## Find the detail

- `Sources/CopyNestCore/Storage/HistoryQuery.swift:171-174`
- `Sources/CopyNestCore/Capture/CaptureCoordinator.swift:382, 396`
- `Sources/CopyNestCore/Capture/ScreenshotWatcher.swift:204-235`
- `Sources/CopyNestUI/MenuBar/MenuBarController.swift:202-209`
- `Sources/CopyNestCore/Security/ScreenCapturePolicy.swift`

## Done when

- Wildcard needles match literally; os_log carries no raw third-party UTI
  strings; the watcher never reads an over-cap file's bytes and aborts on
  disable/pause; popover exclusion is applied pre-show or the floor is
  documented. Tests pin 1-3; 4 is verified in the signed app.
- `swift build` + `swift test` green.
