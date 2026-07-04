# Fix 10 · Popover lock & auth gating (recent clips)

**Track:** Fix  **Order:** 40  **Status:** Planned  **Depends on:** ui-08 (popover), feature-05 (lock/Touch ID); relates fix-09

## Why

The recent-clips popover (commit 76cc448) bypasses the lock model in four ways
(2026-07-04 audit, UI findings F1-F4):

1. **Locked popover still shows plaintext previews.** The recent-clips block in
   `MenuBarPopoverContent.swift:60-65` has no `isLocked` branch; the model carries
   the flag (line 23) but the view never reads it. `refreshMenuBarCount()`
   (`AppDelegate.swift:416-441`) decrypts and feeds `recentClips` unconditionally,
   including from `lockNow()` itself (line 1073). After panic lock the icon shows a
   lock badge while the popover lists the newest clips' plaintext.
2. **`pasteClip` bypasses auth when the panel VM was never built.**
   `AppDelegate.swift:640-652` calls `buildPanelIfNeeded()` then guards only
   `vm.isLocked`, but a freshly built VM defaults to unlocked; only `openPanel()`
   (line 705) applies `requireTouchIDOnOpen || mustAuthenticateOnOpen`. Panic lock
   before first panel open, or Touch-ID-on-open with the panel never opened, lets a
   popover click paste with zero authentication.
3. **Pre-auth decrypt at launch.** `AppDelegate.swift:335` defers the search-index
   build behind the auth gate on purpose, but line 340 `refreshMenuBarCount()`
   decrypts recent previews immediately, `requireTouchIDOnOpen` or not.
4. **The feature-04 recording mask is dead on the popover.** The detector starts on
   panel open and stops on panel hide (`AppDelegate.swift:709, 718-728, 797`), so
   `refreshMenuBarCount` reads a stopped detector (line 431) and
   `isMaskedForRecording` is effectively always false for popover-only use.
   `ScreenRecordingDetector.stop()` also never resets `isRecording`
   (`ScreenRecordingDetector.swift:55-58`), leaving stale state both directions.

## Steps

1. Define one lock predicate for the popover feed (locked VM, or
   `mustAuthenticateOnOpen`, or `requireTouchIDOnOpen` not yet satisfied). When it
   holds, `refreshMenuBarCount` passes empty `recentClips` (zero decrypts) and the
   view renders a locked placeholder row instead of clips.
2. Route `pasteClip` through the same predicate: when it holds, do not build-and-use
   an unlocked VM; open the panel (which applies the auth gate) or no-op. Fail
   closed on any doubt.
3. Launch path: `refreshMenuBarCount()` at startup honors the predicate, so a
   Touch-ID-on-open user gets no decrypts before first auth.
4. Recording mask: keep the detector's last-known state trustworthy. Reset
   `isRecording` in `stop()`, and either run the detector while the popover is
   visible or feed the popover from the last state observed while it ran. Decide in
   the detail phase; primary protection (window `sharingType = .none`) is untouched.

## Needs

- No new permissions. Security-critical (CLAUDE.md §6): this is a lock-bypass fix.
- Test-first (copynest-tdd, red before green):
  - locked/`mustAuthenticateOnOpen`/`requireTouchIDOnOpen`-unsatisfied popover model
    carries empty recent clips and zero preview decrypts (count reads on a spy).
  - `pasteClip` against a never-built VM with either auth setting fails closed.
  - `stop()` resets `isRecording`.
- Invariants to hold: credentials stay masked in the popover regardless (already
  true via `shouldMaskPreview`); no content in logs or notices.

## Find the detail

- `Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift:60-65, 110`
- `Sources/CopyNestApp/AppDelegate.swift:335-340, 416-441, 640-652, 705, 745-779, 1073`
- `Sources/CopyNestCore/Security/ScreenRecordingDetector.swift:45-58`
- Tests: `MenuBarPopoverModelTests.swift` (tests 1-3, 6, 8-12), `HistoryPanelLockTests.swift`
- fix-09 (reveal/auth UX on the panel side), feature-04/-05 ledger entries

## Done when

- With the app locked (panic, idle, or auth-on-open pending), the popover shows a
  locked placeholder, never previews, and click-to-paste cannot deliver without the
  auth gate; unit tests pin all three paths.
- Launch with `requireTouchIDOnOpen` performs no preview decrypts before first auth.
- `swift build` + `swift test` green.
