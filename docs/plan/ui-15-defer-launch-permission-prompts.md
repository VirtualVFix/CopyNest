# UI 15 · Defer first-launch permission prompts

**Track:** UI  **Order:** 15  **Status:** Done* (2026-06-28; no TCC dialog at launch — detector preflights + starts on panel open, clipboard read gated on `.alwaysAllow`, two never-suppressible permission notices deep-linking to the ui-13 pane, OnboardingView removed; 710 tests green, reviewed; user live UI pass pending)  **Depends on:** U12 (NoticeCenter + permission notices), U13 (Permissions settings pane + `settings.selectedSection` deep-link), and the permission seams (`PasteboardAccess`, `ScreenRecordingDetector`, `AccessibilityPermission`, `FolderAccess`)

## Goal

CopyNest should launch into a usable menu-bar state WITHOUT triggering any macOS
permission dialog on first start. Instead of letting the OS pop a modal the moment the
app reads the clipboard or probes the window list, the app starts dormant for any
not-yet-granted capability and surfaces an in-app permission notice (the ui-12
NoticeCenter) that says what's needed and links to the Permissions pane (ui-13). The
user grants on their own terms; nothing is demanded at launch.

Background — what actually prompts today during/just after `applicationDidFinishLaunching`:

1. **Screen Recording.** `ScreenRecordingDetector.start()` runs at launch and calls
   `CGWindowListCopyWindowInfo` reading window owner names (`kCGWindowOwnerName`), which
   trips the Screen Recording prompt on first use.
2. **Clipboard access (macOS 15.4+).** The capture path reads pasteboard *contents* under
   the default `accessBehavior == .ask`, which trips the per-app pasteboard prompt.

(The watched-folder loss already posts a notice instead of prompting, after the recent
watched-folder notice-lifecycle fix. The built-but-unwired `OnboardingView` is NOT on the launch path, so
it isn't the source — but this plan should also decide its fate: wire it as an optional,
user-initiated setup walkthrough or delete it, rather than leave dead UI.)

## Steps

1. **Screen Recording: stop probing at launch.** Preflight with
   `CGPreflightScreenCaptureAccess()` (no prompt) before any `CGWindowList` name read, and
   defer `ScreenRecordingDetector.start()` to the first panel open (the mask only matters
   while the panel is visible). If `maskWhileRecording` is on but the permission isn't
   granted, post a `screenRecordingNeeded` notice instead of probing; start the detector
   only once granted. Add the preflight as a `ScreenRecordingDetector` seam so it stays
   unit-testable (mirror the existing `detect(windows:)` split). NOTE: the window-level
   capture exclusion (`sharingType = .none` via `ScreenCapturePolicy`) is independent of
   the detector and stays on, so deferring the detector does not expose panel content to a
   recording — the detector only drives the extra in-content mask.
2. **Clipboard access (15.4+ only): read contents only after consent.** Keep the
   detect-first funnel (changeCount + types never prompt). When `pasteboardAccess == .ask`
   (the user hasn't made the per-app choice yet), the coordinator must NOT read contents:
   post a `clipboardAccessNeeded` notice and skip with a new content-free reason
   (`.accessUndecided`, alongside the existing `.accessDenied`). Read contents only when
   `accessBehavior == .alwaysAllow`. Below 15.4 there is no prompt and `pasteboardAccess`
   is `.unknown`, so behavior is unchanged.
3. **New NoticeKinds (ui-12 model).** `clipboardAccessNeeded` and `screenRecordingNeeded`,
   both `.permission` severity — never suppressible (the NoticeCenter invariant). Metadata
   only. Each offers a "Review permissions…" action that deep-links to the ui-13
   Permissions pane (reuse `settings.selectedSection`). Optionally fold the existing
   first-failed-auto-paste Accessibility prompt into an `accessibilityNeeded` notice for
   consistency; it is already user-action-triggered, not a launch prompt, so that is
   optional.
4. **Grant flow, no silent reads.** The notice action either (a) deep-links to the correct
   System Settings pane (the honest path for clipboard / screen recording, which the app
   cannot grant in-process), or (b) for clipboard on 15.4+, performs ONE user-initiated
   read so the OS prompt appears at a moment the user expects it (they clicked "grant").
   Never read clipboard contents before that consent.
5. **Resolve notices when the condition clears** (same authority pattern as the
   watched-folder fix). When `accessBehavior` flips to `.alwaysAllow` (re-checked on the
   next capture tick and when the Permissions pane appears) or the screen-recording
   preflight passes, clear the matching notice via `NoticeCenter.resolvePermission(id:)`.
6. **Bootstrap invariant.** `applicationDidFinishLaunching` brings up the menu bar, poller
   (detect-only until granted), and stores with no TCC-triggering call. Document the
   "no permission prompt during launch" invariant inline so a later change doesn't
   reintroduce a launch-time probe.

## Needs

No new entitlement. Uses read-only status checks only: `CGPreflightScreenCaptureAccess()`
(no prompt), `NSPasteboard.accessBehavior` (15.4+, already wrapped by `PasteboardAccess`),
`AXIsProcessTrusted()`. Adds two `.permission` NoticeKinds and one content-free skip
reason. The app still cannot grant a TCC permission in-process, so those notices
deep-link to System Settings. Nothing logged with content; notices carry metadata only.

## Find the detail

- detailed plan: `docs/plan/ui-15-defer-launch-permission-prompts-detailed.md` (pending; expand before implementation)
- `docs/design.md` §5 (pasteboard privacy / detect-first), §6 (security conventions), §6.5 (screen-capture protection)
- `docs/ui-design.md` §8 (Settings / Permissions); the ui-12 and ui-13 plans
- code: `Capture/PasteboardPoller.swift` + `Capture/PasteboardAccess.swift` (`accessBehavior`),
  `Capture/CaptureCoordinator.swift` (`handle`, the `accessDenied` skip),
  `Security/ScreenRecordingDetector.swift`, `Security/AccessibilityPermission.swift`,
  `Notifications/NoticeCenter.swift` + `Notifications/UserNotice.swift`,
  `App/AppDelegate.swift` (`bootstrap`, `recordingDetector.start`, `openPanel`),
  `UI/Onboarding/OnboardingView.swift` (decide: wire as opt-in walkthrough or remove)

## Logging (feature-16)

- The two new `.permission` NoticeKinds (`clipboardAccessNeeded`,
  `screenRecordingNeeded`) are logged for free: `NoticeCenter` emits their post
  and resolve transitions through `noticeCenter.onLog`, which feature-16 already
  persists. No notice-logging wiring here.
- Add two metadata-only app lines via the `AppLog` shim (`.info`): the
  dormant-start decision (e.g. `Started dormant: clipboard access undecided`,
  `Started dormant: screen recording not granted`) and the grant resolution
  (e.g. `Clipboard access granted, capture started`, `Screen recording granted,
  detector started`). No content.
- The "no permission prompt during launch" invariant is observable in the log: a
  clean launch records the dormant-start line(s) and NO TCC-triggering action, so
  a regression that reintroduces a launch-time probe shows up as a launch the user
  never consented to.

## Done when

- A fresh launch on a clean machine shows the menu-bar icon and pops NO system permission
  dialog (verified on macOS 15.4+ with the pasteboard-privacy preview, and for Screen
  Recording on a machine that hasn't granted it).
- A permission notice appears for each not-yet-granted capability the user has enabled,
  explaining what's needed and deep-linking to the Permissions pane; none is suppressible.
- Clipboard contents are not read while `accessBehavior == .ask`; capture begins once the
  user grants, with no silent pre-consent read.
- The screen-recording detector starts only after the panel opens and only when permission
  is granted; with it ungranted the panel still works (and stays capture-excluded via
  `.none`) and shows the notice.
- Notices clear automatically when their permission is granted (re-checked on capture / on
  Permissions-pane appearance), matching the watched-folder resolve pattern.
- `OnboardingView` is either wired as a user-initiated walkthrough or removed (no dead UI).
- The dormant-start decision and the later grant-resolution each emit one
  metadata-only `AppLog` line, and a clean launch's log shows no pre-consent read,
  giving observable proof of the no-launch-prompt invariant.
- `swift build` / `swift test` green, including a coordinator test that `.ask` skips the
  content read and posts `clipboardAccessNeeded`, and a detector test that a
  preflight-denied state does not probe the window list.
