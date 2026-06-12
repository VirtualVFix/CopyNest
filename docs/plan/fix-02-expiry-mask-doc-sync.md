# Fix 02 · TTL enforcement, recording-mask binding, marker-skip proof, doc status sync

**Track:** Fix  **Order:** 7.7 (inserted after fix-01)  **Status:** Implemented (2026-06-13; user live pass of the recording mask pending)  **Depends on:** none

## Why

A repo audit (code vs `docs/` vs the PROGRESS.md ledger) found two real security gaps,
one under-proving test, and a documentation status chain frozen pre-2026-06-09:

1. **TTL is dead code.** `ClipStore.purgeExpired()` has zero callers,
   `HistoryQuery.recent()` doesn't filter `expires_at`, and `pasteRequest(for:)`
   decrypts expired rows. A 60-second-TTL credential is stored, shown with a
   meaningless countdown badge, and pasteable forever. Contradicts CLAUDE.md §6
   ("never retain secrets indefinitely") and README ("capacity / TTL / dedupe — Done").
   `enforceCapacity` IS called per capture; expiry never got the same wiring.
2. **Recording mask never engages.** `ScreenRecordingDetector` is created and started
   in `AppDelegate`, but nothing assigns its `isRecording` to
   `HistoryPanelViewModel.isMaskedForRecording`. The banner, the shared
   `maskedDisplay` gate, and its unit tests all exist. README falsely claims
   "masked recording mode — Done". (Full feature-04 — SCStream subscription,
   Touch ID re-reveal — stays planned.)
3. **Marker-skip test under-proves.** `testConcealedMarkerSkippedWithoutRead` asserts
   only `insertedCount == 0` plus the skip reason; a refactor that read content before
   the marker check would still pass it.
4. **Doc status drift.** `design.md` §0.5 (the declared source of truth) still says the
   global hotkey is unused, previews are always empty, view settings are absent, panel
   fast-access is "all absent", and the Package floor is macOS 14 (`Package.swift` says
   `.macOS(.v15)`). `ui-design.md` marks ~8 shipped surfaces PLANNED;
   `feature-implementation.md` matches; README both over- and under-claims;
   CLAUDE.md §2 under-lists `docs/`.

## Scope

- Capture-time purge: `ClipStoring` gains `purgeExpired(now:)`; `CaptureCoordinator`
  calls it between `insert` and `enforceCapacity` (purge first, so an expired row can't
  hold a capacity slot and evict a live row).
- Query-time gate: `recent(now:)` and `pasteRequest(for:now:)` hide expired unpinned
  rows (`pinned = 1 OR expires_at IS NULL OR expires_at >= now`; `>=` mirrors the
  purge's `<` so the two never disagree at the boundary). Pinned rows survive TTL by
  design (ui-03 rule).
- Panel-open purge: `AppDelegate.openPanel()` fires `purgeExpiredClips()` (purge +
  panel refresh) on every open.
- Recording mask: one Combine sink in the panel-creation branch binds
  `recordingDetector.$isRecording` to `panelVM.isMaskedForRecording`.
- Tests: new `HistoryQueryExpiryTests` (visibility, boundary, purge, ciphertext
  cascade, pasteRequest gate); capture ordering test; `ContentReadRecordingPasteboard`
  proving marker skips happen before any content read.
- Docs: sync `design.md` §0.5 + platform lines, `ui-design.md` statuses,
  `feature-implementation.md` statuses, README "What's in v0.1", CLAUDE.md §2/§6.

## Done when

- An unpinned row with `expires_at` in the past never appears in `recent()` and cannot
  be pasted via `pasteRequest`.
- `purgeExpired` runs on every successful capture (before `enforceCapacity`) and on
  every panel open; expired-unpinned rows and their payload ciphertext are deleted.
- With a screen recording active, the panel masks rows and shows the recording banner;
  stopping the recording restores them.
- The concealed/transient/auto-generated marker tests fail if any pasteboard content
  accessor is called before the skip.
- `design.md` §0.5, `ui-design.md` statuses, `feature-implementation.md` statuses,
  README "What's in v0.1", and CLAUDE.md §2 match code reality.
- `swift build` + `swift test` green.
