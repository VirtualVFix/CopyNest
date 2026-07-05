# Fix 10 · Popover lock & auth gating (recent clips)

**Track:** Fix  **Order:** 40  **Status:** Done* (code shipped 2026-07-05, 828 tests green; Fable review: no blockers, both should-fixes applied (delivery-time lock recompute, settings-toggle re-feed). User live pass pending: panic lock then popover shows the locked placeholder and no previews, Touch-ID-on-open relaunch shows no preview flash, locked clip click opens the panel with the auth sheet instead of pasting)  **Depends on:** ui-08 (popover), feature-05 (lock/Touch ID); relates fix-09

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

## Detail (2026-07-05)
Verified at HEAD (1c05479, after fix-09). All four root causes hold; some lines drifted.

### Root causes at HEAD
- F1: `MenuBarPopoverContent.swift:60-65` still branches only on `!recentClips.isEmpty`;
  `model.isLocked` (line 23) is never read by the view (only the icon badge and fallback
  menu use it, `MenuBarController.swift:100, 270`). `AppDelegate.swift:416-441` feeds
  `recentClips` unconditionally (the `recent()` read at 423, the feed at 430);
  `lockNow` re-feeds at 1075 (was 1073).
- F2: `pasteClip` at `AppDelegate.swift:640-652`; the `guard !vm.isLocked` at 644 passes on
  a fresh VM because `buildPanelIfNeeded` (746-834) never calls `setLocked`. Only
  `openPanel` applies the gate (`opensLocked` at 692, `setLocked` at 705, `requestUnlock`
  at 711).
- F3: `AppDelegate.swift:335` gates the index rebuild but 340 runs `refreshMenuBarCount()`
  at launch, and `recent()` decrypts each row's preview (`HistoryQuery.swift:189-196`
  via `previewText`), `requireTouchIDOnOpen` or not. The badge expression at 429
  (`panelVM?.isLocked ?? mustAuthenticateOnOpen`) also ignores `requireTouchIDOnOpen`.
- F4: the detector runs only panel-show to panel-hide (`AppDelegate.swift:709`, 718-728,
  stop at 800; the grant-time start at 147 is also gated on a visible panel), so the
  popover read at 431 sees a stopped detector. `stop()` never resets `isRecording`
  (`ScreenRecordingDetector.swift:55-58`). `start()` is a preflight-gated 2s `Timer`
  polling `CGWindowListCopyWindowInfo` (45-53, 68-70); no SCStream, no push signal.

### Decision 1: the lock predicate
`popoverLocked = (panelVM?.isLocked ?? false) || mustAuthenticateOnOpen || settings.requireTouchIDOnOpen`

- There is no `hasAuthenticatedThisSession` flag anywhere. A successful auth is recorded
  as the VM flipping `isLocked` false plus `onUnlock` (`AppDelegate.swift:765-772`)
  clearing `mustAuthenticateOnOpen`. With `requireTouchIDOnOpen` on, `openPanel` re-locks
  on EVERY open (692, 705, 711), so "satisfied" is per open, never per session.
- Therefore the `requireTouchIDOnOpen` term is the raw setting: while it is on, the
  popover never shows previews, even right after an authed panel session. A session
  carve-out would hand the newest clips to anyone clicking the icon after the user closed
  the panel, and would need a new session flag the codebase deliberately lacks.
- `?? false` on the VM term: nil VM with both auth settings off is a no-auth user, and
  previews stay (today's behavior). Idle lock (`forceReauthOnNextOpen: false`, 773,
  1062-1065) is covered by the VM term; it re-clears on the next panel open, and the
  popover re-evaluates on its own next open (`onPopoverWillShow`, 394-397).
- Home: a new pure `PopoverLockPolicy` enum in `Sources/CopyNestCore/Security/` with two
  statics: `isLocked(vmIsLocked:mustAuthenticateOnOpen:requireTouchIDOnOpen:)` and
  `recentFetchLimit(isLocked:configured:)` (0 when locked; a 0 limit is already the cheap
  `LIMIT 0` path, comment at `AppDelegate.swift:422`). AppDelegate is not constructible
  under `swift test` (window-server abort, `MenuBarPopoverModelTests.swift:30-36`), so
  the policy must be pure Core; `refreshMenuBarCount` calls it at 418 and 429-430,
  replacing the ad-hoc 429 expression.

### Decision 2: pasteClip fails closed into openPanel
When the predicate holds, `pasteClip` does not build-and-use the VM: it calls
`openPanel()` and returns. That lands the click on the real gate (`opensLocked`,
`setLocked`, auto `requestUnlock` at 711); after auth the user picks the row in the
panel. No paste-after-auth continuation: an auto-paste firing after an auth sheet is a
surprise delivery into a possibly-changed frontmost app. A silent no-op loses the user's
intent, and the locked placeholder row (decision 4) sends `.openHistory`, the same route.
Belt and braces: `buildPanelIfNeeded` seeds the fresh VM with
`setLocked(settings.requireTouchIDOnOpen || mustAuthenticateOnOpen)` right after
construction, so no caller can ever meet a born-unlocked VM (a wipe on an empty VM is
harmless, and `openPanel`'s own `setLocked` keeps per-open semantics).

### Decision 3: recording mask via one-shot probe
Add `probeNow()` to `ScreenRecordingDetector`: preflight denied returns the current value
without touching the window list (the same ui-15 no-probe guard as `start()`,
lines 45-47); granted does one `windowListProvider` fetch through `update()`. Call it in
`onPopoverWillShow` (`AppDelegate.swift:394-397`) before `refreshMenuBarCount()`. A timer
run for a surface that lives a few seconds buys nothing over a fresh probe at render time
and adds popover-close lifecycle plumbing; one window-list copy per popover open is
milliseconds. `stop()` additionally resets `isRecording` to false (only when true, so the
`removeDuplicates` sink at 824-833 logs a real flip). Stale-true dies with the reset;
stale-false is covered by the probe/`start()` at each surface open. A recording that
starts while the popover is already open stays unseen until the next open; acceptable
because `popoverDidShow` already excludes the popover window from capture through
`ScreenCapturePolicy` (`MenuBarController.swift:198-205`), the same primary protection
the panel has.

### Decision 4: empty clips AND the locked flag, both
Feed `recentClips: []` (zero decrypts, via `recentFetchLimit` -> `LIMIT 0`) AND
`isLocked: true` (already plumbed end to end: `MenuBarPopoverContent.swift:23`,
`MenuBarController.swift:110`). The view branches on `model.isLocked` FIRST: locked
renders one placeholder row (lock icon + "Locked, open history to unlock", tap sends
`.openHistory`), else the existing non-empty block. One row, never N masked rows: no
row-count signal beyond the `itemCount` footer that already exists (line 69). Locked+empty
stays distinguishable from unlocked+empty, so "no clips yet" (test 4,
`testEmptyHistoryHidesLastClipBlock`) keeps hiding the block, and both states assert
cleanly on the `Equatable` model.

### Test seams
- `MenuBarPopoverModelTests.swift`: `display`/`displays` helpers (58-68), `FakeAuthGate`
  (200-208), store-backed `makeVM` over `:memory:` GRDB (214-232), `insertCredential`
  (235-246). Next free case number: 18.
- `HistoryPanelLockTests.swift`: `FakeAuthGate` (43), `BlockingAuthGate` (57),
  `QueueingAuthGate` (84), `RecordingAppLog` (107), `MutableClock` + `ExpirySchedulerSpy`
  (127, 133), `makeVM` (163). `setLocked`-wipes and reload-while-locked are already
  pinned (cases 1-4); do not renumber, append.
- `ScreenRecordingDetector` takes injected `preflight`/`request`/`windowListProvider`
  (`ScreenRecordingDetector.swift:19-27`), so `probeNow()` and the `stop()` reset test
  deterministically.
- No decrypt-count spy exists on the query path: `HistoryQuery` holds a concrete
  `CryptoBox` (`HistoryQuery.swift:114`); only `CaptureCoordinator` accepts the
  `CryptoBoxing` protocol (`CaptureCoordinator.swift:33`). Do not widen `HistoryQuery`
  for this fix. Prove zero decrypts structurally instead: a `PopoverLockPolicy` test
  (locked -> limit 0) plus a query test pinning `recent(limit: 0) == []` against a
  populated store (`previewText` runs only per fetched row, `HistoryQuery.swift:181-196`).
  This amends the "count reads on a spy" bullet in Needs.
- AppDelegate wiring stays review/live-verified, like the existing popover wiring note
  (`MenuBarPopoverModelTests.swift:30-36`).

### fix-09 interactions
- `PanelWindow.suppressAutoHide` wired to `vm.isAuthenticating`
  (`AppDelegate.swift:792-794`) is load-bearing for decision 2: the auth sheet no longer
  closes the panel out from under the popover-routed open. Do not add a second unlock
  prompt in `pasteClip`; `openPanel` already auto-prompts at 711.
- The locked placeholder must not reuse fix-09's `MaskedBlocks` bullets; it is a distinct
  locked row, not a fake masked clip list.

### Step deltas
Step 1's "or" list becomes the exact OR predicate above (`PopoverLockPolicy` in Core).
Step 2 resolves to open-panel routing plus the born-locked VM seeding. Step 4 resolves to
`probeNow()` on popover open plus the `stop()` reset. Needs' decrypt-spy bullet becomes
the structural proof pair (policy test + `LIMIT 0` query test).
