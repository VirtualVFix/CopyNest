# Permission deferral (no launch prompts)
#copynest/permissions #arch

**Spec**:

> [[design]]: architecture, security, storage, and platform targeting (§2.3 pasteboard privacy, §5.4 capture pipeline, §6.5 screen-capture protection)
> [[ui-design]]: UI spec (§7 onboarding, now superseded by this model)
> [[ui-15-defer-launch-permission-prompts]]: the light plan (scope + done-criteria)
> [[ui-15-defer-launch-permission-prompts-detailed]]: the build-ready plan this doc tracks
> [[fix-12-pasteboard-access-default-mapping]]: the `.default` to `systemDefault` remap (proceed, not defer)
> [[fix-13-capture-single-read-toctou]]: the single-read snapshot, `changeCount` recheck, and self-write race close

**Related components**:

> [[notifications-arch]]: the notice engine the two permission kinds plug into (actions-as-data, the never-suppressible permission severity, the resolve transition)
> [[logging-arch]]: where the two dormant-start / grant-resolution lines and the post/resolve transitions land
> [[ui-settings-arch]]: the ui-13 Permissions pane the "Review permissions…" action deep-links to
> [[README]]: components index

ui-15 makes CopyNest launch into a usable menu-bar state and pop NO macOS permission dialog
on first start. Two paths used to trip a system prompt on or just after
`applicationDidFinishLaunching`: the screen-recording detector probed the window list at
launch, and the capture path read pasteboard contents while the per-app access choice was
still `.ask`. Both are now dormant until the user grants. The app preflights screen recording
(a no-prompt status read) and defers the detector to first panel open, and it stops the
capture path from reading contents under `.ask`, surfacing an in-app notice (the ui-12 engine)
that explains what is needed and deep-links to the Permissions pane (ui-13). The user grants
on their own terms; nothing is demanded at launch. No new entitlement, no new TCC permission.

This is a cross-cutting flow: the clipboard gate lives in `CaptureCoordinator` (Capture), the
detector seam in `ScreenRecordingDetector` (Security), the two notice kinds in the notice
model (Notifications), and the wiring in `AppDelegate` (App). The notice engine itself is
documented in [[notifications-arch]]; this doc covers the deferral mechanics and how the four
pieces fit.

## Links
- [nspasteboard.org conventions](https://nspasteboard.org/)
- [NSPasteboard.accessBehavior](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior)
- [CGPreflightScreenCaptureAccess](https://developer.apple.com/documentation/coregraphics/3656519-cgpreflightscreencaptureaccess)

**Internal**:

- Sources/CopyNestCore/Capture/CaptureCoordinator.swift
- Sources/CopyNestCore/Capture/PasteboardAccess.swift
- Sources/CopyNestCore/Security/ScreenRecordingDetector.swift
- Sources/CopyNestCore/Notifications/UserNotice.swift
- Sources/CopyNestCore/Notifications/NoticeAction.swift
- Sources/CopyNestCore/Notifications/NoticeCenter.swift
- Sources/CopyNestCore/Logging/LogMessage.swift
- Sources/CopyNestCore/Logging/LogStore.swift
- Sources/CopyNestApp/AppDelegate.swift
- Sources/CopyNestUI/Settings/PermissionsViewModel.swift
- Sources/CopyNestUI/Notifications/UserNoticeView.swift
- Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift
- Tests/CopyNestCoreTests/ScreenRecordingDetectorTests.swift
- Tests/CopyNestCoreTests/NoticeActionsTests.swift
- Tests/CopyNestCoreTests/NoticeCenterTests.swift
- Tests/CopyNestCoreTests/NoticeDecisionTests.swift

## The launch invariant
A macOS app cannot grant a TCC permission in process. It can read status, trigger the system
prompt for some grants by performing the gated action at a user-chosen moment, and deep-link
the user to the right System Settings pane. It cannot flip a grant itself and is never told
the instant one is revoked. So ui-15's shape is: start dormant, surface an in-app notice that
explains and links, and resolve the notice when the next read of OS truth shows the grant
landed.

`bootstrap()` carries an inline invariant comment that future edits must honour:
`applicationDidFinishLaunching` brings up the menu bar, the poller (detect-only: `changeCount`
and `types()` never prompt), and the stores with NO TCC-triggering call. The clipboard read is
deferred, and the recording-mask detector is NOT started at launch. The two things that used
to break this (a content read under `.ask`, and `recordingDetector.start()`) are gone, and the
comment names both so a later change does not reintroduce a launch probe. The invariant is also
observable in the activity log: a clean launch records the dormant-start line(s) and no
TCC-triggering action, so a regression shows up as a launch the user never consented to.

## Architecture
Four pieces, each with a single job. Core declares the seams; `AppDelegate` performs the
side effects (open Settings, open System Settings, the one consent read) so Core stays UI-free.

| Type | File | Role in ui-15 |
|------|------|---------------|
| `CaptureCoordinator` | `Capture/CaptureCoordinator.swift` | The `.ask` defer gate (`SkipReason.accessUndecided`), the edge-trigger state (`clipboardAccessBlocked`), and the `onClipboardAccessResolved` resolve seam. |
| `PasteboardAccess` | `Capture/PasteboardAccess.swift` | The version-agnostic `.allow` / `.ask` / `.deny` / `.systemDefault` / `.unknown` reflection of `NSPasteboard.accessBehavior` the gate reads. `.default` maps to `.systemDefault` and proceeds (fix-12; it used to map to `.ask` and left capture dead behind a stuck notice on a fresh, non-enforcement 15.4+ install). The coordinator gained no new branch for it: `.systemDefault` falls through to proceed exactly like `.allow` and `.unknown`. |
| `ScreenRecordingDetector` | `Security/ScreenRecordingDetector.swift` | The injectable `preflight` + `windowListProvider`; `start() -> Bool` that refuses to probe when ungranted; `isScreenRecordingGranted()`. |
| `NoticeKind` / `Detail` / `NoticeAction` | `Notifications/UserNotice.swift`, `NoticeAction.swift` | The two `.permission` kinds, the metadata-only `.permissionNeeded(capability:)` detail, and the three deep-link actions. |
| `AppDelegate` | `CopyNestApp/AppDelegate.swift` | Wires `onSkip`/`onClipboardAccessResolved` to the notice center, defers the detector to `openPanel`, performs the three actions, logs the dormant/grant lines. |

```mermaid
flowchart TD
    Tick["PasteboardPoller tick (changeCount changed)"] --> Pin["changeCount0 := changeCount; types := types() ONCE (fix-13 read-once pin)"]
    Pin --> Deny{"pasteboardAccess == .deny?"}
    Deny -->|yes| ClearD["clearClipboardBlockIfNeeded()"]
    ClearD --> SkipDeny["noteSkip .accessDenied · no read (feature-07)"]
    Deny -->|no| Marker{"concealed / transient / autoGenerated marker?"}
    Marker -->|yes| SkipMarker["noteSkip the precise marker · no read"]
    Marker -->|no| Source{"source bundle id on deny list?"}
    Source -->|yes| SkipSource["noteSkip .deniedSource · no read"]
    Source -->|no| Ask{"pasteboardAccess == .ask? (15.4+)"}
    Ask -->|"yes, first time this period"| Defer["set clipboardAccessBlocked; noteSkip .accessUndecided"]
    Defer --> Post["onSkip -> post clipboardAccessNeeded"]
    Ask -->|".allow / .systemDefault / .unknown"| Clear["clearClipboardBlockIfNeeded() · resolve if pending"]
    Clear --> ImgGate{"clipboardImageDisabled? (type-only; moved up here in fix-13)"}
    ImgGate -->|yes| SkipImg["noteSkip .clipboardImageDisabled · no read"]
    ImgGate -->|no| Read["data(forType: utf8PlainText), gated on the type list: FIRST content read (fix-13: no string(forType:) call anywhere in capture)"]
    Read --> Rest["classify -> read every other advertised type exactly once -> recheck changeCount == changeCount0 -> seal -> store"]
```

The diagram is the whole point of the gate ordering: every branch above the `Read` node runs
on the single pinned `types()` list (no bytes, no OS alert), so a concealed/transient/denied
copy under `.ask` still skips for its precise reason and never raises a spurious
clipboard-permission nag. Only a clip the app would actually read content for reaches the
`.ask` gate, and only `.allow`, `.systemDefault`, or pre-15.4 `.unknown` reaches the first
content read. fix-13 added the `clipboardImageDisabled` gate at this same no-read altitude
(it used to sit after the text read and the classifier) and the `changeCount` recheck that
closes the read phase: see [[fix-13-capture-single-read-toctou]] and the "single-read
snapshot" section below for what happens once `Rest` starts.

## The clipboard defer gate
`CaptureCoordinator.handle` gained one new branch and one new piece of state. `SkipReason`
gained `.accessUndecided` ("accessBehavior == .ask; defer rather than read+prompt"),
alongside the feature-07 `.accessDenied`. The gate sits AFTER the type-only marker and
denied-source checks and immediately BEFORE the first content read (the classifier's
`string(forType:)`):

```swift
if snapshot.pasteboardAccess == .ask {
    if !clipboardAccessBlocked {
        clipboardAccessBlocked = true
        noteSkip(.accessUndecided, types, app: sourceAppName)
    }
    return
}
clearClipboardBlockIfNeeded()   // .allow / .systemDefault / .unknown reached here
```

The defer is **edge-triggered**, with the coordinator as the authority (the same pattern the
screenshot watcher uses for its folder notice). One Bool, `clipboardAccessBlocked`, tracks the
current `.ask` period: the transition into blocked fires ONE `.accessUndecided` skip (whose
`onSkip` the app maps to posting `clipboardAccessNeeded`); the transition out fires
`onClipboardAccessResolved` exactly once. So a burst of undecided copies posts a single notice
and a single grant resolves it once, with no per-tick churn.

`clearClipboardBlockIfNeeded()` is the resolve seam: a no-op unless `clipboardAccessBlocked`
was set, so below macOS 15.4 (where `pasteboardAccess` is always `.unknown` and never `.ask`)
it never fires and the path is byte-for-byte the pre-ui-15 behaviour. It is called on the two
ways out of `.ask`: the `.allow`/`.unknown` fall-through (the user granted) and the `.deny`
hard stop at the top of `handle` (the user explicitly denied; the undecided ask is over, so
the pending notice resolves before the stop).

```swift
private func clearClipboardBlockIfNeeded() {
    guard clipboardAccessBlocked else { return }
    clipboardAccessBlocked = false
    onClipboardAccessResolved?()
}
```

The `onClipboardAccessResolved` callback (`AccessResolvedHandler = @Sendable () -> Void`)
carries nothing and runs off the main actor; `AppDelegate` hops to the main actor and maps it
to `resolvePermission(id:)` for the `clipboardAccessNeeded` notice plus one metadata-only log
line.

## The screen-recording detector seam
`ScreenRecordingDetector` gained two injectable seams (mirroring its existing pure
`detect(windows:)` split so the gate is unit-testable with no live OS): `preflight: () -> Bool`
(default `CGPreflightScreenCaptureAccess()`, which never prompts) and
`windowListProvider: () -> [[String: Any]]` (default wraps `CGWindowListCopyWindowInfo`). The
public `isScreenRecordingGranted()` exposes the preflight.

`start()` now returns `Bool` and gates on the preflight:

```swift
@discardableResult
public func start(interval: TimeInterval = 2.0) -> Bool {
    if timer != nil { return true }          // idempotent: already running
    guard preflight() else { return false }  // DENIED: no window-list probe, no prompt
    update()
    timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
        Task { @MainActor in self?.update() }
    }
    return true
}
```

When the preflight is denied, `start()` returns `false` WITHOUT touching the window list, so
nothing reads `CGWindowList` until Screen Recording is granted. `update()` now routes through
`windowListProvider()`; the static `fetchWindowList()` is the single live OS-touching edge, and
the pure `detect(windows:)` heuristic (sharing-state + recorder owner-name hints) is unchanged.

`bootstrap()` no longer calls `start()`; it only constructs the detector. `openPanel` calls
`attemptStartRecordingDetector()` after `panel.show()`, and the panel `onHide` calls
`detector.stop()`. The persistent 2 s timer stays panel-only (true least-privilege): it
never runs for a popover-only session.

fix-10 closed the gap that left, though. `stop()` only ever cleared the timer, never the
`isRecording` flag, so a stopped detector kept handing out whatever it last polled; `stop()`
now resets it to `false` (only when it was `true`, so the recording-mask logging observer in
`buildPanelIfNeeded` never logs a phantom "cleared" transition for a stop that changed
nothing). And because the menu-bar
popover can be opened without ever opening the panel, the detector added a one-shot
`probeNow()`: same preflight gate as `start()` (a denied preflight returns the current value
untouched, no window-list read), but a granted one does exactly one `windowListProvider` read
through `update()` instead of starting a timer. `AppDelegate` calls it right before the popover
shows, so the popover's masking reflects a live read even when the panel was never opened.

```mermaid
flowchart TD
    Show["MenuBarController.onPopoverWillShow"] --> Probe["detector.probeNow()"]
    Probe --> Pre{"preflight() granted? (CGPreflight, no prompt)"}
    Pre -->|no| Keep["return -- isRecording unchanged, no window-list read"]
    Pre -->|yes| Update["update() reads windowListProvider() once"]
    Update --> Feed["refreshMenuBarCount() feeds isMaskedForRecording"]
```

```mermaid
flowchart TD
    Open["openPanel -> attemptStartRecordingDetector()"] --> Start["detector.start()"]
    Start --> Pre{"preflight() granted? (CGPreflight, no prompt)"}
    Pre -->|yes| Run["start timer; update() reads windowListProvider()"]
    Run --> ResolveSR["resolvePermissionNotice .screenRecordingNeeded"]
    Pre -->|no| Mask{"settings.maskWhileRecording on?"}
    Mask -->|yes| Dedupe{"contains(kind: .screenRecordingNeeded)?"}
    Dedupe -->|no| PostSR["post screenRecordingNeeded"]
    Dedupe -->|yes| Skip["already shown · no re-post"]
    Mask -->|no| Noop["mask not wanted · no notice"]
    Hide["panel onHide -> detector.stop()"]
```

**The window exclusion is independent and stays on.** Deferring the detector does NOT expose
panel content to a recording: `PanelWindow` keeps `sharingType = .none` via `ScreenCapturePolicy`
(design.md §6.5, layer 1), which is unconditional in release and untouched here. The detector
only drives the EXTRA in-content mask (layer 2). The tradeoff is explicit and safe: a user who
never grants Screen Recording loses only the secondary in-content mask, never the primary
"panel hidden from capture" guarantee. The `screenRecordingNeeded` notice copy states this so
the user is not misled.

## The notice to deep-link to resolve loop
Two new `.permission` `NoticeKind`s carry the in-app asks: `clipboardAccessNeeded` and
`screenRecordingNeeded`. Both are `.permission` severity, so `isSuppressible == false` falls
out and the two enforcement layers (`NoticeCenter.suppress` guard, `NoticeDecision.shouldPresent`)
cover them with no new code. They share one metadata-only `Detail` case,
`.permissionNeeded(capability:)`, where `PermissionCapability` is `.clipboard` /
`.screenRecording`; the notice carries no folder id, no bytes, no source app, no content.

The actions are data (see [[notifications-arch]] for the actions-as-data model). Three new
`NoticeAction`s, each honest and actionable, declared in Core and performed in `AppDelegate`:

| Notice (capability) | Actions (in order) | App-side effect |
|---|---|---|
| `clipboardAccessNeeded` (`.clipboard`) | Grant access… · Review permissions… · Later | `grantClipboardAccess` -> `requestClipboardAccessOnce()`; `reviewPermissions` -> `openSettings(to: .permissions)` |
| `screenRecordingNeeded` (`.screenRecording`) | Grant access… · Review permissions… · Later | `openScreenRecordingSettings` -> `requestOrOpenScreenRecording()`: try the in-process grant (`CGRequestScreenCaptureAccess`, which prompts AND registers the app), resolve the notice on success, else fall back to the `Privacy_ScreenCapture` deep-link; `reviewPermissions` -> `openSettings(to: .permissions)` |

The clipboard notice's primary action performs ONE user-initiated pasteboard read so the OS
prompt appears at a moment the user expects it (they clicked "Grant access…"). This is the
ONLY place CopyNest reads pasteboard content before `accessBehavior` is `.alwaysAllow`, it is
strictly in response to the click, and it reads-and-discards (stores nothing):

```swift
private func requestClipboardAccessOnce() {
    if #available(macOS 15.4, *) {
        _ = NSPasteboard.general.string(forType: .string)
    }
}
```

The screen-recording grant IS triggered in process (bug D): the "Grant access…" action calls
`ScreenRecordingDetector.requestAccess()` -> `CGRequestScreenCaptureAccess()`, which shows the
system prompt AND registers the app in the Screen Recording TCC list. On success the notice
resolves and (if a panel is up) the mask detector starts; if the grant can't proceed (already
denied, so macOS won't re-prompt) it falls back to the `Privacy_ScreenCapture` deep-link, which
is now useful because the app is listed there. Both notices also offer "Review permissions…" to
the ui-13 pane. The notice icons are `hand.raised.fill` (clipboard) and `record.circle.fill`
(screen recording).

The screen-recording notice has two more resolution paths (bug E), so it never lingers after the
user acts: `applicationDidBecomeActive` re-reads the OS grant on every activation (e.g. returning
from System Settings) and resolves the notice when granted, and turning the recording mask off in
Settings clears it (the permission is moot). Once resolved, the Logs thread's remaining action
buttons go inactive (a resolved notice has no live target), fixing the "other buttons still
clickable after I acted" symptom.

```mermaid
sequenceDiagram
    participant U as User
    participant Co as CaptureCoordinator
    participant NC as NoticeCenter
    participant AD as AppDelegate
    participant OS as macOS

    Co->>NC: onSkip(.accessUndecided) -> post(clipboardAccessNeeded)
    NC-->>U: badge + popover + panel banner
    U->>AD: click "Grant access…" (grantClipboardAccess)
    AD->>OS: requestClipboardAccessOnce() (one consent read)
    OS-->>U: pasteboard-privacy prompt
    U->>OS: Always Allow
    Co->>Co: next tick sees .allow -> clearClipboardBlockIfNeeded()
    Co->>AD: onClipboardAccessResolved
    AD->>NC: resolvePermission(id: clipboardAccessNeeded)
    AD->>AD: appLog.info("Clipboard access granted, capture started")
```

The screen-recording loop mirrors this without the consent read: the notice posts on panel
open when the mask is wanted but the preflight is denied, and resolves on the next panel open
once the preflight passes (`attemptStartRecordingDetector` calls `resolvePermissionNotice`).
`NoticeCenter.contains(kind:)` is the new helper both paths use, to gate a re-post and to know
a notice is pending before resolving it; `resolvePermissionNotice` is idempotent (it no-ops
when the notice is absent), which is what keeps the grant log line from firing on every panel
open.

## Logging
Everything is metadata only; nothing carries content. Three channels:

| Line | Where | Tier / category |
|---|---|---|
| `Skipped copy from APP · clipboard access undecided` | `LogMessage.skip(.accessUndecided)` | `.info` / `capture`, per copy |
| `Started dormant: screen recording not granted` / `Started dormant: clipboard access undecided` | `bootstrap()` (one-time OS-truth read, no prompt) | `.info` / `permissions` |
| `Clipboard access granted, capture started` / `Screen recording granted, detector started` | the resolve seam / `attemptStartRecordingDetector` | `.info` / `permissions` |

The two new notice kinds log their post/resolve for free through `NoticeCenter.onLog` ->
`LogStore` (see [[logging-arch]]): `logLevel` maps both kinds' posted/reTriggered events to
`.warning` (matching `watchedFolderAccessLost`), `postedMessage` renders `.permissionNeeded` as
"Clipboard access needed" / "Screen recording access needed", and the three new actions get
`actionMessage` strings ("Opened the Permissions settings", "Requested clipboard access",
"Opened Screen Recording settings"). The dormant-start line uses the same `"permissions"`
channel ui-13 logs on.

## Security invariants
- **No content is read before consent.** Under `.ask` the coordinator reads `types()` only (no
  bytes, no alert) and returns; the first content read (`data(forType: utf8PlainText)`, gated on
  the type list, since fix-13 removed the only `string(forType:)` call from the capture path) is
  unreachable on the `.ask` path. The single exception is `requestClipboardAccessOnce()`, which
  reads ONCE strictly because the user clicked "Grant access…" and stores nothing. `.deny` remains
  the hardest stop, before any read (feature-07, unchanged). Pinned by
  `testAskDefersWithoutContentRead`, `testDenyStillHardStopsBeforeAnyRead`, and
  `testConcealedUnderAskSkipsForMarkerNotPermission`.
- **A mid-capture pasteboard mutation can never store gated-out content (fix-13).** `handle`
  pins `changeCount` and the `types()` list once at the top, reads every advertised payload
  exactly once, and rechecks the live `changeCount` against the pinned value immediately after
  the read phase and before any `await`. A mismatch discards the entire capture as
  `SkipReason.staleRead` (no store, no index, no notice) rather than storing a partial or
  mis-classified row; the next poll tick sees the new content on its own, clean `changeCount`
  generation. See [[fix-13-capture-single-read-toctou]] for the full read-count accounting and
  residual caveats (a same-owner second `addTypes` that sneaks a marker in late without bumping
  `changeCount`, and a lying lazy-data provider serving different bytes per read).
- **No launch probe.** `bootstrap()` makes no TCC-triggering call; the detector refuses to read
  `CGWindowList` until the preflight passes. Pinned by `testPreflightDeniedDoesNotProbeWindowList`
  and the inline bootstrap invariant comment.
- **The deferred detector never exposes panel content.** The layer-1 capture exclusion
  (`sharingType = .none` via `ScreenCapturePolicy`) is independent and unconditional in release;
  deferring the detector removes only the secondary in-content mask, never the primary exclusion.
- **A permission notice can never be muted.** Both new kinds are `.permission`, so
  `isSuppressible == false`; `NoticeCenter.suppress` rejects them and `NoticeDecision.shouldPresent`
  returns `true` even if a raw value leaked into the muted set. A muted clipboard/recording
  notice would silently disable a capability the user relies on, so this is a release-blocker
  invariant. Pinned by `testSuppressRejectsNewPermissionKinds`,
  `testNewPermissionKindsNotSuppressible`, and `testNewPermissionKindsAlwaysPresentEvenIfMuted`.
- **Notices carry metadata only.** `.permissionNeeded(capability:)` holds a capability tag and
  nothing else; `title`/`message` are computed from it; no folder id, bytes, source app,
  preview, or content. Nothing logged carries content.
- **The app states OS truth, never optimism.** Status is read live (`CGPreflightScreenCaptureAccess`,
  `pasteboardAccess`) and a notice resolves only when the next read shows the grant landed.
- **No new entitlement, no new TCC permission, no debug-only weakening.** The preflight and
  `accessBehavior` are read-only status checks; the one user-initiated read uses the existing
  pasteboard access; the deep-links open System Settings. `CopyNest.entitlements` is unchanged,
  and the only capture-protection override stays the `#if DEBUG` `ScreenCapturePolicy`.

## Tests
- `Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift`: the headline defer
  (`testAskDefersWithoutContentRead` records zero content reads under `.ask`), the resolve seam
  (`testAskThenAllowResolvesOnce`), the edge-trigger (`testAskIsEdgeTriggered`), below-15.4
  unchanged (`testUnknownProceedsAndNeverResolves`), feature-07 intact
  (`testDenyStillHardStopsBeforeAnyRead`), the gate ordering
  (`testConcealedUnderAskSkipsForMarkerNotPermission`), and the deny-flip resolve
  (`testDenyFlipResolvesPendingClipboardBlock`). fix-12 added
  `testAccessStateActionMatrix` (all five internal states against a fresh coordinator: `.allow`,
  `.systemDefault`, and `.unknown` store with no skip; `.ask` skips as `.accessUndecided`;
  `.deny` skips as `.accessDenied`) and `testAskThenSystemDefaultResolvesPendingBlockOnce` (the
  `.systemDefault` mirror of `testAskThenAllowResolvesOnce`: a pending block resolves exactly
  once and the item stores). fix-13 added the stale-read discard pins (a mutating fake that
  swaps in a marker or swaps content mid-read, asserting zero inserts/index-adds/failures and
  a last skip of `.staleRead`) and the read-count invariant tests; see
  [[fix-13-capture-single-read-toctou]] for the full list.
- `Tests/CopyNestCoreTests/ScreenRecordingDetectorTests.swift`: the preflight gate
  (`testPreflightDeniedDoesNotProbeWindowList` asserts the provider call count is 0),
  `testPreflightGrantedStartsAndDetects`, and `testStartIsIdempotentWhenRunning`; the five pure
  `detect(windows:)` cases are unchanged. fix-10 added the `stop()` reset
  (`testStopResetsIsRecordingToFalse`, `testStopWhileNotRecordingStaysFalse`) and the
  `probeNow()` one-shot refresh (`testProbeNowWithDeniedPreflightDoesNotProbeWindowList`,
  `testProbeNowWithGrantedPreflightProbesOnceAndUpdates`, `testProbeNowWorksWithoutStartHavingRun`,
  `testProbeNowClearsStaleRecordingWhenRecorderEnded`).
- `Tests/CopyNestCoreTests/NoticeActionsTests.swift`: the two new per-kind action tables
  (`testClipboardAccessNeededActionsAreData`, `testScreenRecordingNeededActionsAreData`); the
  representative-notice extension carries the two kinds through the generic guard tests.
- `Tests/CopyNestCoreTests/NoticeDecisionTests.swift`: the updated `allCases` raw-value array
  and the two invariant tests (`testNewPermissionKindsNotSuppressible`,
  `testNewPermissionKindsAlwaysPresentEvenIfMuted`).
- `Tests/CopyNestCoreTests/NoticeCenterTests.swift`: the suppress-rejected release blocker
  (`testSuppressRejectsNewPermissionKinds`) and the post/resolve-clears tests for both kinds.
- `Tests/CopyNestCoreTests/{LogMessageTests,NoticeLogMappingTests,NoticeActionLogTokenTests}.swift`:
  the `.accessUndecided` skip phrase, the posted-message + `.warning` level for the new kinds,
  the three new action messages, and the action log-token round-trip.

---
*Generated: 2026-06-28*
*Based: Sources/CopyNestCore/Capture/CaptureCoordinator.swift, Sources/CopyNestCore/Security/ScreenRecordingDetector.swift, Sources/CopyNestCore/Notifications/{UserNotice,NoticeAction,NoticeCenter}.swift, Sources/CopyNestCore/Logging/{LogMessage,LogStore}.swift, Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestUI/Settings/PermissionsViewModel.swift, Sources/CopyNestUI/Notifications/UserNoticeView.swift, docs/plan/ui-15-defer-launch-permission-prompts{,-detailed}.md*
*Prompt: Document the just-shipped ui-15 permission-deferral flow: the detect-first funnel, the .accessUndecided gate position, the ScreenRecordingDetector preflight seam, and the notice -> deep-link -> resolve loop, with mermaid diagrams and cross-links to notifications-arch, logging-arch, ui-settings-arch, design, ui-design, and the ui-15 plan.*

*Updated: 2026-07-05*
*Based: Sources/CopyNestCore/Security/ScreenRecordingDetector.swift, Sources/CopyNestApp/AppDelegate.swift, docs/plan/fix-10-popover-lock-auth-gating.md*
*Prompt: fix-10 (root cause F4): stop() now resets isRecording, and a one-shot probeNow() runs right before the menu-bar popover shows, so the recording mask is no longer dead for a popover-only session. Corrected the "mask only matters while the panel is visible" claim and added the probeNow() flow.*

*Updated: 2026-07-19*
*Based: Sources/CopyNestCore/Capture/PasteboardAccess.swift, Sources/CopyNestCore/Capture/CaptureCoordinator.swift, Sources/CopyNestUI/Settings/PermissionsViewModel.swift, docs/plan/fix-12-pasteboard-access-default-mapping.md*
*Prompt: fix-12: `.default` used to map to the same internal state as `.ask` and got swallowed by the ui-15 defer gate, leaving capture dead behind a stuck notice on a fresh, non-enforcement 15.4+ install. It now maps to a new `systemDefault` case that proceeds like `.allow`. Corrected the "unchanged mapping" claim on the `PasteboardAccess` architecture row, the diagram edge label, and the reached-here comment; added the two new pinning tests.*

*Updated: 2026-07-19*
*Based: Sources/CopyNestCore/Capture/CaptureCoordinator.swift, Sources/CopyNestCore/Capture/PasteboardPoller.swift, docs/plan/fix-13-capture-single-read-toctou.md*
*Prompt: fix-13 closed the capture TOCTOU (single-read snapshot + changeCount recheck, discarding a mid-capture mutation as SkipReason.staleRead) and moved the clipboardImageDisabled gate to the no-read block. Corrected the stale diagram node ("string() / data(): FIRST content read", now inaccurate because the capture path no longer calls string(forType:)) and the matching security-invariant line, added the ImgGate node and the staleRead recheck to the diagram and prose, and cross-linked the fix-13 plan.*
