# Fix 04 · Launch permissions, screen-capture grant, reentrancy (adopt + land the in-flight batch)

**Track:** Fix  **Order:** 36  **Status:** Done (2026-06-28; reviewed SHIP, no findings; 772 tests green)  **Depends on:** ui-15 (defer launch prompts), ui-13 (permissions), ui-16 (popover toggle), feature-15/16 (notice engine + log store), extra-04 (folder notice lifecycle)

## Why

Three of the "Issues fix details" items, plus three correctness/security bugs the
review agent found alongside them, are **already implemented in the working tree**
(uncommitted at the time this plan was written). This plan does NOT re-write that
code. It brings the in-flight batch into the loop properly: confirm tests, add the
missing security/invariant coverage, simplify, run the CopyNest security review over
the diff, then commit it as focused, scoped commits.

Issues covered (from `docs/prompts/prompts.md` "Issues fix details"):

1. **Don't request permissions at launch.** The app prompted for permissions on
   startup; it must request nothing at launch.
2. **"Grant permission" for screen capture is broken.** The action never showed the
   system dialog and never granted.
10. **Reentrant NSTableView delegate warning** when interacting with the Logs view.

Plus three bugs found in the same pass (not in the original 10, fix them here while
the diff is fresh): a maintenance-throw posting a false "capture failed" notice; a
PII clip retained under the wrong (`.text`) TTL; a secured image's decoded thumbnail
lingering in the in-memory cache.

## Root causes (as already diagnosed and fixed in the working tree)

- **Issue 1 — launch folder prompt.** `AppSettings.default` shipped
  `screenshotAutoCaptureEnabled: true` + `watchedFolders: [.defaultDesktop]`, so a
  fresh install started `ScreenshotWatcher`, which listed `~/Desktop`
  (`contentsOfDirectory`) at launch and tripped the sandbox TCC folder prompt. ui-15
  had deferred only the screen-recording detector and the clipboard read, not the
  folder watch. **Fix in tree:** folder-watch is now opt-in — `.default` ships
  `screenshotAutoCaptureEnabled: false`, `watchedFolders: []`, and `init(from:)`
  decodes both to the off/empty fallback on absence. A fresh install watches nothing,
  so launch never touches a TCC-protected directory. The user enables it (and picks
  the folder) in Settings ▸ Capture, where the OS prompt at that moment is the
  expected consent gesture.
- **Issue 2 — screen-capture grant.** The `.openScreenRecordingSettings` action only
  opened the System Settings deep-link. The app never called
  `CGRequestScreenCaptureAccess()`, so macOS never showed the dialog and never listed
  CopyNest in Privacy ▸ Screen Recording (nothing to toggle). **Fix in tree:**
  `ScreenRecordingDetector.requestAccess()` wraps `CGRequestScreenCaptureAccess()`
  (injectable seam, Core owns the CG call). The notice action now
  `requestOrOpenScreenRecording()`: request first (shows the prompt + registers the
  app on first use; on grant, start the detector and resolve the notice), fall back to
  the deep-link only when already denied. The notice's primary action is retitled
  "Grant access…". A new `applicationDidBecomeActive` re-checks OS truth and resolves a
  stale `screenRecordingNeeded` notice when the user returns from System Settings;
  turning the recording mask off also resolves it (the permission is then moot).
- **Issue 10 — reentrancy.** `LogsViewModel.dispatch` flipped `isLoading`
  synchronously inside a `List` row's button action (the NSTableView delegate),
  swapping the `List` for a `ProgressView` mid-event. `PermissionsTab.onAppear`
  reassigned the `@Published` values driving its Form rows during the table's first
  layout. **Fix in tree:** `dispatch` defers the reload onto a main-actor `Task`;
  `PermissionsTab` uses `.task` (not `.onAppear`) and defers the `didBecomeActive`
  refresh onto a `Task`.
- **Capture-failure scoping (bug).** Post-insert housekeeping (index, purge, capacity,
  OCR, log, `onCapture`) ran inside the same `do/catch` as the `store.insert`, so a
  throw in maintenance posted the non-suppressible `clipboardCaptureFailed` notice for
  a copy that actually stored fine. **Fix in tree:** only `store.insert` raises the
  capture-failed notice; everything past a committed row is best-effort with its own
  `do/catch` and never posts a false failure or skips the `onCapture` refresh.
- **PII TTL keying (bug).** Expiry was keyed on the raw `primary` type, so a PII clip
  (escalated to `.personalInfo`, `primary` stays `.text`) was retained under the
  `.text` TTL, not its own. **Fix in tree:** key the TTL on the committed type.
- **Thumbnail cache eviction (security).** Moving an image clip to Secure left its
  decoded plaintext thumbnail in the in-memory `NSCache`. **Fix in tree:**
  `moveToSecure` evicts the row's thumbnail (symmetric with the revealed/detail clear);
  internal `cachedThumbnail(for:)` test seam added.

## Changes (already in the working tree — verify, don't rewrite)

- `Sources/CopyNestCore/Models/Settings.swift` — opt-in folder-watch defaults + decode fallbacks.
- `Sources/CopyNestCore/Security/ScreenRecordingDetector.swift` — `request:` seam + `requestAccess()`.
- `Sources/CopyNestApp/AppDelegate.swift` — `requestOrOpenScreenRecording()`, `applicationDidBecomeActive`, mask-off resolve.
- `Sources/CopyNestCore/Notifications/UserNotice.swift` — "Grant access…" retitle (action id unchanged).
- `Sources/CopyNestUI/Settings/LogsViewModel.swift` — deferred reload in `dispatch`.
- `Sources/CopyNestUI/Settings/PermissionsTab.swift` — `.task` + deferred refresh.
- `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` — capture-failure scoping + committed-type TTL.
- `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` — thumbnail eviction on secure + test seam.
- Tests already updated: `ScreenRecordingDetectorTests`, `NoticeActionsTests`,
  `CaptureCoordinatorTests`, `SettingsStoreTests`, `ClassifierPIITests`, `HistoryPanelViewModelTests`.

## Loop work to do (this plan is review-and-land, not red-green rewrite)

- **Coverage gap to add (Issue 1).** Add a test pinning the launch invariant: with
  `.default` settings, the watcher watches nothing and no folder probe runs at launch
  (and an upgrading blob without the fields stays off). The defaults flip is the whole
  fix; lock it so a future default change can't silently re-arm the launch prompt.
- **Coverage gap to add (Issue 2).** Confirm a unit covers `requestOrOpenScreenRecording`'s
  branch: grant → detector start + notice resolve; deny → deep-link fallback. The
  `requestAccess()` forwarding is already tested; the AppDelegate branch is the seam to check.
- Confirm `swift test` is green, run `/simplify` over the diff, then the
  `copynest-review-changes` security pass (the grant path, the launch defaults, and the
  capture-failure scoping all touch security-relevant flows and deserve the hard look).
- **Commit as focused, scoped commits** (CLAUDE.md §8), not one blob: (a) opt-in
  folder-watch defaults [Issue 1]; (b) screen-capture in-process grant [Issue 2];
  (c) Logs/Permissions reentrancy defer [Issue 10]; (d) capture-failure scoping +
  committed-type TTL; (e) thumbnail eviction on secure.

## Security notes / invariants

- Nothing demanded at launch (CLAUDE.md §5): with folder-watch opt-in, the only
  remaining launch touches are the no-prompt SR preflight (ui-15) and the
  consent-gated clipboard read (ui-15) — neither prompts.
- `CGRequestScreenCaptureAccess()` requests **full** Screen Recording. Update the
  Permissions "masks while recording — no permission needed" copy so it doesn't claim
  a capability the heuristic can't deliver ungranted (the owner-name match needs the
  grant on modern macOS).
- Notices and logs stay metadata-only (kind / cap / source app / folder); the grant
  path reads no clipboard content. Permission kinds still can never be suppressed.

## Done when

- `swift build` + `swift test` green (baseline + the two added coverage cases).
- A fresh launch (default settings, signed sandbox) shows NO system permission dialog
  of any kind; folder-watch is off until the user enables it in Settings.
- "Grant access…" on the screen-recording notice surfaces the real macOS dialog on
  first use and registers CopyNest in Privacy ▸ Screen Recording; on already-denied it
  opens the deep-link; returning from Settings clears the notice.
- Interacting with the Logs notice actions logs no reentrant-NSTableView warning.
- A maintenance throw after a successful insert never posts "capture failed".
- The batch is committed as the focused commits above.

## Find the detail

- code: the eight source files listed above; tests as listed.
- plans: ui-15, ui-13, ui-16, feature-15, feature-16, extra-04 (in PROGRESS.md).
- `CLAUDE.md` §5 (nothing demanded at launch; detect-before-read), §6 (metadata-only
  notices/logs; permission kinds never suppressed), §8 (focused commits).
